import XCTest
@testable import EmojiPickerCore

final class UsageStoreTests: XCTestCase {
    var store: UsageStore!
    var tempURL: URL!

    override func setUp() {
        super.setUp()
        tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = UsageStore(storageURL: tempURL)
    }

    override func tearDown() {
        super.tearDown()
        try? FileManager.default.removeItem(at: tempURL)
    }

    func testRecordingSelections() {
        let now = Date()
        store.recordSelection(emoji: "🔥", now: now)
        store.recordSelection(emoji: "🍕", now: now.addingTimeInterval(3600))

        let newStore = UsageStore(storageURL: tempURL)
        let snapshot = newStore.snapshot()
        XCTAssertEqual(snapshot.records.count, 2)
        XCTAssertEqual(snapshot.records["🔥"]?.count, 1)
        XCTAssertEqual(snapshot.records["🍕"]?.count, 1)
    }

    func testRecentEmojisOrdering() {
        let now = Date()
        store.recordSelection(emoji: "🔥", now: now)
        store.recordSelection(emoji: "🍕", now: now.addingTimeInterval(3600))
        store.recordSelection(emoji: "🔥", now: now.addingTimeInterval(7200))

        let recentEmojis = store.recentEmojis(limit: 2)
        XCTAssertEqual(recentEmojis, ["🔥", "🍕"])
    }

    func testRecencyBoost() {
        let now = Date()
        let pastDate = now.addingTimeInterval(-86400 * 31) // 31 days ago
        let snapshot = UsageSnapshot(records: [
            "🔥": UsageRecord(count: 1, lastUsed: now),
            "🍕": UsageRecord(count: 1, lastUsed: pastDate)
        ])

        let recentBoost = snapshot.recencyBoost(for: "🔥", now: now)
        let oldBoost = snapshot.recencyBoost(for: "🍕", now: now)

        XCTAssertGreaterThan(recentBoost, oldBoost)
        XCTAssertGreaterThan(oldBoost, 0)
        XCTAssertLessThanOrEqual(recentBoost, 15.0)
    }

    func testRecencyBoostIsBoundedAndHandlesEdgeCases() {
        let now = Date()
        let snapshot = UsageSnapshot(records: [
            "🔥": UsageRecord(count: 10_000, lastUsed: now),
            "🍕": UsageRecord(count: 3, lastUsed: now.addingTimeInterval(3600)) // in the future
        ])

        XCTAssertLessThanOrEqual(snapshot.recencyBoost(for: "🔥", now: now), 15.0)
        XCTAssertGreaterThan(snapshot.recencyBoost(for: "🍕", now: now), 0)
        XCTAssertLessThanOrEqual(snapshot.recencyBoost(for: "🍕", now: now), 15.0)
        XCTAssertEqual(snapshot.recencyBoost(for: "🚀", now: now), 0)
    }

    func testMoreFrequentUseBoostsMore() {
        let now = Date()
        let snapshot = UsageSnapshot(records: [
            "🔥": UsageRecord(count: 8, lastUsed: now),
            "🍕": UsageRecord(count: 1, lastUsed: now)
        ])
        XCTAssertGreaterThan(snapshot.recencyBoost(for: "🔥", now: now), snapshot.recencyBoost(for: "🍕", now: now))
    }

    func testSavingCreatesMissingParentDirectories() {
        let nested = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("a/b")
            .appendingPathComponent("usage.json")
        defer { try? FileManager.default.removeItem(at: nested.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()) }

        UsageStore(storageURL: nested).recordSelection(emoji: "🔥")
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))
        XCTAssertEqual(UsageStore(storageURL: nested).snapshot().records["🔥"]?.count, 1)
    }

    func testReset() {
        let now = Date()
        store.recordSelection(emoji: "🔥", now: now)
        store.reset()

        let snapshot = store.snapshot()
        XCTAssertTrue(snapshot.records.isEmpty)

        // Verify file is empty
        let fileContents = try? String(contentsOf: tempURL, encoding: .utf8)
        XCTAssertEqual(fileContents, "{}")
    }
}