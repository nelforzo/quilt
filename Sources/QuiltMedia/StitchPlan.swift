import Foundation
import QuiltCore

/// A fully resolved stitch plan: chronological clips, output canvas, timing,
/// bitrate target, and where the output belongs.
public struct StitchPlan: Sendable, Equatable {
    /// Valid clips sorted oldest first.
    public let clips: [Clip]
    public let setting: ResolutionSetting
    public let maxCanvas: PixelSize
    public let outputCanvas: PixelSize
    public let frameRate: Double
    public let totalDuration: TimeInterval
    public let outputDirectory: URL
    public let filenameDate: Date
    public let targetVideoBitrate: Int

    public init(
        clips: [Clip],
        setting: ResolutionSetting,
        maxCanvas: PixelSize,
        outputCanvas: PixelSize,
        frameRate: Double,
        totalDuration: TimeInterval,
        outputDirectory: URL,
        filenameDate: Date,
        targetVideoBitrate: Int
    ) {
        self.clips = clips
        self.setting = setting
        self.maxCanvas = maxCanvas
        self.outputCanvas = outputCanvas
        self.frameRate = frameRate
        self.totalDuration = totalDuration
        self.outputDirectory = outputDirectory
        self.filenameDate = filenameDate
        self.targetVideoBitrate = targetVideoBitrate
    }
}

public enum StitchError: Error, Equatable, Sendable, LocalizedError {
    case insufficientClips
    case sourceUnavailable(String)
    case sourceUnreadable(String)
    case destinationNotWritable(String)
    case encodingFailed(String)
    case namingFailed

    public var errorDescription: String? {
        switch self {
        case .insufficientClips:
            "At least 2 valid videos are required"
        case .sourceUnavailable(let name):
            "Source video is no longer available: \(name)"
        case .sourceUnreadable(let name):
            "Source video could not be read: \(name)"
        case .destinationNotWritable(let path):
            "Output folder is not writable: \(path)"
        case .encodingFailed(let detail):
            "Export failed: \(detail)"
        case .namingFailed:
            "Could not create a unique output filename"
        }
    }
}
