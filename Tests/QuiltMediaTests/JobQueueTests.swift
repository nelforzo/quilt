import Foundation
import QuiltCore
import Testing
@testable import QuiltMedia

private enum QueueTestError: Error, LocalizedError {
    case exportFailed

    var errorDescription: String? { "Export exploded" }
}

private actor RecordingExporter {
    let delayNanoseconds: UInt64
    let failureTag: String?
    private(set) var startOrder: [String] = []
    private(set) var finishOrder: [String] = []
    private(set) var cancelled: [String] = []
    private(set) var activeCount = 0
    private(set) var maxActiveCount = 0
    private(set) var progressReports: [String: [Double]] = [:]

    init(delayNanoseconds: UInt64 = 30_000_000, failureTag: String? = nil) {
        self.delayNanoseconds = delayNanoseconds
        self.failureTag = failureTag
    }

    func export(
        plan: StitchPlan,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> ExportResult {
        let tag = plan.clips[0].url.deletingLastPathComponent().lastPathComponent
        startOrder.append(tag)
        activeCount += 1
        maxActiveCount = max(maxActiveCount, activeCount)
        defer { activeCount -= 1 }

        progress(0.2)
        progressReports[tag, default: []].append(0.2)
        do {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        } catch {
            cancelled.append(tag)
            finishOrder.append(tag)
            throw error
        }

        progress(0.9)
        progressReports[tag, default: []].append(0.9)

        if tag == failureTag {
            finishOrder.append(tag)
            throw QueueTestError.exportFailed
        }

        let outputURL = plan.outputDirectory.appendingPathComponent("\(tag)-out.mp4")
        finishOrder.append(tag)
        return ExportResult(
            outputURL: outputURL,
            duration: plan.totalDuration,
            resolution: plan.outputCanvas,
            fileSize: 1_234
        )
    }
}

@MainActor
@Suite(.serialized) struct JobQueueTests {
    private func jobURLs(_ tag: String, _ names: [String]) -> [URL] {
        names.map { name in
            URL(fileURLWithPath: "/tmp/quilt-queue-tests/\(tag)/\(name)")
        }
    }

    private func fakeInspector() -> JobQueueDependencies.Inspector {
        { urls in
            urls.map { url in
                let tag = url.deletingLastPathComponent().lastPathComponent
                let name = url.lastPathComponent
                if tag.hasPrefix("bad") {
                    return ClipInspection(url: url, outcome: .failure(.hdrUnsupported))
                }
                if name.hasPrefix("skip") {
                    return ClipInspection(url: url, outcome: .failure(.unreadable))
                }
                let clip = Clip(
                    url: url,
                    dates: ClipDates(embeddedCreationDate: Date(timeIntervalSince1970: 1_700_000_000)),
                    videoStartTime: 0,
                    duration: 1.0,
                    displaySize: PixelSize(width: 640, height: 360),
                    frameRate: 30,
                    hasAudio: false
                )
                return ClipInspection(url: url, outcome: .success(clip))
            }
        }
    }

    private func makeQueue(
        exporter: RecordingExporter,
        inspector: JobQueueDependencies.Inspector? = nil
    ) -> JobQueue {
        JobQueue(
            dependencies: JobQueueDependencies(
                inspect: inspector ?? fakeInspector(),
                export: { plan, progress in
                    try await exporter.export(plan: plan, progress: progress)
                }
            )
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 4.0,
        _ condition: @escaping @MainActor () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !(await condition()) {
            if Date() >= deadline {
                Issue.record("Timed out waiting for condition")
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func isEncoding(_ jobID: UUID, in queue: JobQueue) -> Bool {
        guard let job = queue.jobs.first(where: { $0.id == jobID }) else { return false }
        if case .encoding = job.phase { return true }
        return false
    }

    private func isInspecting(_ jobID: UUID, in queue: JobQueue) -> Bool {
        guard let job = queue.jobs.first(where: { $0.id == jobID }) else { return false }
        if case .inspecting = job.phase { return true }
        return false
    }

    private func completion(of job: Job?) -> JobCompletion? {
        guard let job else { return nil }
        if case .completed(let completion) = job.phase { return completion }
        return nil
    }

    // MARK: - Drop filtering and settings

    @Test func enqueueFiltersFoldersDeduplicatesAndCapturesResolution() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("quilt-queue-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = root.appendingPathComponent("a.mov")
        let b = root.appendingPathComponent("b.mov")
        let c = root.appendingPathComponent("c.mov")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        try Data("c".utf8).write(to: c)
        let folderLink = root.appendingPathComponent("folder-link")
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: folder)

        let exporter = RecordingExporter(delayNanoseconds: 20_000_000)
        let queue = makeQueue(exporter: exporter)
        queue.resolutionSetting = .p720

        let firstID = try #require(queue.enqueue(urls: [folder, folderLink, a, a.standardizedFileURL, b]))
        let firstJob = try #require(queue.jobs.first(where: { $0.id == firstID }))
        #expect(firstJob.inputURLs == [a, b])
        #expect(firstJob.resolutionSetting == .p720)
        #expect(queue.jobs.count == 1)

        // A drop with only ignored items creates no job.
        #expect(queue.enqueue(urls: [folder, folderLink]) == nil)
        #expect(queue.jobs.count == 1)

        // Settings are captured per drop; a single valid file is a complete job.
        queue.resolutionSetting = .p480
        let secondID = try #require(queue.enqueue(urls: [c]))
        #expect(queue.jobs.first(where: { $0.id == secondID })?.resolutionSetting == .p480)

        // A drop with only invalid files fails with no valid clips.
        let invalidURL = root.appendingPathComponent("skip.mov")
        try Data("invalid".utf8).write(to: invalidURL)
        let invalidID = try #require(queue.enqueue(urls: [invalidURL]))

        await waitUntil { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }

        let firstFinished = queue.jobs.first(where: { $0.id == firstID })
        let firstCompletion = completion(of: firstFinished)
        #expect(firstCompletion?.resolution == PixelSize(width: 640, height: 360))
        #expect(firstCompletion?.fileSize == 1_234)
        #expect(firstCompletion != nil)

        let secondFinished = queue.jobs.first(where: { $0.id == secondID })
        #expect(completion(of: secondFinished) != nil)
        #expect(secondFinished?.failureMessage == nil)

        let invalidFinished = queue.jobs.first(where: { $0.id == invalidID })
        #expect(invalidFinished?.failureMessage == "No valid videos were found")
        #expect(invalidFinished?.skippedFiles.count == 1)

        let startOrder = await exporter.startOrder
        #expect(startOrder.count == 2)
        #expect(startOrder.allSatisfy { $0.hasPrefix("quilt-queue-drop-") })
    }

    // MARK: - FIFO worker

    @Test func jobsRunOneAtATimeInFIFOOrderAndReportProgress() async throws {
        let exporter = RecordingExporter(delayNanoseconds: 120_000_000)
        let queue = makeQueue(exporter: exporter)

        let job1 = try #require(queue.enqueue(urls: jobURLs("job1", ["a.mov", "b.mov"])))
        let job2 = try #require(queue.enqueue(urls: jobURLs("job2", ["a.mov", "b.mov"])))
        let job3 = try #require(queue.enqueue(urls: jobURLs("job3", ["a.mov", "b.mov"])))

        await waitUntil {
            guard let job = queue.jobs.first(where: { $0.id == job1 }),
                  case .encoding(let progress) = job.phase else {
                return false
            }
            return progress.progress >= 0.2
        }

        let activeJob = try #require(queue.jobs.first(where: { $0.id == job1 }))
        guard case .encoding(let progress) = activeJob.phase else {
            Issue.record("Job 1 was not encoding")
            return
        }
        #expect(progress.progress == 0.2)
        #expect(progress.clipIndex == 1)
        #expect(progress.clipCount == 2)
        #expect(progress.outputResolution == PixelSize(width: 640, height: 360))
        #expect(queue.jobs.first(where: { $0.id == job2 })?.phase == .waiting)
        #expect(queue.jobs.first(where: { $0.id == job3 })?.phase == .waiting)
        #expect(queue.activeJobID == job1)

        await waitUntil(timeout: 5) { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }

        #expect(queue.jobs.map(\.id) == [job1, job2, job3])
        for job in queue.jobs {
            let finished = completion(of: job)
            #expect(finished != nil)
            let expectedTag = job.id == job1 ? "job1" : job.id == job2 ? "job2" : "job3"
            #expect(finished?.outputURL.deletingLastPathComponent().lastPathComponent == expectedTag)
            #expect(finished?.duration == 2.0)
        }
        let startOrder = await exporter.startOrder
        let finishOrder = await exporter.finishOrder
        let maxActive = await exporter.maxActiveCount
        let cancelled = await exporter.cancelled
        #expect(startOrder == ["job1", "job2", "job3"])
        #expect(finishOrder == ["job1", "job2", "job3"])
        #expect(maxActive == 1)
        #expect(cancelled.isEmpty)
    }

    // MARK: - Inspection results and failures

    @Test func inspectionSkipsInvalidFilesAndReportsFailureReasons() async throws {
        let exporter = RecordingExporter(delayNanoseconds: 20_000_000, failureTag: "failjob")
        let queue = makeQueue(exporter: exporter)

        let mixID = try #require(queue.enqueue(urls: jobURLs("mixed", ["a.mov", "b.mov", "skip-c.mov"])))
        let badID = try #require(queue.enqueue(urls: jobURLs("bad", ["a.mov", "b.mov"])))
        let exportFailID = try #require(queue.enqueue(urls: jobURLs("failjob", ["a.mov", "b.mov"])))
        await waitUntil(timeout: 5) { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }

        let mixed = try #require(queue.jobs.first(where: { $0.id == mixID }))
        #expect(mixed.skippedFiles == [
            SkippedFile(url: jobURLs("mixed", ["skip-c.mov"])[0], reason: .unreadable),
        ])
        #expect(mixed.skippedSummary == "1 file skipped — Unsupported or unreadable video")
        #expect(completion(of: mixed) != nil)

        let bad = try #require(queue.jobs.first(where: { $0.id == badID }))
        #expect(bad.skippedFiles.count == 2)
        #expect(bad.skippedFiles.allSatisfy { $0.reason == .hdrUnsupported })
        #expect(bad.skippedSummary == "2 files skipped — HDR video is not supported")
        #expect(bad.failureMessage == "No valid videos were found")
        #expect(completion(of: bad) == nil)

        let failedExport = try #require(queue.jobs.first(where: { $0.id == exportFailID }))
        #expect(failedExport.failureMessage == "Export exploded")
        let startOrder = await exporter.startOrder
        #expect(startOrder == ["mixed", "failjob"])
    }

    // MARK: - Cancellation

    @Test func cancellingQueuedJobRequiresConfirmationAndKeepsActiveJob() async throws {
        let exporter = RecordingExporter(delayNanoseconds: 250_000_000)
        let queue = makeQueue(exporter: exporter)

        let job1 = try #require(queue.enqueue(urls: jobURLs("job1", ["a.mov", "b.mov"])))
        let job2 = try #require(queue.enqueue(urls: jobURLs("job2", ["a.mov", "b.mov"])))
        await waitUntil { self.isEncoding(job1, in: queue) && queue.jobs.first(where: { $0.id == job2 })?.phase == .waiting }

        #expect(queue.requestCancel(jobID: job2))
        guard case .cancelJob(let prompt) = queue.pendingConfirmation else {
            Issue.record("Expected cancel-job prompt")
            return
        }
        #expect(prompt.jobID == job2)
        #expect(!prompt.isProcessing)
        #expect(prompt.title == "Remove Queued Job?")
        #expect(prompt.message == "Remove this queued job? Its videos will not be stitched.")
        #expect(prompt.confirmTitle == "Cancel Job")
        #expect(prompt.declineTitle == "Keep")

        queue.declinePendingConfirmation()
        #expect(queue.pendingConfirmation == nil)
        #expect(queue.jobs.contains { $0.id == job2 })
        #expect(queue.activeJobID == job1)

        #expect(queue.requestCancel(jobID: job2))
        await queue.confirmPendingConfirmation()
        #expect(queue.pendingConfirmation == nil)
        #expect(!queue.jobs.contains { $0.id == job2 })
        #expect(queue.jobs.contains { $0.id == job1 })
        #expect(queue.activeJobID == job1)

        await waitUntil(timeout: 5) { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }
        #expect(completion(of: queue.jobs.first(where: { $0.id == job1 })) != nil)
        let startOrder = await exporter.startOrder
        let cancelled = await exporter.cancelled
        let maxActive = await exporter.maxActiveCount
        #expect(startOrder == ["job1"])
        #expect(cancelled.isEmpty)
        #expect(maxActive == 1)
        #expect(!queue.requestCancel(jobID: job1))
    }

    @Test func cancellingProcessingJobStopsItAndStartsNext() async throws {
        let exporter = RecordingExporter(delayNanoseconds: 250_000_000)
        let queue = makeQueue(exporter: exporter)

        let job1 = try #require(queue.enqueue(urls: jobURLs("job1", ["a.mov", "b.mov"])))
        let job2 = try #require(queue.enqueue(urls: jobURLs("job2", ["a.mov", "b.mov"])))
        await waitUntil { await exporter.startOrder.contains("job1") && self.isEncoding(job1, in: queue) }

        #expect(queue.requestCancel(jobID: job1))
        guard case .cancelJob(let prompt) = queue.pendingConfirmation else {
            Issue.record("Expected cancel-job prompt")
            return
        }
        #expect(prompt.isProcessing)
        #expect(prompt.title == "Cancel Export?")
        #expect(prompt.message == "Cancel the current export? The partial output will be deleted.")
        #expect(prompt.confirmTitle == "Cancel Export")
        #expect(prompt.declineTitle == "Keep")

        // The alert may dismiss itself before the confirm action runs; the
        // captured prompt must still cancel the job.
        queue.declinePendingConfirmation()
        #expect(queue.pendingConfirmation == nil)
        await queue.confirm(.cancelJob(prompt))
        #expect(!queue.jobs.contains { $0.id == job1 })

        await waitUntil(timeout: 5) { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }
        #expect(completion(of: queue.jobs.first(where: { $0.id == job2 })) != nil)
        let startOrder = await exporter.startOrder
        let cancelled = await exporter.cancelled
        let maxActive = await exporter.maxActiveCount
        let activeCount = await exporter.activeCount
        #expect(startOrder == ["job1", "job2"])
        #expect(cancelled == ["job1"])
        #expect(maxActive == 1)
        #expect(activeCount == 0)
    }

    @Test func cancellingDuringInspectionSkipsEncodingAndStartsNext() async throws {
        let exporter = RecordingExporter(delayNanoseconds: 20_000_000)
        let baseInspector = fakeInspector()
        let slowInspector: JobQueueDependencies.Inspector = { urls in
            let tag = urls.first?.deletingLastPathComponent().lastPathComponent ?? ""
            if tag.hasPrefix("slow") {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            return await baseInspector(urls)
        }
        let queue = makeQueue(exporter: exporter, inspector: slowInspector)

        let job1 = try #require(queue.enqueue(urls: jobURLs("slow1", ["a.mov", "b.mov"])))
        let job2 = try #require(queue.enqueue(urls: jobURLs("job2", ["a.mov", "b.mov"])))
        await waitUntil { self.isInspecting(job1, in: queue) }

        #expect(queue.requestCancel(jobID: job1))
        guard case .cancelJob(let prompt) = queue.pendingConfirmation else {
            Issue.record("Expected cancel-job prompt")
            return
        }
        #expect(prompt.isProcessing)

        await queue.confirmPendingConfirmation()
        #expect(!queue.jobs.contains { $0.id == job1 })

        await waitUntil(timeout: 5) { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }
        #expect(completion(of: queue.jobs.first(where: { $0.id == job2 })) != nil)
        let startOrder = await exporter.startOrder
        let cancelled = await exporter.cancelled
        #expect(startOrder == ["job2"])
        #expect(cancelled.isEmpty)
    }

    // MARK: - Finished rows

    @Test func finishedRowsCanBeDismissedOrClearedWithoutTouchingActiveWork() async throws {
        let exporter = RecordingExporter(delayNanoseconds: 100_000_000)
        let queue = makeQueue(exporter: exporter)

        let goodID = try #require(queue.enqueue(urls: jobURLs("good", ["a.mov", "b.mov"])))
        let badID = try #require(queue.enqueue(urls: jobURLs("bad", ["a.mov", "b.mov"])))
        await waitUntil(timeout: 5) { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }

        queue.dismissJob(id: badID)
        #expect(queue.jobs.map(\.id) == [goodID])
        queue.dismissJob(id: goodID)
        #expect(queue.jobs.isEmpty)

        let activeID = try #require(queue.enqueue(urls: jobURLs("active", ["a.mov", "b.mov"])))
        let waitingID = try #require(queue.enqueue(urls: jobURLs("waiting", ["a.mov", "b.mov"])))
        await waitUntil { self.isEncoding(activeID, in: queue) }

        queue.dismissJob(id: activeID)
        queue.dismissJob(id: waitingID)
        #expect(queue.jobs.map(\.id) == [activeID, waitingID])

        queue.clearFinished()
        #expect(queue.jobs.map(\.id) == [activeID, waitingID])

        await waitUntil(timeout: 5) { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }
        queue.clearFinished()
        #expect(queue.jobs.isEmpty)
    }

    // MARK: - Quit

    @Test func quitRequiresConfirmationAndCancelsAllUnfinishedJobs() async throws {
        let exporter = RecordingExporter(delayNanoseconds: 400_000_000)
        let queue = makeQueue(exporter: exporter)

        #expect(!queue.requestQuit())
        #expect(queue.pendingConfirmation == nil)

        let job1 = try #require(queue.enqueue(urls: jobURLs("job1", ["a.mov", "b.mov"])))
        _ = try #require(queue.enqueue(urls: jobURLs("job2", ["a.mov", "b.mov"])))
        await waitUntil { await exporter.startOrder.contains("job1") && self.isEncoding(job1, in: queue) }

        #expect(queue.requestQuit())
        guard case .quit(let prompt) = queue.pendingConfirmation else {
            Issue.record("Expected quit prompt")
            return
        }
        #expect(prompt.unfinishedCount == 2)
        #expect(prompt.hasProcessing)
        #expect(prompt.title == "Quit Quilt?")
        #expect(prompt.message == "Quit and cancel the remaining jobs? The partial output will be deleted.")
        #expect(prompt.confirmTitle == "Quit")
        #expect(prompt.declineTitle == "Cancel")

        queue.declinePendingConfirmation()
        #expect(queue.pendingConfirmation == nil)
        #expect(queue.unfinishedJobCount == 2)
        #expect(queue.activeJobID == job1)

        #expect(queue.requestQuit())
        await queue.confirmPendingConfirmation()
        #expect(queue.pendingConfirmation == nil)
        #expect(queue.jobs.isEmpty)
        #expect(queue.unfinishedJobCount == 0)
        #expect(queue.activeJobID == nil)
        let startOrder = await exporter.startOrder
        let cancelled = await exporter.cancelled
        let activeCount = await exporter.activeCount
        let maxActive = await exporter.maxActiveCount
        #expect(startOrder == ["job1"])
        #expect(cancelled == ["job1"])
        #expect(activeCount == 0)
        #expect(maxActive == 1)
    }

    // MARK: - Live wiring

    @Test func liveQueueCompletesAJob() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quilt-queue-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var options = SyntheticClipOptions()
        options.width = 320
        options.height = 240
        options.duration = 0.2
        options.frameRate = 30
        options.includeAudio = false
        let first = directory.appendingPathComponent("a.mov")
        let second = directory.appendingPathComponent("b.mov")
        try await SyntheticClipFactory.write(to: first, options: options)
        try await SyntheticClipFactory.write(to: second, options: options)

        let queue = JobQueue()
        let jobID = try #require(queue.enqueue(urls: [first, second]))
        await waitUntil(timeout: 8) { queue.unfinishedJobCount == 0 && queue.activeJobID == nil }

        let job = try #require(queue.jobs.first(where: { $0.id == jobID }))
        let result = try #require(completion(of: job))
        #expect(FileManager.default.fileExists(atPath: result.outputURL.path))
        #expect(result.outputURL.deletingLastPathComponent().path == directory.path)
        #expect(result.outputURL.pathExtension == "mp4")
        #expect(result.resolution == PixelSize(width: 320, height: 240))
        #expect(result.duration > 0)
        #expect(result.fileSize > 0)

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(!names.contains { $0.hasPrefix(".quilt-") || $0.contains(".partial.") })
    }
}
