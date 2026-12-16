import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import QuiltCore

/// Probes and validates dropped video files with AVFoundation.
public enum MediaInspector {
    public static let fallbackFrameRate: Double = 30

    private static let hdrTransferFunctions: Set<String> = [
        kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String,
        kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String,
    ]

    /// Inspects URLs in order. Never throws: each URL yields a clip or a skip reason.
    public static func inspect(urls: [URL]) async -> [ClipInspection] {
        var results: [ClipInspection] = []
        results.reserveCapacity(urls.count)
        for url in urls {
            results.append(await inspect(url: url))
        }
        return results
    }

    public static func inspect(url: URL) async -> ClipInspection {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return ClipInspection(url: url, outcome: .failure(.fileNotFound))
        }
        guard !isDirectory.boolValue else {
            return ClipInspection(url: url, outcome: .failure(.notAFile))
        }

        let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey,
            .creationDateKey,
            .contentModificationDateKey,
        ])
        if values?.isRegularFile == false {
            return ClipInspection(url: url, outcome: .failure(.notAFile))
        }

        let asset = AVURLAsset(url: url)

        do {
            let tracks = try await asset.load(.tracks)
            guard !tracks.isEmpty else {
                return ClipInspection(url: url, outcome: .failure(.unreadable))
            }
            guard let videoTrack = tracks.first(where: { $0.mediaType == .video }) else {
                return ClipInspection(url: url, outcome: .failure(.noVideoTrack))
            }
            guard try await asset.load(.isPlayable) else {
                return ClipInspection(url: url, outcome: .failure(.unreadable))
            }

            let timeRange = try await videoTrack.load(.timeRange)
            guard isUsableDuration(timeRange.duration) else {
                return ClipInspection(url: url, outcome: .failure(.invalidDuration))
            }

            let naturalSize = try await videoTrack.load(.naturalSize)
            guard naturalSize.width > 0, naturalSize.height > 0 else {
                return ClipInspection(url: url, outcome: .failure(.unreadable))
            }

            let formatDescriptions = try await videoTrack.load(.formatDescriptions)
            if formatDescriptions.contains(where: { isHDR(formatDescription: $0) }) {
                return ClipInspection(url: url, outcome: .failure(.hdrUnsupported))
            }

            let preferredTransform = try await videoTrack.load(.preferredTransform)
            let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
            let hasAudio = await hasUsableAudio(in: tracks)
            let embeddedCreationDate = await embeddedCreationDate(from: asset)

            let duration = timeRange.duration.seconds
            let startSeconds = timeRange.start.seconds
            let clip = Clip(
                url: url,
                dates: ClipDates(
                    embeddedCreationDate: embeddedCreationDate,
                    fileCreationDate: values?.creationDate,
                    contentModificationDate: values?.contentModificationDate
                ),
                videoStartTime: startSeconds.isFinite ? startSeconds : 0,
                duration: duration,
                displaySize: displaySize(
                    naturalSize: naturalSize,
                    preferredTransform: preferredTransform
                ),
                frameRate: normalizedFrameRate(nominalFrameRate),
                hasAudio: hasAudio
            )
            return ClipInspection(url: url, outcome: .success(clip))
        } catch {
            return ClipInspection(url: url, outcome: .failure(.unreadable))
        }
    }

    // MARK: - Pure helpers (internal for tests)

    static func isUsableDuration(_ duration: CMTime) -> Bool {
        guard duration.isValid else { return false }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0
    }

    static func normalizedFrameRate(_ reported: Float) -> Double {
        let value = Double(reported)
        return value.isFinite && value > 0 ? value : fallbackFrameRate
    }

    static func isHDR(formatDescription: CMFormatDescription) -> Bool {
        guard let extensions = CMFormatDescriptionGetExtensions(formatDescription) as? [String: Any] else {
            return false
        }
        let keys = [
            kCMFormatDescriptionExtension_TransferFunction as String,
            kCMFormatDescriptionExtension_AlternativeTransferCharacteristics as String,
        ]
        for key in keys {
            if let transfer = extensions[key] as? String, hdrTransferFunctions.contains(transfer) {
                return true
            }
        }
        return false
    }

    static func parseCreationDate(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: trimmed) {
            return date
        }

        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFractional.date(from: trimmed) {
            return date
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
            "yyyy-MM-dd HH:mm:ss Z",
            "yyyy-MM-dd HH:mm:ssZ",
            "yyyy-MM-dd",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }
        return nil
    }

    // MARK: - Private helpers

    private static func displaySize(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform
    ) -> PixelSize {
        let rect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        return ResolutionPlanner.normalizedDisplaySize(
            width: Int(abs(rect.width).rounded()),
            height: Int(abs(rect.height).rounded())
        )
    }

    private static func hasUsableAudio(in tracks: [AVAssetTrack]) async -> Bool {
        guard let audioTrack = tracks.first(where: { $0.mediaType == .audio }) else {
            return false
        }
        guard let timeRange = try? await audioTrack.load(.timeRange) else {
            return false
        }
        return isUsableDuration(timeRange.duration)
    }

    private static func embeddedCreationDate(from asset: AVURLAsset) async -> Date? {
        guard let metadata = try? await asset.load(.commonMetadata) else {
            return nil
        }
        for item in metadata where item.commonKey == .commonKeyCreationDate {
            if let date = try? await item.load(.dateValue) {
                return date
            }
            if let string = try? await item.load(.stringValue),
               let date = parseCreationDate(string) {
                return date
            }
        }
        return nil
    }
}
