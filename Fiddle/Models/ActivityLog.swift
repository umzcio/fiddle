//
//  ActivityLog.swift
//  Fiddle
//
//  The session's recent activity, for the Activity Log view. Kept here rather
//  than in the page, because a page is unloaded soon after its window closes.
//  Never persisted.
//

import Foundation

struct ActivityEntry: Encodable, Equatable {
    let at: Int          // milliseconds since 1970, as JavaScript's Date takes it
    let message: String
    let level: String    // "info", "warn" or "error"
}

struct ActivityLog {
    /// The page trims its own copy to the same length (pushActivity in app.js).
    static let capacity = 60

    /// Newest first, the order the view lists them in.
    private(set) var entries: [ActivityEntry] = []

    mutating func add(_ message: String, level: String, at date: Date = Date()) {
        let entry = ActivityEntry(at: Int(date.timeIntervalSince1970 * 1000), message: message, level: level)
        entries.insert(entry, at: 0)
        if entries.count > Self.capacity { entries.removeLast() }
    }

    mutating func clear() { entries = [] }
}
