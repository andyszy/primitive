import Foundation

/// Most-recently-used tracker. Pure value type; owners keep it behind their own queue.
public struct MRU<Key: Hashable & Sendable>: Sendable {
    private var dates: [Key: Date] = [:]
    public init() {}

    /// Marks `key` as used at `date`, replacing any earlier value.
    public mutating func touch(_ key: Key, at date: Date = Date()) {
        dates[key] = date
    }

    /// Records `date` only when the key has never been seen (used for seeding).
    public mutating func seedIfAbsent(_ key: Key, at date: Date) {
        if dates[key] == nil { dates[key] = date }
    }

    public func date(for key: Key) -> Date? { dates[key] }

    /// Drops every key not in `keys`.
    public mutating func retain(_ keys: Set<Key>) {
        dates = dates.filter { keys.contains($0.key) }
    }

    /// Keys newest first.
    public func ordered() -> [Key] {
        dates.sorted { $0.value > $1.value }.map(\.key)
    }

    public var count: Int { dates.count }
}
