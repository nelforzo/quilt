import Foundation
import QuiltCore

/// A file that was part of a drop but could not be used as a clip.
public struct SkippedFile: Sendable, Equatable, Identifiable {
    public let url: URL
    public let reason: ClipSkipReason

    public init(url: URL, reason: ClipSkipReason) {
        self.url = url
        self.reason = reason
    }

    public var id: URL { url }
    public var filename: String { url.lastPathComponent }
    public var message: String { reason.message }
}

/// Progress reported while a job is encoding.
public struct JobEncodingProgress: Sendable, Equatable {
    /// Overall progress from 0 to 1.
    public let progress: Double
    /// One-based index of the clip being encoded.
    public let clipIndex: Int
    public let clipCount: Int
    public let outputResolution: PixelSize

    public init(progress: Double, clipIndex: Int, clipCount: Int, outputResolution: PixelSize) {
        self.progress = progress
        self.clipIndex = clipIndex
        self.clipCount = clipCount
        self.outputResolution = outputResolution
    }
}

public struct JobCompletion: Sendable, Equatable {
    public let outputURL: URL
    public let resolution: PixelSize
    public let duration: TimeInterval
    public let fileSize: Int64

    public init(outputURL: URL, resolution: PixelSize, duration: TimeInterval, fileSize: Int64) {
        self.outputURL = outputURL
        self.resolution = resolution
        self.duration = duration
        self.fileSize = fileSize
    }
}

public struct JobFailure: Sendable, Equatable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

public enum JobPhase: Sendable, Equatable {
    case waiting
    case inspecting
    case encoding(JobEncodingProgress)
    case completed(JobCompletion)
    case failed(JobFailure)
}

/// One dropped bundle of videos and its progress through the queue.
public struct Job: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let inputURLs: [URL]
    public let resolutionSetting: ResolutionSetting
    public let createdAt: Date
    public var phase: JobPhase
    public var skippedFiles: [SkippedFile]

    public init(
        id: UUID,
        inputURLs: [URL],
        resolutionSetting: ResolutionSetting,
        createdAt: Date,
        phase: JobPhase = .waiting,
        skippedFiles: [SkippedFile] = []
    ) {
        self.id = id
        self.inputURLs = inputURLs
        self.resolutionSetting = resolutionSetting
        self.createdAt = createdAt
        self.phase = phase
        self.skippedFiles = skippedFiles
    }

    public var isUnfinished: Bool {
        switch phase {
        case .waiting, .inspecting, .encoding:
            true
        case .completed, .failed:
            false
        }
    }

    public var isFinished: Bool {
        !isUnfinished
    }

    public var failureMessage: String? {
        if case .failed(let failure) = phase {
            return failure.message
        }
        return nil
    }

    /// e.g. "1 file skipped — HDR video is not supported".
    public var skippedSummary: String? {
        guard !skippedFiles.isEmpty else { return nil }
        var seen = Set<String>()
        var reasons: [String] = []
        for file in skippedFiles {
            let message = file.reason.message
            if seen.insert(message).inserted {
                reasons.append(message)
            }
        }
        let noun = skippedFiles.count == 1 ? "file" : "files"
        return "\(skippedFiles.count) \(noun) skipped — \(reasons.joined(separator: ", "))"
    }
}

/// Details shown before canceling a waiting or processing job.
public struct JobCancelPrompt: Sendable, Equatable {
    public let jobID: UUID
    public let isProcessing: Bool

    public init(jobID: UUID, isProcessing: Bool) {
        self.jobID = jobID
        self.isProcessing = isProcessing
    }

    public var title: String {
        isProcessing ? "Cancel Export?" : "Remove Queued Job?"
    }

    public var message: String {
        if isProcessing {
            "Cancel the current export? The partial output will be deleted."
        } else {
            "Remove this queued job? Its videos will not be stitched."
        }
    }

    public var confirmTitle: String {
        isProcessing ? "Cancel Export" : "Cancel Job"
    }

    public var declineTitle: String { "Keep" }
}

/// Details shown before quitting with unfinished jobs.
public struct QuitPrompt: Sendable, Equatable {
    public let unfinishedCount: Int
    public let hasProcessing: Bool

    public init(unfinishedCount: Int, hasProcessing: Bool) {
        self.unfinishedCount = unfinishedCount
        self.hasProcessing = hasProcessing
    }

    public var title: String { "Quit Quilt?" }

    public var message: String {
        if hasProcessing {
            "Quit and cancel the remaining jobs? The partial output will be deleted."
        } else {
            "Quit and cancel the remaining jobs?"
        }
    }

    public var confirmTitle: String { "Quit" }
    public var declineTitle: String { "Cancel" }
}

public enum ConfirmationPrompt: Sendable, Equatable {
    case cancelJob(JobCancelPrompt)
    case quit(QuitPrompt)
}
