import CoreGraphics
import Foundation
import QuiltCore

/// Builds the stitch plan and the AVFoundation composition used for export.
public enum CompositionBuilder {
    public static let maximumFrameRate: Double = 60
    public static let audioSampleRate: Double = 48_000
    public static let minimumVideoBitrate = 800_000
    public static let maximumVideoBitrate = 25_000_000

    /// Sorts clips chronologically and resolves resolution, frame rate,
    /// bitrate, duration, and output location.
    public static func makePlan(for clips: [Clip], setting: ResolutionSetting) throws -> StitchPlan {
        guard clips.count >= 2 else {
            throw StitchError.insufficientClips
        }

        let sorted = Chronology.sorted(clips, url: \.url, dates: \.dates)
        guard let earliest = sorted.first,
              let maxCanvas = ResolutionPlanner.maxCanvas(forDisplaySizes: sorted.map(\.displaySize))
        else {
            throw StitchError.insufficientClips
        }

        let outputCanvas = ResolutionPlanner.outputCanvas(maxCanvas: maxCanvas, setting: setting)
        let highestSourceRate = sorted
            .map(\.frameRate)
            .filter { $0.isFinite && $0 > 0 }
            .max() ?? MediaInspector.fallbackFrameRate
        let frameRate = min(maximumFrameRate, highestSourceRate)
        let totalDuration = sorted.reduce(0.0) { $0 + $1.duration }
        let bitrate = targetVideoBitrate(
            width: outputCanvas.width,
            height: outputCanvas.height,
            frameRate: frameRate
        )

        return StitchPlan(
            clips: sorted,
            setting: setting,
            maxCanvas: maxCanvas,
            outputCanvas: outputCanvas,
            frameRate: frameRate,
            totalDuration: totalDuration,
            outputDirectory: earliest.url.deletingLastPathComponent(),
            filenameDate: earliest.timestamp,
            targetVideoBitrate: bitrate
        )
    }

    /// About 0.07 bits per pixel per frame, clamped to 800 kbps–25 Mbps.
    public static func targetVideoBitrate(width: Int, height: Int, frameRate: Double) -> Int {
        let raw = 0.07 * Double(width) * Double(height) * frameRate
        let clamped = min(
            Double(maximumVideoBitrate),
            max(Double(minimumVideoBitrate), raw)
        )
        return Int(clamped.rounded())
    }

    // MARK: - Geometry

    /// Transform that uprights a clip and aspect-fits it, centered, in the
    /// output canvas.
    static func fitTransform(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        canvas: PixelSize
    ) throws -> CGAffineTransform {
        guard naturalSize.width > 0, naturalSize.height > 0 else {
            throw StitchError.sourceUnreadable("video")
        }

        let uprightRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let uprightWidth = abs(uprightRect.width)
        let uprightHeight = abs(uprightRect.height)
        guard uprightWidth > 0, uprightHeight > 0 else {
            throw StitchError.sourceUnreadable("video")
        }

        let normalized = preferredTransform.concatenating(
            CGAffineTransform(translationX: -uprightRect.minX, y: -uprightRect.minY)
        )
        let scale = min(
            CGFloat(canvas.width) / uprightWidth,
            CGFloat(canvas.height) / uprightHeight
        )
        let offsetX = (CGFloat(canvas.width) - uprightWidth * scale) / 2
        let offsetY = (CGFloat(canvas.height) - uprightHeight * scale) / 2
        let fit = CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: scale,
            tx: offsetX,
            ty: offsetY
        )
        return normalized.concatenating(fit)
    }

    private static func fitTransform(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        canvas: PixelSize,
        filename: String
    ) throws -> CGAffineTransform {
        do {
            return try fitTransform(
                naturalSize: naturalSize,
                preferredTransform: preferredTransform,
                canvas: canvas
            )
        } catch {
            throw StitchError.sourceUnreadable(filename)
        }
    }
}
