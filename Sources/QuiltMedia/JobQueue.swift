import Foundation
import Observation
import QuiltCore

/// Injectable media operations for the queue (live implementations by default).
public struct JobQueueDependencies: Sendable {
    public typealias Inspector = @Sendable ([URL]) async -> [ClipInspection]
    public typealias Exporter = @Sendable (
        StitchPlan,
        @escaping @Sendable (Double) -> Void
    ) async throws -> ExportResult

    public var inspect: Inspector
    public var export: Exporter

    public init(inspect: @escaping Inspector, export: @escaping Exporter) {
        self.inspect = inspect
        self.export = export
    }

    public static var live: JobQueueDependencies {
        JobQueueDependencies(
            inspect: { urls in
                await MediaInspector.inspect(urls: urls)
            },
            export: { plan, progress in
                try await ExportService.export(plan: plan, progress: progress)
            }
        )
    }
}

/// Main-actor queue model: FIFO jobs, one active export, progress, cancellations,
/// confirmation prompts, and quit cleanup.
@MainActor
@Observable
public final class JobQueue {
    public private(set) var jobs: [Job] = []
    public var resolutionSetting: ResolutionSetting
    public private(set) var pendingConfirmation: ConfirmationPrompt?
    public private(set) var activeJobID: UUID?

    @ObservationIgnored private let dependencies: JobQueueDependencies
    @ObservationIgnored private var workerTask: Task<Void, Never>?

    public init(
        dependencies: JobQueueDependencies = .live,
        resolutionSetting: ResolutionSetting = .max
    ) {
        self.dependencies = dependencies
        self.resolutionSetting = resolutionSetting
    }

    public var unfinishedJobCount: Int {
        jobs.reduce(0) { $0 + ($1.isUnfinished ? 1 : 0) }
    }

    public var hasUnfinishedJobs: Bool {
        unfinishedJobCount > 0
    }

    // MARK: - Drops

    /// Appends one job for all regular files in the drop. Folders, non-file
    /// items, and duplicates within the drop are ignored. Returns nil when no
    /// file items remain.
    @discardableResult
    public func enqueue(urls: [URL]) -> UUID? {
        let dropped = Self.droppedFileURLs(from: urls)
        guard !dropped.isEmpty else { return nil }

        let job = Job(
            id: UUID(),
            inputURLs: dropped,
            resolutionSetting: resolutionSetting,
            createdAt: Date(),
            phase: .waiting
        )
        jobs.append(job)
        startNextIfNeeded()
        return job.id
    }

    // MARK: - Cancellation and quit prompts

    /// Requests confirmation to cancel a waiting or processing job.
    @discardableResult
    public func requestCancel(jobID: UUID) -> Bool {
        guard pendingConfirmation == nil,
              let job = jobs.first(where: { $0.id == jobID }) else {
            return false
        }

        switch job.phase {
        case .waiting:
            pendingConfirmation = .cancelJob(JobCancelPrompt(jobID: jobID, isProcessing: false))
            return true
        case .inspecting, .encoding:
            pendingConfirmation = .cancelJob(JobCancelPrompt(jobID: jobID, isProcessing: true))
            return true
        case .completed, .failed:
            return false
        }
    }

    /// Requests confirmation before quitting when unfinished jobs exist.
    /// Returns false when there is nothing unfinished and the app can quit
    /// immediately.
    @discardableResult
    public func requestQuit() -> Bool {
        guard pendingConfirmation == nil else { return false }
        let unfinished = unfinishedJobCount
        guard unfinished > 0 else { return false }

        pendingConfirmation = .quit(
            QuitPrompt(unfinishedCount: unfinished, hasProcessing: activeJobID != nil)
        )
        return true
    }

    /// Performs the action for the currently pending confirmation.
    public func confirmPendingConfirmation() async {
        guard let prompt = pendingConfirmation else { return }
        await confirm(prompt)
    }

    /// Performs the action for a specific confirmation prompt. Accepts the
    /// captured prompt so UI alerts can still act after dismissing themselves.
    public func confirm(_ prompt: ConfirmationPrompt) async {
        pendingConfirmation = nil

        switch prompt {
        case .cancelJob(let cancel):
            await cancelJob(id: cancel.jobID)
        case .quit:
            await cancelAllForQuit()
        }
    }

    /// Dismisses the pending confirmation without changing the queue. A
    /// processing export continues undisturbed.
    public func declinePendingConfirmation() {
        pendingConfirmation = nil
    }

    /// Cancels the active export, waits for cleanup, and removes the queue.
    /// Public so the app can drive its own termination alert if needed.
    public func cancelAllForQuit() async {
        while let task = workerTask {
            let jobID = activeJobID
            task.cancel()
            await task.value

            if let jobID, activeJobID == jobID {
                // A cancelled run returns without advancing the queue.
                workerTask = nil
                activeJobID = nil
            }
        }
        jobs.removeAll()
        activeJobID = nil
        workerTask = nil
        pendingConfirmation = nil
    }

    // MARK: - Finished rows

    public func dismissJob(id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].isFinished else {
            return
        }
        jobs.remove(at: index)
        if case .cancelJob(let prompt) = pendingConfirmation, prompt.jobID == id {
            pendingConfirmation = nil
        }
    }

    public func clearFinished() {
        jobs.removeAll { $0.isFinished }
        if case .cancelJob(let prompt) = pendingConfirmation,
           !jobs.contains(where: { $0.id == prompt.jobID }) {
            pendingConfirmation = nil
        }
    }

    // MARK: - Worker

    private func startNextIfNeeded() {
        guard workerTask == nil else { return }
        guard let index = jobs.firstIndex(where: { waiting($0.phase) }) else { return }

        let jobID = jobs[index].id
        jobs[index].phase = .inspecting
        activeJobID = jobID
        workerTask = Task { @MainActor [weak self] in
            await self?.run(jobID: jobID)
        }
    }

    private func run(jobID: UUID) async {
        do {
            guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
            let job = jobs[index]

            let inspections = await dependencies.inspect(job.inputURLs)
            try Task.checkCancellation()

            let skipped = inspections.compactMap { inspection -> SkippedFile? in
                guard let reason = inspection.skipReason else { return nil }
                return SkippedFile(url: inspection.url, reason: reason)
            }
            let clips = inspections.compactMap(\.clip)

            guard let updatedIndex = jobs.firstIndex(where: { $0.id == jobID }) else { return }
            jobs[updatedIndex].skippedFiles = skipped

            guard clips.count >= 2 else {
                jobs[updatedIndex].phase = .failed(
                    JobFailure(message: StitchError.insufficientClips.errorDescription ?? "At least 2 valid videos are required")
                )
                clearPendingCancel(for: jobID)
                finishActiveJob()
                return
            }

            let plan = try CompositionBuilder.makePlan(for: clips, setting: job.resolutionSetting)
            jobs[updatedIndex].phase = .encoding(
                JobEncodingProgress(
                    progress: 0,
                    clipIndex: 1,
                    clipCount: plan.clips.count,
                    outputResolution: plan.outputCanvas
                )
            )

            let progressHandler: @Sendable (Double) -> Void = { [weak self] value in
                Task { @MainActor [weak self] in
                    self?.updateProgress(jobID: jobID, plan: plan, value: value)
                }
            }
            let result = try await dependencies.export(plan, progressHandler)

            guard let completedIndex = jobs.firstIndex(where: { $0.id == jobID }) else { return }
            jobs[completedIndex].phase = .completed(
                JobCompletion(
                    outputURL: result.outputURL,
                    resolution: result.resolution,
                    duration: result.duration,
                    fileSize: result.fileSize
                )
            )
            clearPendingCancel(for: jobID)
            finishActiveJob()
        } catch is CancellationError {
            // cancelJob / cancelAllForQuit owns removal and restart.
            return
        } catch {
            if Task.isCancelled { return }
            guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
            jobs[index].phase = .failed(JobFailure(message: failureMessage(for: error)))
            clearPendingCancel(for: jobID)
            finishActiveJob()
        }
    }

    private func updateProgress(jobID: UUID, plan: StitchPlan, value: Double) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
              case .encoding = jobs[index].phase else {
            return
        }

        let clamped = min(1, max(0, value))
        let videoProgress = min(1, clamped / 0.9)
        let elapsed = videoProgress * plan.totalDuration

        var clipIndex = plan.clips.count
        var cumulative = 0.0
        for (offset, clip) in plan.clips.enumerated() {
            cumulative += clip.duration
            if elapsed < cumulative || offset == plan.clips.count - 1 {
                clipIndex = offset + 1
                break
            }
        }

        jobs[index].phase = .encoding(
            JobEncodingProgress(
                progress: clamped,
                clipIndex: clipIndex,
                clipCount: plan.clips.count,
                outputResolution: plan.outputCanvas
            )
        )
    }

    private func finishActiveJob() {
        activeJobID = nil
        workerTask = nil
        startNextIfNeeded()
    }

    private func cancelJob(id: UUID) async {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }

        switch jobs[index].phase {
        case .waiting:
            jobs.remove(at: index)

        case .inspecting, .encoding:
            guard activeJobID == id, let task = workerTask else {
                if jobs[index].isUnfinished {
                    jobs.remove(at: index)
                }
                return
            }
            task.cancel()
            await task.value

            if let currentIndex = jobs.firstIndex(where: { $0.id == id }),
               jobs[currentIndex].isUnfinished {
                jobs.remove(at: currentIndex)
            }
            if activeJobID == id {
                activeJobID = nil
                workerTask = nil
                startNextIfNeeded()
            }

        case .completed, .failed:
            break
        }
    }

    private func clearPendingCancel(for jobID: UUID) {
        if case .cancelJob(let prompt) = pendingConfirmation, prompt.jobID == jobID {
            pendingConfirmation = nil
        }
    }

    private func waiting(_ phase: JobPhase) -> Bool {
        if case .waiting = phase { return true }
        return false
    }

    private func failureMessage(for error: Error) -> String {
        if let stitchError = error as? StitchError {
            return stitchError.errorDescription ?? "\(stitchError)"
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }

    // MARK: - Drop filtering

    /// Keeps regular files (following symlinks), drops folders/non-files, and
    /// deduplicates by standardized path, preserving first-seen order.
    static func droppedFileURLs(from urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            if isIgnoredDropItem(url) { continue }
            let key = url.standardizedFileURL.path
            guard seen.insert(key).inserted else { continue }
            result.append(url)
        }
        return result
    }

    private static func isIgnoredDropItem(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory)
        guard exists else {
            // Missing files still become jobs so inspection can report them.
            return false
        }
        if isDirectory.boolValue { return true }
        if let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey]),
           values.isRegularFile == false {
            return true
        }
        return false
    }
}
