import Foundation

/// Tracks which folders get opened, so the sidebar can offer "frequent" and
/// "recent" without the user curating anything.
///
/// Pure value type: the caller owns persistence and supplies the clock, so the
/// ranking is testable without touching `UserDefaults` or waiting for real time
/// to pass.
public struct WorkspaceVisitLog: Equatable, Sendable {
    public struct Visit: Equatable, Sendable, Codable {
        public let path: String
        public var count: Int
        public var lastVisited: Date

        public init(path: String, count: Int, lastVisited: Date) {
            self.path = path
            self.count = count
            self.lastVisited = lastVisited
        }
    }

    /// Keyed by path so a folder cannot appear twice under different URL spellings.
    private var visits: [String: Visit] = [:]

    /// Old paths are only pruned on write, so a log that stops being written stops
    /// growing on its own. This bound keeps that from mattering.
    public static let capacity = 200

    /// The newest folders that are kept however rarely they were opened.
    ///
    /// Ranking by count alone closed the log once it filled up with folders seen
    /// twice or more: a folder opened for the first time was the 201st by count,
    /// was dropped on the spot, and so could never become "recent" or a habit.
    public static let recentReserve = 40

    public init() {}

    public init(visits: [Visit]) {
        for visit in visits { self.visits[visit.path] = visit }
        pruneIfNeeded()
    }

    public var all: [Visit] { Array(visits.values) }

    /// - Parameter missing: paths known not to exist any more. They stay in the log
    ///   — an unmounted volume comes back — but give up their place first when room
    ///   is needed.
    public mutating func record(_ url: URL, now: Date, evictingFirst missing: Set<String> = []) {
        let path = url.standardizedFileURL.path
        if var existing = visits[path] {
            existing.count += 1
            existing.lastVisited = now
            visits[path] = existing
        } else {
            visits[path] = Visit(path: path, count: 1, lastVisited: now)
        }
        pruneIfNeeded(evictingFirst: missing)
    }

    public mutating func forget(_ url: URL) {
        visits.removeValue(forKey: url.standardizedFileURL.path)
    }

    /// Most-opened first.
    ///
    /// A folder seen once is excluded: a single visit says nothing about habit,
    /// and letting it in means the section churns with every stray folder opened.
    /// Ties break on recency so the list still reorders as habits move.
    public func frequent(limit: Int, excluding excluded: Set<String> = []) -> [URL] {
        visits.values
            .filter { $0.count > 1 && !excluded.contains($0.path) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.lastVisited > rhs.lastVisited
            }
            .prefix(limit)
            .map { URL(fileURLWithPath: $0.path, isDirectory: true) }
    }

    /// Most-recent first.
    public func recent(limit: Int, excluding excluded: Set<String> = []) -> [URL] {
        visits.values
            .filter { !excluded.contains($0.path) }
            .sorted { $0.lastVisited > $1.lastVisited }
            .prefix(limit)
            .map { URL(fileURLWithPath: $0.path, isDirectory: true) }
    }

    /// The paths among these that no longer lead anywhere.
    ///
    /// Only "no such file" counts. A folder that cannot be examined — permission
    /// not granted, a server that does not answer — may well still be there, and
    /// hiding it would make a working entry disappear.
    ///
    /// Touches the filesystem, so call it off the main thread. Stops early when the
    /// enclosing `Task` is cancelled.
    public static func missing(among paths: some Sequence<String>) -> Set<String> {
        var missing: Set<String> = []
        for path in paths {
            if Task.isCancelled { break }
            var info = stat()
            guard stat(path, &info) != 0 else { continue }
            if errno == ENOENT || errno == ENOTDIR { missing.insert(path) }
        }
        return missing
    }

    /// Drops the least useful entries once over capacity: folders that are gone
    /// first, then fewest visits, oldest breaking ties, so a rarely-used folder goes
    /// before a habit. The newest `recentReserve` folders are exempt.
    private mutating func pruneIfNeeded(evictingFirst missing: Set<String> = []) {
        guard visits.count > Self.capacity else { return }
        let reserved = Set(
            visits.values
                .filter { !missing.contains($0.path) }
                .sorted { $0.lastVisited > $1.lastVisited }
                .prefix(Self.recentReserve)
                .map(\.path)
        )
        let survivors = visits.values
            .sorted { lhs, rhs in
                let (keepsLeft, keepsRight) = (reserved.contains(lhs.path), reserved.contains(rhs.path))
                if keepsLeft != keepsRight { return keepsLeft }
                let (goneLeft, goneRight) = (missing.contains(lhs.path), missing.contains(rhs.path))
                if goneLeft != goneRight { return goneRight }
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.lastVisited > rhs.lastVisited
            }
            .prefix(Self.capacity)
        visits = Dictionary(uniqueKeysWithValues: survivors.map { ($0.path, $0) })
    }
}
