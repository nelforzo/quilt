import Foundation
import QuiltCore

/// A validated SDR video clip with the metadata needed for stitching.
public struct Clip: Sendable, Equatable {
    public let url: URL
    public let dates: ClipDates
    /// Start time of the clip's video track, before trimming the leading offset.
    public let videoStartTime: TimeInterval
    /// Duration of the clip's first video track in seconds.
    public let duration: TimeInterval
    /// Upright display size, with even dimensions.
    public let displaySize: PixelSize
    /// Nominal frame rate, or 30 when the source reports no usable rate.
    public let frameRate: Double
    public let hasAudio: Bool

    public init(
        url: URL,
        dates: ClipDates,
        videoStartTime: TimeInterval,
        duration: TimeInterval,
        displaySize: PixelSize,
        frameRate: Double,
        hasAudio: Bool
    ) {
        self.url = url
        self.dates = dates
        self.videoStartTime = videoStartTime
        self.duration = duration
        self.displaySize = displaySize
        self.frameRate = frameRate
        self.hasAudio = hasAudio
    }

    /// Effective chronological timestamp used for sorting and naming.
    public var timestamp: Date {
        Chronology.effectiveTimestamp(for: dates)
    }
}

/// Why a dropped file was excluded from a job.
public enum ClipSkipReason: Error, Equatable, Sendable {
    case notAFile
    case fileNotFound
    case unreadable
    case noVideoTrack
    case invalidDuration
    case hdrUnsupported

    public var message: String {
        switch self {
        case .notAFile: "Not a file"
        case .fileNotFound: "File not found"
        case .unreadable: "Unsupported or unreadable video"
        case .noVideoTrack: "No video track"
        case .invalidDuration: "Video has no playable duration"
        case .hdrUnsupported: "HDR video is not supported"
        }
    }
}

/// The result of inspecting one dropped URL.
public struct ClipInspection: Sendable, Equatable {
    public let url: URL
    public let outcome: Result<Clip, ClipSkipReason>

    public init(url: URL, outcome: Result<Clip, ClipSkipReason>) {
        self.url = url
        self.outcome = outcome
    }

    public var clip: Clip? {
        try? outcome.get()
    }

    public var skipReason: ClipSkipReason? {
        if case .failure(let reason) = outcome {
            return reason
        }
        return nil
    }
}
