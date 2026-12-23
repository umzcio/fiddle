import XCTest
@testable import Fiddle

final class ActivityLogTests: XCTestCase {

    func testKeepsNewestFirstWithTheTimeInMilliseconds() {
        var log = ActivityLog()
        log.add("Started Auto Clicker", level: "info", at: Date(timeIntervalSince1970: 1.5))
        log.add("Stopped", level: "warn", at: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(log.entries, [
            ActivityEntry(at: 2000, message: "Stopped", level: "warn"),
            ActivityEntry(at: 1500, message: "Started Auto Clicker", level: "info"),
        ])
    }

    func testDropsTheOldestPastItsCapacity() {
        var log = ActivityLog()
        for i in 0..<(ActivityLog.capacity + 5) { log.add("line \(i)", level: "info") }
        XCTAssertEqual(log.entries.count, ActivityLog.capacity)
        XCTAssertEqual(log.entries.first?.message, "line \(ActivityLog.capacity + 4)")
        XCTAssertEqual(log.entries.last?.message, "line 5")
    }

    func testClearEmptiesTheLog() {
        var log = ActivityLog()
        log.add("Stopped", level: "info")
        log.clear()
        XCTAssertTrue(log.entries.isEmpty)
    }
}
