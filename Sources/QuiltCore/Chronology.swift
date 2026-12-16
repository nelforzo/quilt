import Foundation

/// The date candidates available for a clip, in priority order.
public struct ClipDates: Sendable, Equatable {
    /// Creation date embedded in the media metadata, if any.
    public var embeddedCreationDate: Date?
    /// Filesystem creation date, if available.
    public var fileCreationDate: Date?
    /// Filesystem content modification date, if available.
    public var contentModificationDate: Date?

    public init(
        embeddedCreationDate: Date? = nil,
        fileCreationDate: Date? = nil,
        contentModificationDate: Date? = nil
    ) {
        self.embeddedCreationDate = embeddedCreationDate
        self.fileCreationDate = fileCreationDate
        self.contentModificationDate = contentModificationDate
    }
}

public enum Chronology {
    /// Used when no date is available; sorts before every dated clip.
    public static let unavailableTimestamp = Date(timeIntervalSince1970: 0)

    /// Embedded creation date, then file creation date, then modification date,
    /// then the unavailable timestamp.
    public static func effectiveTimestamp(for dates: ClipDates) -> Date {
        dates.embeddedCreationDate
            ?? dates.fileCreationDate
            ?? dates.contentModificationDate
            ?? unavailableTimestamp
    }

    /// Sorts oldest first. Ties are broken by localized standard filename
    /// comparison, then standardized full path, then original order.
    public static func sorted<T>(
        _ items: [T],
        url: (T) -> URL,
        dates: (T) -> ClipDates
    ) -> [T] {
        items.enumerated().sorted { lhs, rhs in
            let left = lhs.element
            let right = rhs.element

            let leftTimestamp = effectiveTimestamp(for: dates(left))
            let rightTimestamp = effectiveTimestamp(for: dates(right))
            if leftTimestamp != rightTimestamp {
                return leftTimestamp < rightTimestamp
            }

            let leftURL = url(left)
            let rightURL = url(right)

            let nameOrder = leftURL.lastPathComponent.localizedStandardCompare(rightURL.lastPathComponent)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }

            let leftPath = leftURL.standardizedFileURL.path
            let rightPath = rightURL.standardizedFileURL.path
            if leftPath != rightPath {
                return leftPath < rightPath
            }

            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}
