import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import Foundation

struct SyntheticColor {
    let r: UInt8
    let g: UInt8
    let b: UInt8
}

struct SyntheticQuadrants {
    let topLeft: SyntheticColor
    let topRight: SyntheticColor
    let bottomLeft: SyntheticColor
    let bottomRight: SyntheticColor
}

struct SyntheticClipOptions {
    var width = 640
    var height = 360
    var duration = 1.0
    var frameRate = 30.0
    var rotationQuarterTurns = 0
    var includeVideo = true
    var includeAudio = true
    var audioSampleRate = 44_100.0
    var audioChannels: UInt32 = 1
    var creationDate: String?
    var audioToneFrequency: Double = 0
    var color: (r: UInt8, g: UInt8, b: UInt8) = (64, 128, 200)
    var quadrants: SyntheticQuadrants?
}

enum SyntheticFixtureError: Error, LocalizedError {
    case inputNotAccepted
    case pixelBufferUnavailable
    case audioFormatUnavailable
    case audioBufferCreationFailed(OSStatus)
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .inputNotAccepted: "AVAssetWriter did not accept an input"
        case .pixelBufferUnavailable: "Could not create a pixel buffer"
        case .audioFormatUnavailable: "Could not create an audio format description"
        case .audioBufferCreationFailed(let status): "Audio buffer creation failed (\(status))"
        case .writerFailed(let message): "AVAssetWriter failed: \(message)"
        }
    }
}

/// Writes small deterministic H.264/AAC clips into a temporary directory for tests.
enum SyntheticClipFactory {
    static func write(to url: URL, options: SyntheticClipOptions = SyntheticClipOptions()) async throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let fileType = fileType(for: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)

        if let creationDate = options.creationDate {
            let item = AVMutableMetadataItem()
            item.keySpace = .common
            item.key = AVMetadataKey.commonKeyCreationDate as NSString
            item.value = creationDate as NSString
            writer.metadata = [item]
        }

        var videoInput: AVAssetWriterInput?
        var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
        if options.includeVideo {
            let compression: [String: Any] = [
                AVVideoAverageBitRateKey: max(100_000, options.width * options.height * 2),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ]
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: options.width,
                AVVideoHeightKey: options.height,
                AVVideoCompressionPropertiesKey: compression,
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            if options.rotationQuarterTurns % 4 != 0 {
                input.transform = CGAffineTransform(
                    rotationAngle: CGFloat(options.rotationQuarterTurns) * .pi / 2
                )
            }
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: options.width,
                kCVPixelBufferHeightKey as String: options.height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: attributes
            )
            guard writer.canAdd(input) else { throw SyntheticFixtureError.inputNotAccepted }
            writer.add(input)
            videoInput = input
            pixelBufferAdaptor = adaptor
        }

        var audioInput: AVAssetWriterInput?
        if options.includeAudio {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: options.audioSampleRate,
                AVNumberOfChannelsKey: options.audioChannels,
                AVEncoderBitRateKey: 64_000 * Int(options.audioChannels),
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw SyntheticFixtureError.inputNotAccepted }
            writer.add(input)
            audioInput = input
        }

        guard writer.startWriting() else {
            throw SyntheticFixtureError.writerFailed(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)

        if let videoInput, let pixelBufferAdaptor {
            let frameCount = max(1, Int((options.duration * options.frameRate).rounded()))
            let timescale: CMTimeScale = 600
            for frame in 0..<frameCount {
                try await waitUntilReady(videoInput, writer: writer)
                guard let pool = pixelBufferAdaptor.pixelBufferPool else {
                    throw SyntheticFixtureError.pixelBufferUnavailable
                }
                var pixelBuffer: CVPixelBuffer?
                let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
                guard status == kCVReturnSuccess, let pixelBuffer else {
                    throw SyntheticFixtureError.pixelBufferUnavailable
                }
                fill(pixelBuffer, color: options.color, quadrants: options.quadrants)
                let presentationTime = CMTime(
                    seconds: Double(frame) / options.frameRate,
                    preferredTimescale: timescale
                )
                guard pixelBufferAdaptor.append(pixelBuffer, withPresentationTime: presentationTime) else {
                    throw SyntheticFixtureError.writerFailed(
                        writer.error?.localizedDescription ?? "video append"
                    )
                }
            }
            videoInput.markAsFinished()
        }

        if let audioInput {
            try await appendAudio(to: audioInput, writer: writer, options: options)
            audioInput.markAsFinished()
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw SyntheticFixtureError.writerFailed(
                writer.error?.localizedDescription ?? "finishWriting"
            )
        }
    }

    private static func fileType(for url: URL) -> AVFileType {
        switch url.pathExtension.lowercased() {
        case "mp4": .mp4
        case "m4v": .m4v
        case "m4a": .m4a
        default: .mov
        }
    }

    private static func waitUntilReady(
        _ input: AVAssetWriterInput,
        writer: AVAssetWriter
    ) async throws {
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed {
                throw SyntheticFixtureError.writerFailed(
                    writer.error?.localizedDescription ?? "writer failed"
                )
            }
            if writer.status == .cancelled {
                throw SyntheticFixtureError.writerFailed("writer cancelled")
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    private static func appendAudio(
        to input: AVAssetWriterInput,
        writer: AVAssetWriter,
        options: SyntheticClipOptions
    ) async throws {
        guard let formatDescription = makeAudioFormatDescription(
            sampleRate: options.audioSampleRate,
            channels: options.audioChannels
        ) else {
            throw SyntheticFixtureError.audioFormatUnavailable
        }

        let chunkFrames = 1024
        let totalFrames = max(1, Int((options.duration * options.audioSampleRate).rounded()))
        var framesWritten = 0

        while framesWritten < totalFrames {
            let frameCount = min(chunkFrames, totalFrames - framesWritten)
            try await waitUntilReady(input, writer: writer)

            let presentationTime = CMTime(
                seconds: Double(framesWritten) / options.audioSampleRate,
                preferredTimescale: CMTimeScale(options.audioSampleRate)
            )
            let sampleBuffer = try makeAudioSampleBuffer(
                formatDescription: formatDescription,
                frameCount: frameCount,
                channels: options.audioChannels,
                sampleRate: options.audioSampleRate,
                presentationTime: presentationTime,
                toneFrequency: options.audioToneFrequency,
                toneStartFrame: framesWritten
            )
            guard input.append(sampleBuffer) else {
                throw SyntheticFixtureError.writerFailed(
                    writer.error?.localizedDescription ?? "audio append"
                )
            }
            framesWritten += frameCount
        }
    }

    private static func makeAudioFormatDescription(
        sampleRate: Double,
        channels: UInt32
    ) -> CMAudioFormatDescription? {
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2 * channels,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2 * channels,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &description,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        return status == noErr ? formatDescription : nil
    }

    private static func makeAudioSampleBuffer(
        formatDescription: CMAudioFormatDescription,
        frameCount: Int,
        channels: UInt32,
        sampleRate: Double,
        presentationTime: CMTime,
        toneFrequency: Double,
        toneStartFrame: Int
    ) throws -> CMSampleBuffer {
        let bytesPerFrame = Int(channels) * MemoryLayout<Int16>.size
        var samples = [Int16](repeating: 0, count: frameCount * Int(channels))
        if toneFrequency > 0 {
            let amplitude = Double(Int16.max) * 0.3
            let channelCount = Int(channels)
            for frame in 0..<frameCount {
                let time = Double(toneStartFrame + frame) / sampleRate
                let value = Int16((sin(2.0 * Double.pi * toneFrequency * time) * amplitude).rounded())
                for channel in 0..<channelCount {
                    samples[frame * channelCount + channel] = value
                }
            }
        }
        let dataLength = samples.count * MemoryLayout<Int16>.size

        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: dataLength,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: dataLength,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else {
            throw SyntheticFixtureError.audioBufferCreationFailed(createStatus)
        }

        let replaceStatus = samples.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else {
                return OSStatus(kCMBlockBufferBadCustomBlockSourceErr)
            }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddress,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: dataLength
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else {
            throw SyntheticFixtureError.audioBufferCreationFailed(replaceStatus)
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleSize = bytesPerFrame
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            throw SyntheticFixtureError.audioBufferCreationFailed(sampleStatus)
        }
        return sampleBuffer
    }

    private static func fill(
        _ pixelBuffer: CVPixelBuffer,
        color: (r: UInt8, g: UInt8, b: UInt8),
        quadrants: SyntheticQuadrants?
    ) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = baseAddress.assumingMemoryBound(to: UInt8.self)

        for y in 0..<height {
            let row = bytes + y * bytesPerRow
            for x in 0..<width {
                let pixel = row + x * 4
                let chosen: SyntheticColor
                if let quadrants {
                    let isTop = y < height / 2
                    let isLeft = x < width / 2
                    if isTop {
                        chosen = isLeft ? quadrants.topLeft : quadrants.topRight
                    } else {
                        chosen = isLeft ? quadrants.bottomLeft : quadrants.bottomRight
                    }
                } else {
                    chosen = SyntheticColor(r: color.r, g: color.g, b: color.b)
                }
                pixel[0] = chosen.b
                pixel[1] = chosen.g
                pixel[2] = chosen.r
                pixel[3] = 255
            }
        }
    }
}
