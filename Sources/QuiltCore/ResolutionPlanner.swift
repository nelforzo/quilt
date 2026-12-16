import Foundation

public struct PixelSize: Sendable, Equatable, Hashable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var area: Int {
        width * height
    }

    public var shortSide: Int {
        min(width, height)
    }
}

/// The resolution setting captured by a job when it is dropped.
public enum ResolutionSetting: String, CaseIterable, Sendable, Identifiable {
    case max
    case p1080
    case p720
    case p480

    public var id: Self { self }

    public var title: String {
        switch self {
        case .max: "Max"
        case .p1080: "1080p"
        case .p720: "720p"
        case .p480: "480p"
        }
    }

    /// Target for the output's shorter side, or nil for the max canvas.
    public var targetShortSide: Int? {
        switch self {
        case .max: nil
        case .p1080: 1080
        case .p720: 720
        case .p480: 480
        }
    }
}

public enum ResolutionPlanner {
    /// Upright display size: applies any quarter-turn rotation, then rounds
    /// each dimension down to an even integer (minimum 2).
    public static func displaySize(
        naturalWidth: Int,
        naturalHeight: Int,
        quarterTurns: Int = 0
    ) -> PixelSize {
        let normalizedTurns = ((quarterTurns % 4) + 4) % 4
        let swapsDimensions = normalizedTurns % 2 == 1
        let width = swapsDimensions ? naturalHeight : naturalWidth
        let height = swapsDimensions ? naturalWidth : naturalHeight
        return normalizedDisplaySize(width: width, height: height)
    }

    /// Rounds each dimension down to an even integer (minimum 2).
    public static func normalizedDisplaySize(width: Int, height: Int) -> PixelSize {
        PixelSize(width: evenFloor(width), height: evenFloor(height))
    }

    /// The display size with the largest area. Ties go to larger width, then to
    /// the earliest size in the given (chronological) order.
    public static func maxCanvas(forDisplaySizes sizes: [PixelSize]) -> PixelSize? {
        var best: PixelSize?
        for rawSize in sizes {
            let size = normalizedDisplaySize(width: rawSize.width, height: rawSize.height)
            guard let current = best else {
                best = size
                continue
            }
            if size.area > current.area || (size.area == current.area && size.width > current.width) {
                best = size
            }
        }
        return best
    }

    /// Applies the resolution setting to the max canvas. Never upscales and
    /// always returns an even-dimensioned canvas.
    public static func outputCanvas(maxCanvas: PixelSize, setting: ResolutionSetting) -> PixelSize {
        let canvas = normalizedDisplaySize(width: maxCanvas.width, height: maxCanvas.height)
        guard let target = setting.targetShortSide else {
            return canvas
        }

        let short = canvas.shortSide
        guard target < short else {
            return canvas
        }

        let scale = Double(target) / Double(short)
        return PixelSize(
            width: nearestEven(Double(canvas.width) * scale),
            height: nearestEven(Double(canvas.height) * scale)
        )
    }

    private static func evenFloor(_ value: Int) -> Int {
        let positive = max(0, value)
        return max(2, positive - (positive % 2))
    }

    private static func nearestEven(_ value: Double) -> Int {
        let clamped = max(0, value)
        let rounded = Int((clamped / 2).rounded(.toNearestOrAwayFromZero)) * 2
        return max(2, rounded)
    }
}
