import Foundation
import Testing
@testable import QuiltCore

@Suite struct OutputNamerTests {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func date(_ iso8601: String) -> Date {
        ISO8601DateFormatter().date(from: iso8601)!
    }

    @Test func datePrefixUsesGregorianCalendarAndZeroPads() {
        #expect(OutputNamer.datePrefix(for: date("2026-03-14T12:00:00Z"), timeZone: utc) == "2026-03-14")
        #expect(OutputNamer.datePrefix(for: date("2026-01-05T12:00:00Z"), timeZone: utc) == "2026-01-05")
    }

    @Test func datePrefixUsesGivenTimeZone() {
        let instant = date("2026-03-14T23:30:00Z")
        #expect(OutputNamer.datePrefix(for: instant, timeZone: utc) == "2026-03-14")
        #expect(
            OutputNamer.datePrefix(for: instant, timeZone: TimeZone(secondsFromGMT: 2 * 3600)!)
                == "2026-03-15"
        )
        #expect(
            OutputNamer.datePrefix(for: instant, timeZone: TimeZone(secondsFromGMT: -5 * 3600)!)
                == "2026-03-14"
        )
    }

    @Test func filenameFormat() {
        let name = OutputNamer.filename(
            for: date("2026-03-14T12:00:00Z"),
            identifier: "k7q2",
            timeZone: utc
        )
        #expect(name == "2026-03-14-k7q2.mp4")
        #expect(name.count == 19)
    }

    @Test func randomIdentifierIsFourLowercaseBase36Characters() {
        let allowed = Set("0123456789abcdefghijklmnopqrstuvwxyz")
        for _ in 0..<200 {
            let identifier = OutputNamer.randomIdentifier()
            #expect(identifier.count == OutputNamer.identifierLength)
            #expect(identifier.allSatisfy { allowed.contains($0) }, "\(identifier)")
        }
    }

    @Test func uniqueOutputURLReturnsFreeName() throws {
        var calls = 0
        let url = try OutputNamer.uniqueOutputURL(
            in: URL(fileURLWithPath: "/tmp/quilt-output", isDirectory: true),
            date: date("2026-03-14T12:00:00Z"),
            timeZone: utc,
            identifierProvider: { calls += 1; return "aaaa" },
            fileExists: { _ in false }
        )
        #expect(url.path == "/tmp/quilt-output/2026-03-14-aaaa.mp4")
        #expect(calls == 1)
    }

    @Test func uniqueOutputURLRegeneratesOnCollision() throws {
        let directory = URL(fileURLWithPath: "/tmp/quilt-output", isDirectory: true)
        let taken = "2026-03-14-aaaa.mp4"
        var calls = 0
        let url = try OutputNamer.uniqueOutputURL(
            in: directory,
            date: date("2026-03-14T12:00:00Z"),
            timeZone: utc,
            identifierProvider: {
                calls += 1
                return calls == 1 ? "aaaa" : "bbbb"
            },
            fileExists: { $0.lastPathComponent == taken }
        )
        #expect(url.lastPathComponent == "2026-03-14-bbbb.mp4")
        #expect(calls == 2)
    }

    @Test func uniqueOutputURLThrowsAfterMaxAttempts() {
        var calls = 0
        #expect(throws: OutputNamingError.noUniqueNameAvailable) {
            try OutputNamer.uniqueOutputURL(
                in: URL(fileURLWithPath: "/tmp/quilt-output", isDirectory: true),
                date: date("2026-03-14T12:00:00Z"),
                timeZone: utc,
                identifierProvider: { calls += 1; return "aaaa" },
                fileExists: { _ in true }
            )
        }
        #expect(calls == OutputNamer.maxAttempts)
    }

    @Test func uniqueOutputURLUsesFileManagerByDefault() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quilt-namer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let taken = directory.appendingPathComponent("2026-03-14-aaaa.mp4")
        try Data().write(to: taken)

        var calls = 0
        let url = try OutputNamer.uniqueOutputURL(
            in: directory,
            date: date("2026-03-14T12:00:00Z"),
            timeZone: utc,
            identifierProvider: {
                calls += 1
                return calls == 1 ? "aaaa" : "bbbb"
            }
        )
        #expect(url.lastPathComponent == "2026-03-14-bbbb.mp4")
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func uniqueOutputURLUsesProvidedTimeZone() throws {
        let instant = date("2026-03-14T23:30:00Z")
        let url = try OutputNamer.uniqueOutputURL(
            in: URL(fileURLWithPath: "/tmp/quilt-output", isDirectory: true),
            date: instant,
            timeZone: TimeZone(secondsFromGMT: 2 * 3600)!,
            identifierProvider: { "k7q2" },
            fileExists: { _ in false }
        )
        #expect(url.lastPathComponent == "2026-03-15-k7q2.mp4")
    }
}
