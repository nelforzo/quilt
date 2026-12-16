import AVFoundation
import AudioToolbox
import CoreGraphics
import CoreMedia
import Foundation
import QuiltCore
import Testing
@testable import QuiltMedia

private enum TestFailure: Error {
    case failed(String)
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []

    func append(_ value: Double) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(value)
    }

    var values: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private struct RGBColor {
    let r: Int
    let g: Int
    let b: Int
}

private struct FrameSample {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    func color(x: Int, y: Int) -> RGBColor {
        let index = (y * width + x) * 4
        return RGBColor(
            r: Int(pixels[index]),
            g: Int(pixels[index + 1]),
            b: Int(pixels[index + 2])
        )
    }

    var center: RGBColor { color(x: width / 2, y: height / 2) }
    var left: RGBColor { color(x: 20, y: height / 2) }
    var right: RGBColor { color(x: width - 21, y: height / 2) }
}

private struct OutputMediaInfo {
    let duration: Double
    let videoDuration: Double
    let videoSize: CGSize
    let videoTransform: CGAffineTransform
    let videoFrameRate: Double
    let videoCodec: UInt32
    let audioCodec: UInt32?
    let audioSampleRate: Double?
    let audioChannels: UInt32?
    let audioDuration: Double?
}

@Suite(.serialized) struct ExportServiceTests {
    private func withTemporaryDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quilt-export-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    private func writeAndInspect(url: URL, options: SyntheticClipOptions) async throws -> Clip {
        try await SyntheticClipFactory.write(to: url, options: options)
        let inspection = await MediaInspector.inspect(url: url)
        return try #require(inspection.clip)
    }

    private func partialFiles(in directory: URL) throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        return names.filter { $0.hasPrefix(".quilt-") || $0.contains(".partial.") }
    }

    private func mediaInfo(for url: URL) async throws -> OutputMediaInfo {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let tracks = try await asset.load(.tracks)
        guard let videoTrack = tracks.first(where: { $0.mediaType == .video }) else {
            throw TestFailure.failed("Output has no video track")
        }

        let videoDuration = try await videoTrack.load(.timeRange).duration.seconds
        let videoSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let frameRate = Double(try await videoTrack.load(.nominalFrameRate))
        let videoFormats = try await videoTrack.load(.formatDescriptions)
        let videoCodec = videoFormats.first.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0

        var audioCodec: UInt32?
        var audioSampleRate: Double?
        var audioChannels: UInt32?
        var audioDuration: Double?
        if let audioTrack = tracks.first(where: { $0.mediaType == .audio }) {
            let audioFormats = try await audioTrack.load(.formatDescriptions)
            if let format = audioFormats.first {
                audioCodec = CMFormatDescriptionGetMediaSubType(format)
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                    audioSampleRate = asbd.mSampleRate
                    audioChannels = asbd.mChannelsPerFrame
                }
            }
            audioDuration = try await audioTrack.load(.timeRange).duration.seconds
        }

        return OutputMediaInfo(
            duration: duration,
            videoDuration: videoDuration,
            videoSize: videoSize,
            videoTransform: transform,
            videoFrameRate: frameRate,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            audioSampleRate: audioSampleRate,
            audioChannels: audioChannels,
            audioDuration: audioDuration
        )
    }

    private func sampleFrame(url: URL, at seconds: Double) async throws -> FrameSample {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await generator.image(
            at: CMTime(seconds: seconds, preferredTimescale: 600)
        )
        let image = result.image
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            throw TestFailure.failed("Could not create a bitmap context")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return FrameSample(width: width, height: height, pixels: pixels)
    }

    private func outputAudioSamples(url: URL) async throws -> [Int16] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        guard let audioTrack = tracks.first(where: { $0.mediaType == .audio }) else {
            throw TestFailure.failed("Output has no audio track")
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw TestFailure.failed("Audio reader output was not accepted")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw TestFailure.failed(reader.error?.localizedDescription ?? "Audio reader failed")
        }

        var allSamples: [Int16] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let length = CMBlockBufferGetDataLength(blockBuffer)
            var data = Data(count: length)
            let status = data.withUnsafeMutableBytes { rawBuffer -> OSStatus in
                guard let base = rawBuffer.baseAddress else {
                    return OSStatus(kCMBlockBufferBadCustomBlockSourceErr)
                }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: length,
                    destination: base
                )
            }
            guard status == kCMBlockBufferNoErr else {
                throw TestFailure.failed("Could not copy output audio data")
            }
            let sampleCount = length / MemoryLayout<Int16>.size
            var chunk = [Int16](repeating: 0, count: sampleCount)
            data.withUnsafeBytes { rawBuffer in
                for index in 0..<sampleCount {
                    chunk[index] = Int16(
                        littleEndian: rawBuffer.loadUnaligned(
                            fromByteOffset: index * 2,
                            as: Int16.self
                        )
                    )
                }
            }
            allSamples.append(contentsOf: chunk)
        }
        guard reader.status == .completed else {
            throw TestFailure.failed(reader.error?.localizedDescription ?? "Audio reader did not complete")
        }
        return allSamples
    }

    private func peak(
        in samples: [Int16],
        fromFrame startFrame: Int,
        toFrame endFrame: Int,
        channel: Int
    ) -> Int {
        let channels = 2
        let totalFrames = samples.count / channels
        let start = max(0, startFrame)
        let end = min(totalFrames, endFrame)
        var result = 0
        guard start < end else { return 0 }
        for frame in start..<end {
            let value = abs(Int(samples[frame * channels + channel]))
            result = max(result, value)
        }
        return result
    }

    private func isBlue(_ color: RGBColor) -> Bool {
        color.b > 120 && color.b > color.r + 50 && color.b > color.g + 50
    }

    private func isRed(_ color: RGBColor) -> Bool {
        color.r > 120 && color.r > color.g + 50 && color.r > color.b + 50
    }

    private func isGreen(_ color: RGBColor) -> Bool {
        color.g > 100 && color.g > color.r + 40 && color.g > color.b + 40
    }

    private func isBlack(_ color: RGBColor) -> Bool {
        max(color.r, color.g, color.b) < 60
    }

    private func expectHEVCAndAAC(_ info: OutputMediaInfo) {
        #expect(info.videoCodec == UInt32(kCMVideoCodecType_HEVC))
        #expect(info.audioCodec == UInt32(kAudioFormatMPEG4AAC))
        #expect(info.audioSampleRate == 48_000)
        #expect(info.audioChannels == 2)
    }

    private func nearestPaletteColor(_ color: RGBColor) -> String {
        let palette: [(String, RGBColor)] = [
            ("red", RGBColor(r: 220, g: 40, b: 40)),
            ("green", RGBColor(r: 40, g: 200, b: 60)),
            ("blue", RGBColor(r: 40, g: 70, b: 220)),
            ("yellow", RGBColor(r: 220, g: 200, b: 40)),
        ]
        func distance(_ other: RGBColor) -> Int {
            let dr = color.r - other.r
            let dg = color.g - other.g
            let db = color.b - other.b
            return dr * dr + dg * dg + db * db
        }
        return palette.min { distance($0.1) < distance($1.1) }!.0
    }

    // MARK: - Tests

    @Test func exportsChronologicalClipsWithHEVCAndAACAndProgress() async throws {
        try await withTemporaryDirectory { root in
            let earlyDirectory = root.appendingPathComponent("early", isDirectory: true)
            let lateDirectory = root.appendingPathComponent("late", isDirectory: true)
            try FileManager.default.createDirectory(at: earlyDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: lateDirectory, withIntermediateDirectories: true)

            var blueOptions = SyntheticClipOptions()
            blueOptions.width = 640
            blueOptions.height = 360
            blueOptions.duration = 0.8
            blueOptions.frameRate = 30
            blueOptions.includeAudio = false
            blueOptions.color = (30, 70, 220)
            blueOptions.creationDate = "2025-01-01T12:00:00Z"
            let blueClip = try await writeAndInspect(
                url: earlyDirectory.appendingPathComponent("blue.mov"),
                options: blueOptions
            )

            var redOptions = SyntheticClipOptions()
            redOptions.width = 640
            redOptions.height = 360
            redOptions.duration = 0.8
            redOptions.frameRate = 30
            redOptions.includeAudio = true
            redOptions.audioChannels = 1
            redOptions.audioSampleRate = 44_100
            redOptions.audioToneFrequency = 440
            redOptions.color = (220, 40, 30)
            redOptions.creationDate = "2025-01-02T12:00:00Z"
            let redClip = try await writeAndInspect(
                url: lateDirectory.appendingPathComponent("red.mov"),
                options: redOptions
            )

            let plan = try CompositionBuilder.makePlan(for: [redClip, blueClip], setting: .max)
            #expect(plan.clips.map(\.url) == [blueClip.url, redClip.url])
            #expect(plan.outputDirectory.path == earlyDirectory.path)
            #expect(plan.outputCanvas == PixelSize(width: 640, height: 360))

            let recorder = ProgressRecorder()
            let result = try await ExportService.export(plan: plan) { value in
                recorder.append(value)
            }

            #expect(result.outputURL.deletingLastPathComponent().path == earlyDirectory.path)
            #expect(result.outputURL.pathExtension == "mp4")
            #expect(result.outputURL.lastPathComponent.count == 19)
            let expectedPrefix = OutputNamer.datePrefix(for: plan.filenameDate)
            #expect(result.outputURL.lastPathComponent.hasPrefix("\(expectedPrefix)-"))
            #expect(FileManager.default.fileExists(atPath: result.outputURL.path))
            let actualSize = (try FileManager.default.attributesOfItem(atPath: result.outputURL.path)[.size] as? NSNumber)?.int64Value
            #expect(result.fileSize > 0)
            #expect(result.fileSize == actualSize)
            #expect(result.resolution == plan.outputCanvas)
            #expect(try partialFiles(in: earlyDirectory).isEmpty)
            let lateNames = try FileManager.default.contentsOfDirectory(atPath: lateDirectory.path)
            #expect(lateNames == ["red.mov"])

            let progressValues = recorder.values
            #expect(!progressValues.isEmpty)
            #expect(progressValues.allSatisfy { $0 >= 0 && $0 <= 1 })
            #expect(zip(progressValues, progressValues.dropFirst()).allSatisfy { $0 <= $1 })
            #expect(progressValues.last == 1.0)

            let info = try await mediaInfo(for: result.outputURL)
            expectHEVCAndAAC(info)
            #expect(abs(info.duration - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)
            #expect(info.videoSize == CGSize(width: 640, height: 360))
            #expect(info.videoTransform.isIdentity)
            #expect(abs(info.videoFrameRate - 30) < 0.5)
            #expect(abs((info.audioDuration ?? 0) - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)

            let firstFrame = try await sampleFrame(url: result.outputURL, at: 0.4)
            #expect(isBlue(firstFrame.center))
            #expect(isBlue(firstFrame.left))
            let secondFrame = try await sampleFrame(url: result.outputURL, at: 1.2)
            #expect(isRed(secondFrame.center))
            #expect(isRed(secondFrame.right))

            let samples = try await outputAudioSamples(url: result.outputURL)
            #expect(samples.count / 2 >= 46_000)
            // First clip has no audio: silence.
            #expect(peak(in: samples, fromFrame: 9_600, toFrame: 28_800, channel: 0) < 300)
            #expect(peak(in: samples, fromFrame: 9_600, toFrame: 28_800, channel: 1) < 300)
            // Second clip is a mono tone, upmixed to both stereo channels.
            #expect(peak(in: samples, fromFrame: 48_000, toFrame: 67_200, channel: 0) > 2_000)
            #expect(peak(in: samples, fromFrame: 48_000, toFrame: 67_200, channel: 1) > 2_000)
        }
    }

    @Test func exportsAllResolutionSettingsAtExactCanvas() async throws {
        try await withTemporaryDirectory { directory in
            var lowOptions = SyntheticClipOptions()
            lowOptions.width = 1280
            lowOptions.height = 720
            lowOptions.duration = 0.4
            lowOptions.frameRate = 30
            lowOptions.includeAudio = false
            lowOptions.color = (30, 70, 220)
            lowOptions.creationDate = "2025-02-01T12:00:00Z"
            let lowClip = try await writeAndInspect(
                url: directory.appendingPathComponent("low.mov"),
                options: lowOptions
            )

            var highOptions = SyntheticClipOptions()
            highOptions.width = 1920
            highOptions.height = 1080
            highOptions.duration = 0.4
            highOptions.frameRate = 30
            highOptions.includeAudio = false
            highOptions.color = (220, 40, 30)
            highOptions.creationDate = "2025-02-02T12:00:00Z"
            let highClip = try await writeAndInspect(
                url: directory.appendingPathComponent("high.mov"),
                options: highOptions
            )

            let cases: [(ResolutionSetting, PixelSize)] = [
                (.max, PixelSize(width: 1920, height: 1080)),
                (.p1080, PixelSize(width: 1920, height: 1080)),
                (.p720, PixelSize(width: 1280, height: 720)),
                (.p480, PixelSize(width: 854, height: 480)),
            ]

            var outputs: [URL] = []
            for (setting, expectedSize) in cases {
                let plan = try CompositionBuilder.makePlan(for: [lowClip, highClip], setting: setting)
                #expect(plan.outputCanvas == expectedSize)
                let result = try await ExportService.export(plan: plan)
                outputs.append(result.outputURL)

                let info = try await mediaInfo(for: result.outputURL)
                expectHEVCAndAAC(info)
                #expect(info.videoSize == CGSize(width: expectedSize.width, height: expectedSize.height))
                #expect(info.videoTransform.isIdentity)
                #expect(abs(info.videoFrameRate - 30) < 0.5)
                #expect(abs(info.duration - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)
            }

            #expect(Set(outputs.map(\.path)).count == cases.count)
            #expect(try partialFiles(in: directory).isEmpty)
            for output in outputs {
                #expect(FileManager.default.fileExists(atPath: output.path))
                #expect(output.deletingLastPathComponent().path == directory.path)
            }
        }
    }

    @Test func rotationAndLetterboxingAreAppliedInOutput() async throws {
        try await withTemporaryDirectory { directory in
            var rotatedOptions = SyntheticClipOptions()
            rotatedOptions.width = 640
            rotatedOptions.height = 360
            rotatedOptions.duration = 0.5
            rotatedOptions.frameRate = 30
            rotatedOptions.includeAudio = false
            rotatedOptions.rotationQuarterTurns = 1
            rotatedOptions.color = (30, 200, 60)
            rotatedOptions.creationDate = "2025-03-01T12:00:00Z"
            let rotatedClip = try await writeAndInspect(
                url: directory.appendingPathComponent("rotated.mov"),
                options: rotatedOptions
            )
            #expect(rotatedClip.displaySize == PixelSize(width: 360, height: 640))

            var landscapeOptions = SyntheticClipOptions()
            landscapeOptions.width = 640
            landscapeOptions.height = 360
            landscapeOptions.duration = 0.5
            landscapeOptions.frameRate = 30
            landscapeOptions.includeAudio = false
            landscapeOptions.color = (220, 40, 30)
            landscapeOptions.creationDate = "2025-03-02T12:00:00Z"
            let landscapeClip = try await writeAndInspect(
                url: directory.appendingPathComponent("landscape.mov"),
                options: landscapeOptions
            )

            let plan = try CompositionBuilder.makePlan(for: [rotatedClip, landscapeClip], setting: .max)
            // Area ties (360x640 vs 640x360); larger width chooses landscape.
            #expect(plan.outputCanvas == PixelSize(width: 640, height: 360))

            let result = try await ExportService.export(plan: plan)
            let info = try await mediaInfo(for: result.outputURL)
            expectHEVCAndAAC(info)
            #expect(info.videoSize == CGSize(width: 640, height: 360))
            #expect(info.videoTransform.isIdentity)
            #expect(abs(info.duration - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)

            let rotatedFrame = try await sampleFrame(url: result.outputURL, at: 0.2)
            #expect(isGreen(rotatedFrame.center))
            #expect(isBlack(rotatedFrame.left))
            #expect(isBlack(rotatedFrame.right))

            let landscapeFrame = try await sampleFrame(url: result.outputURL, at: 0.75)
            #expect(isRed(landscapeFrame.center))
            #expect(isRed(landscapeFrame.left))
            #expect(isRed(landscapeFrame.right))
            #expect(try partialFiles(in: directory).isEmpty)
        }
    }

    @Test func cancellationDeletesPartialAndLeavesNoOutput() async throws {
        try await withTemporaryDirectory { directory in
            var options = SyntheticClipOptions()
            options.width = 640
            options.height = 360
            options.duration = 1.0
            options.frameRate = 30
            options.includeAudio = false
            let first = try await writeAndInspect(
                url: directory.appendingPathComponent("a.mov"),
                options: options
            )
            let second = try await writeAndInspect(
                url: directory.appendingPathComponent("b.mov"),
                options: options
            )
            let plan = try CompositionBuilder.makePlan(for: [first, second], setting: .max)

            let recorder = ProgressRecorder()
            do {
                _ = try await ExportService.export(plan: plan) { value in
                    recorder.append(value)
                    withUnsafeCurrentTask { task in
                        task?.cancel()
                    }
                }
                Issue.record("Expected export to be cancelled")
            } catch is CancellationError {
                // Expected.
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            #expect(!recorder.values.isEmpty)
            #expect(try partialFiles(in: directory).isEmpty)
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(!names.contains { $0.hasSuffix(".mp4") })
        }
    }

    @Test func missingSourceFailsWithoutLeavingPartialOutput() async throws {
        try await withTemporaryDirectory { directory in
            var options = SyntheticClipOptions()
            options.width = 640
            options.height = 360
            options.duration = 0.4
            options.frameRate = 30
            options.includeAudio = false
            options.creationDate = "2025-04-01T12:00:00Z"
            let first = try await writeAndInspect(
                url: directory.appendingPathComponent("first.mov"),
                options: options
            )
            options.creationDate = "2025-04-02T12:00:00Z"
            let second = try await writeAndInspect(
                url: directory.appendingPathComponent("second.mov"),
                options: options
            )
            let plan = try CompositionBuilder.makePlan(for: [first, second], setting: .max)
            try FileManager.default.removeItem(at: first.url)

            do {
                _ = try await ExportService.export(plan: plan)
                Issue.record("Expected missing-source failure")
            } catch let error as StitchError {
                #expect(error == .sourceUnavailable("first.mov"))
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            #expect(try partialFiles(in: directory).isEmpty)
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(!names.contains { $0.hasSuffix(".mp4") })
        }
    }

    @Test func singleClipCanBeReencodedAtLowerResolution() async throws {
        try await withTemporaryDirectory { directory in
            var options = SyntheticClipOptions()
            options.width = 1280
            options.height = 720
            options.duration = 0.4
            options.frameRate = 30
            options.includeAudio = true
            options.audioChannels = 1
            options.audioToneFrequency = 440
            options.color = (220, 40, 30)
            options.creationDate = "2025-07-01T12:00:00Z"
            let clip = try await writeAndInspect(
                url: directory.appendingPathComponent("single.mov"),
                options: options
            )

            let plan = try CompositionBuilder.makePlan(for: [clip], setting: .p480)
            #expect(plan.clips.count == 1)
            #expect(plan.outputCanvas == PixelSize(width: 854, height: 480))

            let recorder = ProgressRecorder()
            let result = try await ExportService.export(plan: plan) { value in
                recorder.append(value)
            }

            let info = try await mediaInfo(for: result.outputURL)
            expectHEVCAndAAC(info)
            #expect(info.videoSize == CGSize(width: 854, height: 480))
            #expect(info.videoTransform.isIdentity)
            #expect(abs(info.videoFrameRate - 30) < 0.5)
            #expect(abs(info.videoDuration - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)
            #expect(abs((info.audioDuration ?? 0) - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)
            #expect(recorder.values.last == 1.0)
            #expect(result.outputURL.deletingLastPathComponent().path == directory.path)

            let frame = try await sampleFrame(url: result.outputURL, at: 0.2)
            #expect(isRed(frame.center))
            #expect(try partialFiles(in: directory).isEmpty)
        }
    }

    @Test func mixedSourceFrameRatesKeepRealTimeDuration() async throws {
        try await withTemporaryDirectory { directory in
            var fastOptions = SyntheticClipOptions()
            fastOptions.width = 640
            fastOptions.height = 360
            fastOptions.duration = 0.5
            fastOptions.frameRate = 30
            fastOptions.includeAudio = false
            fastOptions.color = (220, 40, 30)
            fastOptions.creationDate = "2025-06-01T12:00:00Z"
            let fastClip = try await writeAndInspect(
                url: directory.appendingPathComponent("fast.mov"),
                options: fastOptions
            )

            var slowOptions = fastOptions
            slowOptions.frameRate = 24
            slowOptions.color = (30, 70, 220)
            slowOptions.creationDate = "2025-06-02T12:00:00Z"
            let slowClip = try await writeAndInspect(
                url: directory.appendingPathComponent("slow.mov"),
                options: slowOptions
            )

            let plan = try CompositionBuilder.makePlan(for: [fastClip, slowClip], setting: .max)
            #expect(plan.frameRate == 30)
            let result = try await ExportService.export(plan: plan)

            let info = try await mediaInfo(for: result.outputURL)
            #expect(info.videoCodec == UInt32(kCMVideoCodecType_HEVC))
            #expect(info.videoSize == CGSize(width: 640, height: 360))
            #expect(abs(info.videoFrameRate - 30) < 0.5)
            #expect(abs(info.videoDuration - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)
            #expect(abs(info.duration - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)

            let firstFrame = try await sampleFrame(url: result.outputURL, at: 0.25)
            #expect(isRed(firstFrame.center))
            let secondFrame = try await sampleFrame(url: result.outputURL, at: 0.75)
            #expect(isBlue(secondFrame.center))
        }
    }

    @Test func rotatedClipOrientationMatchesSystemDisplayTransform() async throws {
        try await withTemporaryDirectory { directory in
            var rotatedOptions = SyntheticClipOptions()
            rotatedOptions.width = 640
            rotatedOptions.height = 360
            rotatedOptions.duration = 0.5
            rotatedOptions.frameRate = 30
            rotatedOptions.includeAudio = false
            rotatedOptions.rotationQuarterTurns = 1
            rotatedOptions.creationDate = "2025-06-01T12:00:00Z"
            rotatedOptions.quadrants = SyntheticQuadrants(
                topLeft: SyntheticColor(r: 220, g: 40, b: 40),
                topRight: SyntheticColor(r: 40, g: 200, b: 60),
                bottomLeft: SyntheticColor(r: 40, g: 70, b: 220),
                bottomRight: SyntheticColor(r: 220, g: 200, b: 40)
            )
            let rotatedURL = directory.appendingPathComponent("rotated.mov")
            let rotatedClip = try await writeAndInspect(url: rotatedURL, options: rotatedOptions)
            #expect(rotatedClip.displaySize == PixelSize(width: 360, height: 640))

            var secondOptions = SyntheticClipOptions()
            secondOptions.width = 360
            secondOptions.height = 640
            secondOptions.duration = 0.5
            secondOptions.frameRate = 30
            secondOptions.includeAudio = false
            secondOptions.color = (20, 20, 20)
            secondOptions.creationDate = "2025-06-02T12:00:00Z"
            let secondClip = try await writeAndInspect(
                url: directory.appendingPathComponent("second.mov"),
                options: secondOptions
            )

            let plan = try CompositionBuilder.makePlan(for: [rotatedClip, secondClip], setting: .max)
            #expect(plan.outputCanvas == PixelSize(width: 360, height: 640))
            let result = try await ExportService.export(plan: plan)

            let expected = try await sampleFrame(url: rotatedURL, at: 0.1)
            let actual = try await sampleFrame(url: result.outputURL, at: 0.1)
            #expect(expected.width == 360 && expected.height == 640)
            #expect(actual.width == 360 && actual.height == 640)

            let points: [(Int, Int)] = [
                (90, 160),
                (270, 160),
                (90, 480),
                (270, 480),
            ]
            for (x, y) in points {
                let expectedColor = nearestPaletteColor(expected.color(x: x, y: y))
                let actualColor = nearestPaletteColor(actual.color(x: x, y: y))
                #expect(actualColor == expectedColor, "mismatch at \(x),\(y)")
            }
        }
    }

    @Test func longAudioAndVideoExportCompletesWithoutWriterStall() async throws {
        try await withTemporaryDirectory { directory in
            var options = SyntheticClipOptions()
            options.width = 320
            options.height = 240
            options.duration = 7.0
            options.frameRate = 30
            options.includeAudio = false
            options.color = (30, 70, 220)
            options.creationDate = "2025-06-01T12:00:00Z"
            let first = try await writeAndInspect(
                url: directory.appendingPathComponent("first.mov"),
                options: options
            )
            options.creationDate = "2025-06-02T12:00:00Z"
            let second = try await writeAndInspect(
                url: directory.appendingPathComponent("second.mov"),
                options: options
            )

            let plan = try CompositionBuilder.makePlan(for: [first, second], setting: .max)
            #expect(plan.totalDuration > 13.5)
            let recorder = ProgressRecorder()
            let result = try await ExportService.export(plan: plan) { value in
                recorder.append(value)
            }

            let info = try await mediaInfo(for: result.outputURL)
            expectHEVCAndAAC(info)
            #expect(abs(info.videoDuration - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)
            #expect(abs((info.audioDuration ?? 0) - plan.totalDuration) <= 1.0 / plan.frameRate + 0.001)
            #expect(recorder.values.last == 1.0)
            #expect(try partialFiles(in: directory).isEmpty)
        }
    }

    @Test func unwritableDestinationFailsBeforeEncoding() async throws {
        try await withTemporaryDirectory { directory in
            var options = SyntheticClipOptions()
            options.width = 320
            options.height = 240
            options.duration = 0.3
            options.frameRate = 30
            options.includeAudio = false
            options.creationDate = "2025-05-01T12:00:00Z"
            let first = try await writeAndInspect(
                url: directory.appendingPathComponent("first.mov"),
                options: options
            )
            options.creationDate = "2025-05-02T12:00:00Z"
            let second = try await writeAndInspect(
                url: directory.appendingPathComponent("second.mov"),
                options: options
            )
            let plan = try CompositionBuilder.makePlan(for: [first, second], setting: .max)

            try FileManager.default.setAttributes(
                [.posixPermissions: 0o555],
                ofItemAtPath: directory.path
            )
            defer {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o755],
                    ofItemAtPath: directory.path
                )
            }

            do {
                _ = try await ExportService.export(plan: plan)
                Issue.record("Expected unwritable-destination failure")
            } catch let error as StitchError {
                #expect(error == .destinationNotWritable(directory.path))
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
            #expect(try partialFiles(in: directory).isEmpty)
        }
    }
}
