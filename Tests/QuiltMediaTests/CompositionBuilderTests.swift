import CoreGraphics
import Foundation
import QuiltCore
import Testing
@testable import QuiltMedia

@Suite struct CompositionBuilderTests {
    private func utcDate(day: Int, month: Int = 1, year: Int = 2025) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func clip(
        path: String,
        date: Date?,
        duration: Double,
        size: PixelSize,
        fps: Double,
        hasAudio: Bool = false
    ) -> Clip {
        Clip(
            url: URL(fileURLWithPath: path),
            dates: ClipDates(embeddedCreationDate: date),
            videoStartTime: 0,
            duration: duration,
            displaySize: size,
            frameRate: fps,
            hasAudio: hasAudio
        )
    }

    @Test func planSortsChronologicallyAndResolvesOutput() throws {
        let late = clip(
            path: "/tmp/quilt-tests/late/late.mov",
            date: utcDate(day: 3),
            duration: 2.0,
            size: PixelSize(width: 1920, height: 1080),
            fps: 30
        )
        let early = clip(
            path: "/tmp/quilt-tests/early/early.mov",
            date: utcDate(day: 1),
            duration: 1.5,
            size: PixelSize(width: 1280, height: 720),
            fps: 120,
            hasAudio: true
        )
        let middle = clip(
            path: "/tmp/quilt-tests/middle/middle.mov",
            date: utcDate(day: 2),
            duration: 0.5,
            size: PixelSize(width: 1440, height: 1080),
            fps: 24
        )

        let plan = try CompositionBuilder.makePlan(for: [late, early, middle], setting: .p720)

        #expect(plan.clips.map(\.url) == [early.url, middle.url, late.url])
        #expect(plan.maxCanvas == PixelSize(width: 1920, height: 1080))
        #expect(plan.outputCanvas == PixelSize(width: 1280, height: 720))
        #expect(plan.frameRate == 60)
        #expect(abs(plan.totalDuration - 4.0) < 0.0001)
        #expect(plan.outputDirectory.path == "/tmp/quilt-tests/early")
        #expect(plan.filenameDate == utcDate(day: 1))
        #expect(plan.targetVideoBitrate == 3_870_720)
        #expect(plan.setting == .p720)
    }

    @Test func planAtMaxUsesMaxCanvas() throws {
        let first = clip(
            path: "/tmp/quilt-tests/a/a.mov",
            date: utcDate(day: 1),
            duration: 1,
            size: PixelSize(width: 1080, height: 1920),
            fps: 29.97
        )
        let second = clip(
            path: "/tmp/quilt-tests/a/b.mov",
            date: utcDate(day: 2),
            duration: 1,
            size: PixelSize(width: 1920, height: 1080),
            fps: 30
        )

        let plan = try CompositionBuilder.makePlan(for: [first, second], setting: .max)

        // Area ties between the two; larger width wins.
        #expect(plan.maxCanvas == PixelSize(width: 1920, height: 1080))
        #expect(plan.outputCanvas == PixelSize(width: 1920, height: 1080))
        #expect(plan.frameRate == 30)
    }

    @Test func planSupportsSingleClipReencodeAndRejectsEmptyInput() throws {
        let single = clip(
            path: "/tmp/quilt-tests/a/a.mov",
            date: utcDate(day: 1),
            duration: 1,
            size: PixelSize(width: 1280, height: 720),
            fps: 30
        )

        #expect(throws: StitchError.noValidClips) {
            try CompositionBuilder.makePlan(for: [], setting: .max)
        }

        let maxPlan = try CompositionBuilder.makePlan(for: [single], setting: .max)
        #expect(maxPlan.clips.map(\.url) == [single.url])
        #expect(maxPlan.outputCanvas == PixelSize(width: 1280, height: 720))
        #expect(maxPlan.maxCanvas == PixelSize(width: 1280, height: 720))
        #expect(maxPlan.totalDuration == 1)
        #expect(maxPlan.frameRate == 30)
        #expect(maxPlan.outputDirectory.path == "/tmp/quilt-tests/a")
        #expect(maxPlan.filenameDate == utcDate(day: 1))

        let downscaled = try CompositionBuilder.makePlan(for: [single], setting: .p480)
        #expect(downscaled.outputCanvas == PixelSize(width: 854, height: 480))
    }

    @Test func targetVideoBitrateFollowsFormulaAndClamps() {
        #expect(CompositionBuilder.targetVideoBitrate(width: 640, height: 360, frameRate: 30) == 800_000)
        #expect(CompositionBuilder.targetVideoBitrate(width: 1920, height: 1080, frameRate: 30) == 4_354_560)
        #expect(CompositionBuilder.targetVideoBitrate(width: 3840, height: 2160, frameRate: 30) == 17_418_240)
        #expect(CompositionBuilder.targetVideoBitrate(width: 3840, height: 2160, frameRate: 60) == 25_000_000)
        #expect(CompositionBuilder.targetVideoBitrate(width: 854, height: 480, frameRate: 30) == 860_832)
    }

    @Test func fitTransformLetterboxesAndPillarboxes() throws {
        let canvas = PixelSize(width: 1280, height: 720)

        let fit16by9 = try CompositionBuilder.fitTransform(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity,
            canvas: canvas
        )
        let fullRect = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(fit16by9)
        #expect(abs(fullRect.minX) < 0.001)
        #expect(abs(fullRect.minY) < 0.001)
        #expect(abs(fullRect.width - 1280) < 0.001)
        #expect(abs(fullRect.height - 720) < 0.001)

        let fit4by3 = try CompositionBuilder.fitTransform(
            naturalSize: CGSize(width: 640, height: 480),
            preferredTransform: .identity,
            canvas: canvas
        )
        let pillarboxed = CGRect(x: 0, y: 0, width: 640, height: 480).applying(fit4by3)
        #expect(abs(pillarboxed.minX - 160) < 0.001)
        #expect(abs(pillarboxed.minY) < 0.001)
        #expect(abs(pillarboxed.width - 960) < 0.001)
        #expect(abs(pillarboxed.height - 720) < 0.001)
    }

    @Test func fitTransformUprightsRotatedSource() throws {
        let portraitTransform = CGAffineTransform(
            a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0
        )
        let canvas = PixelSize(width: 1080, height: 1920)
        let transform = try CompositionBuilder.fitTransform(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: portraitTransform,
            canvas: canvas
        )
        let rect = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(transform)
        #expect(abs(rect.minX) < 0.001)
        #expect(abs(rect.minY) < 0.001)
        #expect(abs(rect.width - 1080) < 0.001)
        #expect(abs(rect.height - 1920) < 0.001)
    }
}
