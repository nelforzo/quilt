import AVFoundation
import CoreMedia
import Foundation
import QuiltCore
import Testing
@testable import QuiltMedia

@Suite struct MediaInspectorTests {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func withTemporaryDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quilt-media-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    private func utcDate(
        year: Int = 2020,
        month: Int = 1,
        day: Int = 2,
        hour: Int = 3,
        minute: Int = 4,
        second: Int = 5,
        nanosecond: Int = 0
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let components = DateComponents(
            calendar: calendar,
            timeZone: utc,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second,
            nanosecond: nanosecond
        )
        return components.date!
    }

    private func formatDescription(extensions: [CFString: Any]?) -> CMFormatDescription? {
        var description: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_HEVC,
            width: 1920,
            height: 1080,
            extensions: extensions.map { $0 as CFDictionary },
            formatDescriptionOut: &description
        )
        return status == noErr ? description : nil
    }

    // MARK: - Valid clips

    @Test func inspectsValidClipWithAudioAndEmbeddedDate() async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("clip.mov")
            var options = SyntheticClipOptions()
            options.width = 640
            options.height = 360
            options.duration = 1.0
            options.frameRate = 30
            options.includeAudio = true
            options.creationDate = "2020-01-02T03:04:05Z"
            try await SyntheticClipFactory.write(to: url, options: options)

            let inspection = await MediaInspector.inspect(url: url)
            let clip = try #require(inspection.clip)
            #expect(inspection.url == url)
            #expect(inspection.skipReason == nil)
            #expect(abs(clip.duration - 1.0) < 0.05)
            #expect(clip.displaySize == PixelSize(width: 640, height: 360))
            #expect(abs(clip.frameRate - 30) < 0.5)
            #expect(clip.hasAudio)
            #expect(abs(clip.videoStartTime) < 0.001)
            #expect(clip.dates.embeddedCreationDate == utcDate())
            #expect(clip.timestamp == utcDate())
            #expect(clip.dates.fileCreationDate != nil)
            #expect(clip.dates.contentModificationDate != nil)
        }
    }

    @Test func clipWithoutAudioReportsNoAudio() async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("silent.mov")
            var options = SyntheticClipOptions()
            options.width = 320
            options.height = 240
            options.duration = 0.5
            options.includeAudio = false
            try await SyntheticClipFactory.write(to: url, options: options)

            let inspection = await MediaInspector.inspect(url: url)
            let clip = try #require(inspection.clip)
            #expect(!clip.hasAudio)
            #expect(abs(clip.duration - 0.5) < 0.05)
            #expect(clip.displaySize == PixelSize(width: 320, height: 240))
        }
    }

    @Test func clipWithoutEmbeddedDateFallsBackToFileDates() async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("no-date.mov")
            var options = SyntheticClipOptions()
            options.width = 320
            options.height = 240
            options.duration = 0.4
            options.includeAudio = false
            try await SyntheticClipFactory.write(to: url, options: options)

            let inspection = await MediaInspector.inspect(url: url)
            let clip = try #require(inspection.clip)
            #expect(clip.dates.embeddedCreationDate == nil)
            #expect(clip.dates.fileCreationDate != nil || clip.dates.contentModificationDate != nil)
            #expect(clip.timestamp == Chronology.effectiveTimestamp(for: clip.dates))
            #expect(clip.timestamp > Chronology.unavailableTimestamp)
        }
    }

    @Test func rotationIsAppliedToDisplaySize() async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("rotated.mov")
            var options = SyntheticClipOptions()
            options.width = 640
            options.height = 360
            options.duration = 0.5
            options.includeAudio = false
            options.rotationQuarterTurns = 1
            try await SyntheticClipFactory.write(to: url, options: options)

            let inspection = await MediaInspector.inspect(url: url)
            let clip = try #require(inspection.clip)
            #expect(clip.displaySize == PixelSize(width: 360, height: 640))
        }
    }

    // MARK: - Skipped files

    @Test func skipsMissingFilesAndDirectories() async throws {
        try await withTemporaryDirectory { directory in
            let missing = directory.appendingPathComponent("missing.mov")
            let missingInspection = await MediaInspector.inspect(url: missing)
            #expect(missingInspection.skipReason == .fileNotFound)
            #expect(missingInspection.clip == nil)

            let directoryInspection = await MediaInspector.inspect(url: directory)
            #expect(directoryInspection.skipReason == .notAFile)
            #expect(directoryInspection.clip == nil)
        }
    }

    @Test func skipsUnreadableTextFile() async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("not-a-video.mp4")
            try Data("this is not a video".utf8).write(to: url)

            let inspection = await MediaInspector.inspect(url: url)
            #expect(inspection.skipReason == .unreadable)
            #expect(inspection.clip == nil)
        }
    }

    @Test func skipsAudioOnlyFileAsNoVideoTrack() async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("audio.m4a")
            var options = SyntheticClipOptions()
            options.duration = 0.5
            options.includeVideo = false
            options.includeAudio = true
            try await SyntheticClipFactory.write(to: url, options: options)

            let inspection = await MediaInspector.inspect(url: url)
            #expect(inspection.skipReason == .noVideoTrack)
            #expect(inspection.clip == nil)
        }
    }

    @Test func batchInspectionPreservesOrderAndReasons() async throws {
        try await withTemporaryDirectory { directory in
            let first = directory.appendingPathComponent("first.mov")
            let second = directory.appendingPathComponent("second.mov")
            let missing = directory.appendingPathComponent("missing.mov")
            let audioOnly = directory.appendingPathComponent("audio.m4a")

            var videoOptions = SyntheticClipOptions()
            videoOptions.width = 320
            videoOptions.height = 240
            videoOptions.duration = 0.4
            videoOptions.includeAudio = false
            try await SyntheticClipFactory.write(to: first, options: videoOptions)
            try await SyntheticClipFactory.write(to: second, options: videoOptions)

            var audioOptions = SyntheticClipOptions()
            audioOptions.duration = 0.4
            audioOptions.includeVideo = false
            audioOptions.includeAudio = true
            try await SyntheticClipFactory.write(to: audioOnly, options: audioOptions)

            let urls = [first, missing, audioOnly, second]
            let results = await MediaInspector.inspect(urls: urls)
            #expect(results.map(\.url) == urls)
            #expect(results[0].clip != nil)
            #expect(results[1].skipReason == .fileNotFound)
            #expect(results[2].skipReason == .noVideoTrack)
            #expect(results[3].clip != nil)
        }
    }

    // MARK: - HDR detection

    @Test func detectsHLGAndPQTransferFunctions() throws {
        let hlg = try #require(formatDescription(extensions: [
            kCMFormatDescriptionExtension_TransferFunction:
                kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG,
        ]))
        let pq = try #require(formatDescription(extensions: [
            kCMFormatDescriptionExtension_TransferFunction:
                kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
        ]))
        let sdr = try #require(formatDescription(extensions: [
            kCMFormatDescriptionExtension_TransferFunction:
                kCMFormatDescriptionTransferFunction_ITU_R_709_2,
        ]))
        let altHLG = try #require(formatDescription(extensions: [
            kCMFormatDescriptionExtension_AlternativeTransferCharacteristics:
                kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG,
        ]))
        let noExtensions = try #require(formatDescription(extensions: nil))

        #expect(MediaInspector.isHDR(formatDescription: hlg))
        #expect(MediaInspector.isHDR(formatDescription: pq))
        #expect(MediaInspector.isHDR(formatDescription: altHLG))
        #expect(!MediaInspector.isHDR(formatDescription: sdr))
        #expect(!MediaInspector.isHDR(formatDescription: noExtensions))
    }

    // MARK: - Pure helpers

    @Test func parsesCreationDateStrings() {
        #expect(MediaInspector.parseCreationDate("2020-01-02T03:04:05Z") == utcDate())
        #expect(MediaInspector.parseCreationDate("2020-01-02T03:04:05+0000") == utcDate())
        #expect(MediaInspector.parseCreationDate("2020-01-02 03:04:05 +0000") == utcDate())
        #expect(
            MediaInspector.parseCreationDate("2020-01-02T03:04:05.250Z")
                == utcDate(nanosecond: 250_000_000)
        )
        #expect(MediaInspector.parseCreationDate("not a date") == nil)
        #expect(MediaInspector.parseCreationDate("") == nil)
    }

    @Test func validatesDurations() {
        #expect(MediaInspector.isUsableDuration(CMTime(seconds: 1, preferredTimescale: 600)))
        #expect(!MediaInspector.isUsableDuration(.zero))
        #expect(!MediaInspector.isUsableDuration(CMTime(seconds: -1, preferredTimescale: 600)))
        #expect(!MediaInspector.isUsableDuration(.invalid))
    }

    @Test func normalizesFrameRate() {
        #expect(MediaInspector.normalizedFrameRate(0) == 30)
        #expect(MediaInspector.normalizedFrameRate(-24) == 30)
        #expect(MediaInspector.normalizedFrameRate(Float.nan) == 30)
        #expect(MediaInspector.normalizedFrameRate(Float.infinity) == 30)
        #expect(abs(MediaInspector.normalizedFrameRate(29.97) - 29.97) < 0.001)
        #expect(MediaInspector.normalizedFrameRate(30) == 30)
    }
}
