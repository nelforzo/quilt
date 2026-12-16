import Foundation

public enum OutputNamingError: Error, Equatable, Sendable {
    case noUniqueNameAvailable
}

public enum OutputNamer {
    public static let identifierLength = 4
    public static let maxAttempts = 256

    private static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    /// `YYYY-MM-DD` in the Gregorian calendar and the given time zone.
    public static func datePrefix(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 1970
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// `YYYY-MM-DD-<identifier>.mp4`.
    public static func filename(
        for date: Date,
        identifier: String,
        timeZone: TimeZone = .current
    ) -> String {
        "\(datePrefix(for: date, timeZone: timeZone))-\(identifier).mp4"
    }

    /// Four random lowercase base-36 characters.
    public static func randomIdentifier() -> String {
        var generator = SystemRandomNumberGenerator()
        return randomIdentifier(using: &generator)
    }

    public static func randomIdentifier(using generator: inout some RandomNumberGenerator) -> String {
        String((0..<identifierLength).map { _ in
            alphabet[Int.random(in: 0..<alphabet.count, using: &generator)]
        })
    }

    /// Returns a free output URL in `directory`, regenerating the identifier
    /// whenever a file with that name already exists.
    public static func uniqueOutputURL(
        in directory: URL,
        date: Date,
        timeZone: TimeZone = .current,
        identifierProvider: () -> String = { randomIdentifier() },
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) throws -> URL {
        for _ in 0..<maxAttempts {
            let identifier = identifierProvider()
            let name = filename(for: date, identifier: identifier, timeZone: timeZone)
            let candidate = directory.appendingPathComponent(name, isDirectory: false)
            if !fileExists(candidate) {
                return candidate
            }
        }
        throw OutputNamingError.noUniqueNameAvailable
    }
}
