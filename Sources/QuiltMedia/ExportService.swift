import AVFoundation
import AudioToolbox
import CoreImage
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import QuiltCore
import VideoToolbox

public struct ExportResult: Sendable, Equatable {
    public let outputURL: URL
    public let duration: TimeInterval
    public let resolution: PixelSize
    public let fileSize: Int64

    public init(
        outputURL: URL,
        duration: TimeInterval,
        resolution: PixelSize,
        fileSize: Int64
    ) {
        self.outputURL = outputURL
        self.duration = duration
        self.resolution = resolution
        self.fileSize = fileSize
    }
}

private final class WriterContext: @unchecked Sendable {
    let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let audioInput: AVAssetWriterInput
    let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor

    init(
        writer: AVAssetWriter,
        videoInput: AVAssetWriterInput,
        audioInput: AVAssetWriterInput,
        pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
    ) {
        self.writer = writer
        self.videoInput = videoInput
        self.audioInput = audioInput
        self.pixelBufferAdaptor = pixelBufferAdaptor
    }
}

private final class ProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let progress: (@Sendable (Double) -> Void)?
    private var lastReported = -1.0
    private var finished = false

    init(progress: (@Sendable (Double) -> Void)?) {
        self.progress = progress
    }

    func report(_ value: Double) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        let clamped = min(0.999, max(0, value))
        guard clamped - lastReported >= 0.01 else {
            lock.unlock()
            return
        }
        lastReported = clamped
        let callback = progress
        lock.unlock()
        callback?(clamped)
    }

    func finish() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let callback = progress
        lock.unlock()
        callback?(1.0)
    }
}

/// Encodes a stitch plan to HEVC/AAC MP4, reports progress, supports task
/// cancellation, and finalizes with a temporary file plus an atomic move.
public enum ExportService {
    private static let audioChannels: UInt32 = 2
    private static let audioChunkFrames = 4096
    private static let audioBytesPerFrame = Int(audioChannels) * MemoryLayout<Int16>.size

    public static func export(
        plan: StitchPlan,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ExportResult {
        try Task.checkCancellation()

        let directory = plan.outputDirectory
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              FileManager.default.isWritableFile(atPath: directory.path) else {
            throw StitchError.destinationNotWritable(directory.path)
        }

        let tempURL = directory.appendingPathComponent(
            ".quilt-\(UUID().uuidString).partial.mp4",
            isDirectory: false
        )
        var finalized = false
        defer {
            if !finalized {
                removeTemporaryArtifacts(for: tempURL)
            }
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: tempURL, fileType: .mp4)
        } catch {
            throw StitchError.destinationNotWritable(directory.path)
        }
        writer.shouldOptimizeForNetworkUse = true

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(for: plan))
        videoInput.expectsMediaDataInRealTime = false
        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: plan.outputCanvas.width,
            kCVPixelBufferHeightKey as String: plan.outputCanvas.height,
        ]
        let pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: pixelBufferAttributes
        )
        guard writer.canAdd(videoInput) else {
            throw StitchError.encodingFailed("Video input was not accepted")
        }
        writer.add(videoInput)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: CompositionBuilder.audioSampleRate,
            AVNumberOfChannelsKey: Int(audioChannels),
            AVEncoderBitRateKey: 128_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else {
            throw StitchError.encodingFailed("Audio input was not accepted")
        }
        writer.add(audioInput)

        let reporter = ProgressReporter(progress: progress)
        let context = WriterContext(
            writer: writer,
            videoInput: videoInput,
            audioInput: audioInput,
            pixelBufferAdaptor: pixelBufferAdaptor
        )

        do {
            guard writer.startWriting() else {
                throw StitchError.encodingFailed(
                    writer.error?.localizedDescription ?? "Could not start writing"
                )
            }
            writer.startSession(atSourceTime: .zero)

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await encodeVideo(
                        plan: plan,
                        input: context.videoInput,
                        adaptor: context.pixelBufferAdaptor,
                        writer: context.writer,
                        report: { value in reporter.report(0.9 * value) }
                    )
                    context.videoInput.markAsFinished()
                }
                group.addTask {
                    try await encodeAudio(
                        plan: plan,
                        input: context.audioInput,
                        writer: context.writer
                    )
                    context.audioInput.markAsFinished()
                }
                try await group.waitForAll()
            }

            await writer.finishWriting()

            try Task.checkCancellation()
            guard writer.status == .completed else {
                throw StitchError.encodingFailed(
                    writer.error?.localizedDescription ?? "Writing did not complete"
                )
            }

            let attributes = try? FileManager.default.attributesOfItem(atPath: tempURL.path)
            let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            removeSidecarArtifacts(for: tempURL)
            let outputURL = try finalize(
                tempURL: tempURL,
                directory: directory,
                date: plan.filenameDate
            )
            finalized = true
            removeSidecarArtifacts(for: tempURL)
            reporter.finish()
            return ExportResult(
                outputURL: outputURL,
                duration: plan.totalDuration,
                resolution: plan.outputCanvas,
                fileSize: fileSize
            )
        } catch {
            if writer.status == .writing {
                writer.cancelWriting()
            }
            throw error
        }
    }

    // MARK: - Video

    private static func videoSettings(for plan: StitchPlan) -> [String: Any] {
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.targetVideoBitrate,
            AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String,
            AVVideoExpectedSourceFrameRateKey: plan.frameRate,
        ]
        let colorProperties: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        return [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: plan.outputCanvas.width,
            AVVideoHeightKey: plan.outputCanvas.height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: colorProperties,
        ]
    }

    private static func encodeVideo(
        plan: StitchPlan,
        input: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        writer: AVAssetWriter,
        report: (Double) -> Void
    ) async throws {
        let frameDuration = CMTime(seconds: 1.0 / plan.frameRate, preferredTimescale: 60_000)
        let totalFrames = max(1, Int(ceil(plan.totalDuration * plan.frameRate - 1e-9)))
        let ciContext = CIContext()
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let canvasRect = CGRect(
            x: 0,
            y: 0,
            width: plan.outputCanvas.width,
            height: plan.outputCanvas.height
        )
        let blackImage = CIImage(color: CIColor.black).cropped(to: canvasRect)

        var clipStartTime = 0.0
        var encodedFrames = 0

        for (clipIndex, clip) in plan.clips.enumerated() {
            try Task.checkCancellation()
            let clipEndTime = clipStartTime + clip.duration
            let isLastClip = clipIndex == plan.clips.count - 1
            let startFrame = max(0, Int(ceil(clipStartTime * plan.frameRate - 1e-9)))
            let endFrame = isLastClip
                ? totalFrames
                : min(totalFrames, Int(ceil(clipEndTime * plan.frameRate - 1e-9)))

            if endFrame > startFrame {
                try await encodeClipVideo(
                    clip: clip,
                    clipStartTime: clipStartTime,
                    startFrame: startFrame,
                    endFrame: endFrame,
                    plan: plan,
                    frameDuration: frameDuration,
                    totalFrames: totalFrames,
                    ciContext: ciContext,
                    colorSpace: colorSpace,
                    blackImage: blackImage,
                    canvasRect: canvasRect,
                    input: input,
                    adaptor: adaptor,
                    writer: writer,
                    report: report
                )
                encodedFrames += endFrame - startFrame
            }
            clipStartTime = clipEndTime
        }

        guard encodedFrames > 0 else {
            throw StitchError.encodingFailed("No video frames were produced")
        }
        input.markAsFinished()
    }

    private static func encodeClipVideo(
        clip: Clip,
        clipStartTime: Double,
        startFrame: Int,
        endFrame: Int,
        plan: StitchPlan,
        frameDuration: CMTime,
        totalFrames: Int,
        ciContext: CIContext,
        colorSpace: CGColorSpace,
        blackImage: CIImage,
        canvasRect: CGRect,
        input: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        writer: AVAssetWriter,
        report: (Double) -> Void
    ) async throws {
        let filename = clip.url.lastPathComponent
        guard FileManager.default.fileExists(atPath: clip.url.path) else {
            throw StitchError.sourceUnavailable(filename)
        }

        let asset = AVURLAsset(url: clip.url)
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.load(.tracks)
        } catch {
            throw StitchError.sourceUnreadable(filename)
        }
        guard let videoTrack = tracks.first(where: { $0.mediaType == .video }) else {
            throw StitchError.sourceUnreadable(filename)
        }

        let naturalSize: CGSize
        let preferredTransform: CGAffineTransform
        do {
            naturalSize = try await videoTrack.load(.naturalSize)
            preferredTransform = try await videoTrack.load(.preferredTransform)
        } catch {
            throw StitchError.sourceUnreadable(filename)
        }

        let sourceToCanvas: CGAffineTransform
        do {
            let avTransform = try CompositionBuilder.fitTransform(
                naturalSize: naturalSize,
                preferredTransform: preferredTransform,
                canvas: plan.outputCanvas
            )
            // AVFoundation track transforms use top-left (y-down) coordinates;
            // CoreImage uses y-up coordinates. Conjugate by vertical flips so
            // rotation direction and flips match QuickTime/AVPlayer.
            let flipInput = CGAffineTransform(
                a: 1, b: 0, c: 0, d: -1, tx: 0, ty: naturalSize.height
            )
            let flipOutput = CGAffineTransform(
                a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(plan.outputCanvas.height)
            )
            sourceToCanvas = flipInput.concatenating(avTransform).concatenating(flipOutput)
        } catch {
            throw StitchError.sourceUnreadable(filename)
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw StitchError.encodingFailed(
                "Could not create video reader for \(filename): \(error.localizedDescription)"
            )
        }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        let sourceStart = CMTime(seconds: clip.videoStartTime, preferredTimescale: 60_000)
        let sourceDuration = CMTime(seconds: clip.duration, preferredTimescale: 60_000)
        reader.timeRange = CMTimeRange(start: sourceStart, duration: sourceDuration)

        let output = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ]
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw StitchError.encodingFailed("Video reader output was not accepted for \(filename)")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw StitchError.encodingFailed(
                reader.error?.localizedDescription ?? "Could not start video reader for \(filename)"
            )
        }

        var currentSample: (buffer: CMSampleBuffer, time: Double)?
        var nextSample: (buffer: CMSampleBuffer, time: Double)?

        func readNextSample() throws -> (buffer: CMSampleBuffer, time: Double)? {
            while let sampleBuffer = output.copyNextSampleBuffer() {
                if CMSampleBufferGetImageBuffer(sampleBuffer) != nil {
                    let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
                    let relative = presentationTime.isFinite
                        ? presentationTime - sourceStart.seconds
                        : 0
                    return (sampleBuffer, relative)
                }
            }
            if reader.status == .failed {
                throw StitchError.encodingFailed(
                    reader.error?.localizedDescription ?? "Video reading failed for \(filename)"
                )
            }
            return nil
        }

        currentSample = try readNextSample()
        guard currentSample != nil else {
            throw StitchError.sourceUnreadable(filename)
        }
        nextSample = try readNextSample()

        let tolerance = 0.0005

        for frameIndex in startFrame..<endFrame {
            try Task.checkCancellation()
            let localTime = Double(frameIndex) / plan.frameRate - clipStartTime

            while let candidate = nextSample, candidate.time <= localTime + tolerance {
                currentSample = candidate
                nextSample = try readNextSample()
            }

            guard let current = currentSample,
                  let sourceBuffer = CMSampleBufferGetImageBuffer(current.buffer) else {
                throw StitchError.sourceUnreadable(filename)
            }

            try await waitUntilReady(input, writer: writer)
            try Task.checkCancellation()

            guard let pool = adaptor.pixelBufferPool else {
                throw StitchError.encodingFailed("Pixel buffer pool was unavailable")
            }
            var outputBuffer: CVPixelBuffer?
            let poolStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outputBuffer)
            guard poolStatus == kCVReturnSuccess, let outputBuffer else {
                throw StitchError.encodingFailed("Could not create an output pixel buffer")
            }

            let sourceImage = CIImage(cvPixelBuffer: sourceBuffer)
            let fitted = sourceImage.transformed(by: sourceToCanvas)
            let composed = fitted.composited(over: blackImage)
            ciContext.render(composed, to: outputBuffer, bounds: canvasRect, colorSpace: colorSpace)

            let presentationTime = CMTime(
                value: CMTimeValue(frameIndex) * frameDuration.value,
                timescale: frameDuration.timescale
            )
            guard adaptor.append(outputBuffer, withPresentationTime: presentationTime) else {
                throw StitchError.encodingFailed(
                    writer.error?.localizedDescription ?? "Could not append video frame"
                )
            }

            report(Double(frameIndex + 1) / Double(totalFrames))
        }

        if reader.status == .failed {
            throw StitchError.encodingFailed(
                reader.error?.localizedDescription ?? "Video reading failed for \(filename)"
            )
        }
    }

    // MARK: - Audio

    private static func encodeAudio(
        plan: StitchPlan,
        input: AVAssetWriterInput,
        writer: AVAssetWriter
    ) async throws {
        guard let formatDescription = makePCMFormatDescription() else {
            throw StitchError.encodingFailed("Could not create PCM format description")
        }

        let sampleRate = CompositionBuilder.audioSampleRate
        var framesWritten = 0
        var cumulativeDuration = 0.0

        for clip in plan.clips {
            try Task.checkCancellation()
            cumulativeDuration += clip.duration
            let targetEndFrame = Int((cumulativeDuration * sampleRate).rounded())
            let clipTargetFrames = max(0, targetEndFrame - framesWritten)
            guard clipTargetFrames > 0 else { continue }

            var clipFramesWritten = 0
            if clip.hasAudio {
                clipFramesWritten = try await appendRealAudio(
                    for: clip,
                    targetFrames: clipTargetFrames,
                    outputStartFrame: framesWritten,
                    formatDescription: formatDescription,
                    input: input,
                    writer: writer
                )
            }

            if clipFramesWritten < clipTargetFrames {
                try await appendSilence(
                    frameCount: clipTargetFrames - clipFramesWritten,
                    outputStartFrame: framesWritten + clipFramesWritten,
                    formatDescription: formatDescription,
                    input: input,
                    writer: writer
                )
            }
            framesWritten = targetEndFrame
        }

        let totalFrames = Int((plan.totalDuration * sampleRate).rounded())
        if framesWritten < totalFrames {
            try await appendSilence(
                frameCount: totalFrames - framesWritten,
                outputStartFrame: framesWritten,
                formatDescription: formatDescription,
                input: input,
                writer: writer
            )
        }
    }

    private static func appendRealAudio(
        for clip: Clip,
        targetFrames: Int,
        outputStartFrame: Int,
        formatDescription: CMAudioFormatDescription,
        input: AVAssetWriterInput,
        writer: AVAssetWriter
    ) async throws -> Int {
        let filename = clip.url.lastPathComponent
        guard FileManager.default.fileExists(atPath: clip.url.path) else {
            throw StitchError.sourceUnavailable(filename)
        }

        let asset = AVURLAsset(url: clip.url)
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.load(.tracks)
        } catch {
            throw StitchError.sourceUnreadable(filename)
        }
        guard let audioTrack = tracks.first(where: { $0.mediaType == .audio }) else {
            return 0
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw StitchError.encodingFailed(
                "Could not create audio reader for \(filename): \(error.localizedDescription)"
            )
        }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        let start = CMTime(seconds: clip.videoStartTime, preferredTimescale: 60_000)
        let duration = CMTime(seconds: clip.duration, preferredTimescale: 60_000)
        reader.timeRange = CMTimeRange(start: start, duration: duration)

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: CompositionBuilder.audioSampleRate,
            AVNumberOfChannelsKey: Int(audioChannels),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw StitchError.encodingFailed("Audio reader output was not accepted for \(filename)")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw StitchError.encodingFailed(
                reader.error?.localizedDescription ?? "Could not start audio reader for \(filename)"
            )
        }

        let sampleRate = CompositionBuilder.audioSampleRate
        let bytesPerFrame = audioBytesPerFrame
        let expectedStart = clip.videoStartTime
        var framesAppended = 0
        var firstSampleHandled = false
        var framesToSkip = 0

        while framesAppended < targetFrames, let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
            guard frameCount > 0 else { continue }

            if !firstSampleHandled {
                firstSampleHandled = true
                let firstTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
                let delta = firstTime - expectedStart
                if delta > 0.001 {
                    let leading = min(
                        targetFrames - framesAppended,
                        Int((delta * sampleRate).rounded())
                    )
                    if leading > 0 {
                        try await appendSilence(
                            frameCount: leading,
                            outputStartFrame: outputStartFrame + framesAppended,
                            formatDescription: formatDescription,
                            input: input,
                            writer: writer
                        )
                        framesAppended += leading
                        if framesAppended >= targetFrames { break }
                    }
                } else if delta < -0.001 {
                    framesToSkip = Int((-delta * sampleRate).rounded())
                }
            }

            let data = try pcmData(
                from: sampleBuffer,
                frameCount: frameCount,
                bytesPerFrame: bytesPerFrame
            )

            let skip = min(framesToSkip, frameCount)
            framesToSkip -= skip
            let available = frameCount - skip
            let framesToAppend = min(available, targetFrames - framesAppended)
            guard framesToAppend > 0 else { continue }

            let startByte = skip * bytesPerFrame
            let endByte = startByte + framesToAppend * bytesPerFrame
            let slice = data.subdata(in: startByte..<endByte)
            try await appendPCM(
                bytes: slice,
                frameCount: framesToAppend,
                outputStartFrame: outputStartFrame + framesAppended,
                formatDescription: formatDescription,
                input: input,
                writer: writer
            )
            framesAppended += framesToAppend
        }

        if framesAppended >= targetFrames {
            // The clip's audio can extend past the video duration; stop once
            // the target frame count is filled instead of waiting for EOF.
            if reader.status == .reading {
                reader.cancelReading()
            }
            return framesAppended
        }
        guard reader.status == .completed else {
            throw StitchError.encodingFailed(
                reader.error?.localizedDescription ?? "Audio reading did not complete for \(filename)"
            )
        }
        return framesAppended
    }

    private static func appendSilence(
        frameCount: Int,
        outputStartFrame: Int,
        formatDescription: CMAudioFormatDescription,
        input: AVAssetWriterInput,
        writer: AVAssetWriter
    ) async throws {
        let bytesPerFrame = audioBytesPerFrame
        var remaining = frameCount
        var startFrame = outputStartFrame

        while remaining > 0 {
            try Task.checkCancellation()
            let chunk = min(audioChunkFrames, remaining)
            let data = Data(count: chunk * bytesPerFrame)
            try await appendPCM(
                bytes: data,
                frameCount: chunk,
                outputStartFrame: startFrame,
                formatDescription: formatDescription,
                input: input,
                writer: writer
            )
            startFrame += chunk
            remaining -= chunk
        }
    }

    private static func appendPCM(
        bytes: Data,
        frameCount: Int,
        outputStartFrame: Int,
        formatDescription: CMAudioFormatDescription,
        input: AVAssetWriterInput,
        writer: AVAssetWriter
    ) async throws {
        let sampleBuffer = try makePCMSampleBuffer(
            bytes: bytes,
            frameCount: frameCount,
            startFrame: outputStartFrame,
            formatDescription: formatDescription
        )
        try await waitUntilReady(input, writer: writer)
        try Task.checkCancellation()
        guard input.append(sampleBuffer) else {
            throw StitchError.encodingFailed(
                writer.error?.localizedDescription ?? "Could not append audio"
            )
        }
    }

    private static func pcmData(
        from sampleBuffer: CMSampleBuffer,
        frameCount: Int,
        bytesPerFrame: Int
    ) throws -> Data {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            throw StitchError.encodingFailed("Audio sample did not contain a data buffer")
        }
        let expectedLength = frameCount * bytesPerFrame
        let availableLength = CMBlockBufferGetDataLength(blockBuffer)
        guard availableLength >= expectedLength else {
            throw StitchError.encodingFailed("Audio sample data was shorter than expected")
        }
        var data = Data(count: expectedLength)
        let status = data.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else {
                return OSStatus(kCMBlockBufferBadCustomBlockSourceErr)
            }
            return CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: 0,
                dataLength: expectedLength,
                destination: baseAddress
            )
        }
        guard status == kCMBlockBufferNoErr else {
            throw StitchError.encodingFailed("Could not read audio sample data")
        }
        return data
    }

    private static func makePCMFormatDescription() -> CMAudioFormatDescription? {
        var description = AudioStreamBasicDescription(
            mSampleRate: CompositionBuilder.audioSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(audioBytesPerFrame),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(audioBytesPerFrame),
            mChannelsPerFrame: audioChannels,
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

    private static func makePCMSampleBuffer(
        bytes: Data,
        frameCount: Int,
        startFrame: Int,
        formatDescription: CMAudioFormatDescription
    ) throws -> CMSampleBuffer {
        let dataLength = bytes.count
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
            throw StitchError.encodingFailed("Could not create an audio block buffer")
        }

        let copyStatus = bytes.withUnsafeBytes { rawBuffer -> OSStatus in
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
        guard copyStatus == kCMBlockBufferNoErr else {
            throw StitchError.encodingFailed("Could not copy audio data into a block buffer")
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: CMTime(
                value: Int64(startFrame),
                timescale: 48_000
            ),
            decodeTimeStamp: .invalid
        )
        var sampleSize = audioBytesPerFrame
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
            throw StitchError.encodingFailed("Could not create an audio sample buffer")
        }
        return sampleBuffer
    }

    // MARK: - Writer helpers

    private static func waitUntilReady(
        _ input: AVAssetWriterInput,
        writer: AVAssetWriter
    ) async throws {
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            if writer.status == .failed {
                throw StitchError.encodingFailed(
                    writer.error?.localizedDescription ?? "Writer failed"
                )
            }
            if writer.status == .cancelled {
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    // MARK: - Finalization

    /// AVAssetWriter's network optimization leaves `.sb-...` sidecar files
    /// beside the temporary output; remove them along with the temp file.
    private static func removeSidecarArtifacts(for tempURL: URL) {
        let directory = tempURL.deletingLastPathComponent()
        let prefix = tempURL.lastPathComponent + "."
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static func removeTemporaryArtifacts(for tempURL: URL) {
        removeSidecarArtifacts(for: tempURL)
        try? FileManager.default.removeItem(at: tempURL)
    }

    private static func finalize(
        tempURL: URL,
        directory: URL,
        date: Date
    ) throws -> URL {
        for _ in 0..<16 {
            let outputURL: URL
            do {
                outputURL = try OutputNamer.uniqueOutputURL(in: directory, date: date)
            } catch {
                throw StitchError.namingFailed
            }

            let result = tempURL.withUnsafeFileSystemRepresentation { source -> Int32 in
                guard let source else { return -1 }
                return outputURL.withUnsafeFileSystemRepresentation { destination -> Int32 in
                    guard let destination else { return -1 }
                    return renamex_np(source, destination, UInt32(RENAME_EXCL))
                }
            }
            if result == 0 {
                return outputURL
            }
            if errno == EEXIST {
                continue
            }
            let message = String(cString: strerror(errno))
            throw StitchError.encodingFailed("Could not move output into place: \(message)")
        }
        throw StitchError.namingFailed
    }
}
