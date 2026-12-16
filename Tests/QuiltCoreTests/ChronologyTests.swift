import Foundation
import Testing
@testable import QuiltCore

@Suite struct ChronologyTests {
    private struct Item {
        let url: URL
        let dates: ClipDates
        let tag: String
    }

    private func date(_ iso8601: String) -> Date {
        ISO8601DateFormatter().date(from: iso8601)!
    }

    private func item(_ path: String, dates: ClipDates, tag: String = "") -> Item {
        Item(url: URL(fileURLWithPath: path), dates: dates, tag: tag)
    }

    private func sorted(_ items: [Item]) -> [Item] {
        Chronology.sorted(items, url: \.url, dates: \.dates)
    }

    @Test func effectiveTimestampPriority() {
        let embedded = date("2025-01-01T00:00:00Z")
        let created = date("2025-02-01T00:00:00Z")
        let modified = date("2025-03-01T00:00:00Z")

        #expect(
            Chronology.effectiveTimestamp(for: ClipDates(
                embeddedCreationDate: embedded,
                fileCreationDate: created,
                contentModificationDate: modified
            )) == embedded
        )
        #expect(
            Chronology.effectiveTimestamp(for: ClipDates(
                fileCreationDate: created,
                contentModificationDate: modified
            )) == created
        )
        #expect(
            Chronology.effectiveTimestamp(for: ClipDates(contentModificationDate: modified)) == modified
        )
        #expect(
            Chronology.effectiveTimestamp(for: ClipDates()) == Chronology.unavailableTimestamp
        )
    }

    @Test func undatedClipSortsBeforeDatedClips() {
        let result = sorted([
            item("/tmp/dated.mov", dates: ClipDates(embeddedCreationDate: date("2025-01-01T00:00:00Z"))),
            item("/tmp/undated.mov", dates: ClipDates()),
        ])
        #expect(result.map(\.url.lastPathComponent) == ["undated.mov", "dated.mov"])
    }

    @Test func sortsOldestFirstUsingDateFallbacks() {
        let result = sorted([
            item("/tmp/a.mov", dates: ClipDates(embeddedCreationDate: date("2025-01-03T00:00:00Z"))),
            item("/tmp/b.mov", dates: ClipDates(fileCreationDate: date("2025-01-01T00:00:00Z"))),
            item("/tmp/c.mov", dates: ClipDates()),
            item("/tmp/d.mov", dates: ClipDates(embeddedCreationDate: date("2025-01-02T00:00:00Z"))),
            item("/tmp/e.mov", dates: ClipDates(
                embeddedCreationDate: date("2025-01-05T00:00:00Z"),
                fileCreationDate: date("2025-01-04T00:00:00Z")
            )),
            item("/tmp/f.mov", dates: ClipDates(contentModificationDate: date("2025-01-04T00:00:00Z"))),
        ])
        #expect(result.map(\.url.lastPathComponent) == ["c.mov", "b.mov", "d.mov", "a.mov", "f.mov", "e.mov"])
    }

    @Test func equalTimestampsSortByLocalizedStandardFilename() {
        let timestamp = date("2025-06-01T12:00:00Z")
        let result = sorted([
            item("/tmp/clip10.mov", dates: ClipDates(embeddedCreationDate: timestamp)),
            item("/tmp/clip2.mov", dates: ClipDates(embeddedCreationDate: timestamp)),
            item("/tmp/clip1.mov", dates: ClipDates(embeddedCreationDate: timestamp)),
        ])
        #expect(result.map(\.url.lastPathComponent) == ["clip1.mov", "clip2.mov", "clip10.mov"])
    }

    @Test func equalTimestampsAndFilenamesSortByStandardizedPath() {
        let timestamp = date("2025-06-01T12:00:00Z")
        let dates = ClipDates(embeddedCreationDate: timestamp)
        let result = sorted([
            item("/tmp/quilt-b/clip.mov", dates: dates),
            item("/tmp/quilt-a/clip.mov", dates: dates),
        ])
        #expect(result.map(\.url.path) == ["/tmp/quilt-a/clip.mov", "/tmp/quilt-b/clip.mov"])
    }

    @Test func orderIsStableForCompletelyEqualItems() {
        let timestamp = date("2025-06-01T12:00:00Z")
        let dates = ClipDates(embeddedCreationDate: timestamp)
        let result = sorted([
            item("/tmp/clip.mov", dates: dates, tag: "first"),
            item("/tmp/clip.mov", dates: dates, tag: "second"),
        ])
        #expect(result.map(\.tag) == ["first", "second"])
    }
}
