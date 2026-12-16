import Foundation
import QuiltCore

enum DisplayFormat {
    static func resolution(_ size: PixelSize) -> String {
        "\(size.width) × \(size.height)"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remaining = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remaining)
        }
        return String(format: "%d:%02d", minutes, remaining)
    }

    static func videoCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "video" : "videos")"
    }

    static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
