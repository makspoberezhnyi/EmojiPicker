import Foundation

public struct UsageRecord: Codable, Sendable, Hashable {
    public let count: Int
    public let lastUsed: Date

    public init(count: Int, lastUsed: Date) {
        self.count = count
        self.lastUsed = lastUsed
    }
}

public struct UsageSnapshot: Sendable {
    /// Upper bound of `recencyBoost`; keeps usage from overpowering text relevance.
    public static let maxBoost: Double = 15.0

    /// Time constant of the exponential decay.
    static let decayTimeConstant: TimeInterval = 60 * 60 * 24 * 30

    public let records: [String: UsageRecord]

    public init(records: [String: UsageRecord] = [:]) {
        self.records = records
    }

    /// A bounded `0...15` ranking boost: grows with how often an emoji was picked
    /// (saturating at 10 picks) and decays exponentially over ~30 days since the last pick.
    /// A `lastUsed` in the future (clock changes) is treated as "just now".
    public func recencyBoost(for emoji: String, now: Date = Date()) -> Double {
        guard let record = records[emoji], record.count > 0 else { return 0 }
        let age = max(0, now.timeIntervalSince(record.lastUsed))
        let decay = exp(-age / Self.decayTimeConstant)
        let frequency = min(1.0, log10(1.0 + Double(record.count)) / log10(11.0))
        let boost = Self.maxBoost * (0.4 + 0.6 * frequency) * decay
        return min(Self.maxBoost, max(0, boost))
    }
}

public final class UsageStore: @unchecked Sendable {
    private let storageURL: URL
    private var records: [String: UsageRecord] = [:]
    private let lock = NSLock()

    public init(storageURL: URL? = nil) {
        let defaultStorageURL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("EmojiPicker", isDirectory: true)
            .appendingPathComponent("usage.json")
        self.storageURL = storageURL ?? defaultStorageURL
        load()
    }

    private func load() {
        lock.lock()
        defer { lock.unlock() }

        do {
            let data = try Data(contentsOf: storageURL)
            records = try JSONDecoder().decode([String: UsageRecord].self, from: data)
        } catch {
            records = [:]
        }
    }

    /// Persists `records`. The caller MUST already hold `lock` (NSLock is not re-entrant).
    private func saveLocked() {
        do {
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(records)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            NSLog("EmojiPicker: failed to save usage data: \(error.localizedDescription)")
        }
    }

    public func recordSelection(emoji: String, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }

        let count = (records[emoji]?.count ?? 0) + 1
        records[emoji] = UsageRecord(count: count, lastUsed: now)
        saveLocked()
    }

    public func snapshot() -> UsageSnapshot {
        lock.lock()
        defer { lock.unlock() }

        return UsageSnapshot(records: records)
    }

    public func recentEmojis(limit: Int = 8) -> [String] {
        lock.lock()
        defer { lock.unlock() }

        return records
            .sorted {
                if $0.value.lastUsed != $1.value.lastUsed { return $0.value.lastUsed > $1.value.lastUsed }
                return $0.key < $1.key
            }
            .prefix(max(0, limit))
            .map(\.key)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }

        records = [:]
        saveLocked()
    }
}
