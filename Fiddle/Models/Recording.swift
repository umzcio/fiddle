//
//  Recording.swift
//  Fiddle
//
//  The Click Recorder data model and its pure logic: the raw captured events,
//  the playback config carried on the wire, and projections used for display.
//  Kept free of any tap/posting concerns so it is fully unit testable.
//

import CoreGraphics
import Foundation

/// One raw captured mouse event. `delayMs` is the delay before this event since
/// the previous one (the first kept event uses the time since recording started,
/// which also spaces repeated playback loops).
struct RecordedEvent: Codable, Equatable {
    enum Kind: String, Codable { case down, up, move }
    var kind: Kind
    var button: MouseButton
    var x: Int
    var y: Int
    var delayMs: Int
    /// CGEvent click state: 2 on both events of a double-click's second pair
    /// (3 for a triple), 1 otherwise. Target apps read this field to detect
    /// multi-clicks, so playback must reproduce it.
    var clickState: Int = 1
}

// MARK: - Lenient decoder

extension RecordedEvent {
    private enum CodingKeys: String, CodingKey { case kind, button, x, y, delayMs, clickState }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind       = try c.decodeIfPresent(Kind.self,        forKey: .kind)       ?? .down
        button     = try c.decodeIfPresent(MouseButton.self, forKey: .button)     ?? .left
        x          = StepBounds.coordinate(try c.decodeIfPresent(Int.self, forKey: .x) ?? 0)
        y          = StepBounds.coordinate(try c.decodeIfPresent(Int.self, forKey: .y) ?? 0)
        delayMs    = StepBounds.delay(try c.decodeIfPresent(Int.self,      forKey: .delayMs) ?? 0)
        clickState = try c.decodeIfPresent(Int.self,         forKey: .clickState) ?? 1
    }
}

/// Playback repeat config, mirroring the Auto Clicker's repeat controls.
struct RecorderConfig: Codable, Equatable {
    var `repeat`: RepeatMode
    var times: Int
}

extension RecorderConfig {
    private enum CodingKeys: String, CodingKey { case `repeat`, times }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        `repeat` = try c.decodeIfPresent(RepeatMode.self, forKey: .repeat) ?? .until
        times    = ConfigBounds.count(try c.decodeIfPresent(Int.self, forKey: .times) ?? 5)
    }
}

/// A display projection of the sequence for the UI step list. `label` is the
/// human-readable text; the typed fields below are what the sequencer's
/// import reads, so it never has to parse the label.
struct DisplayStep: Codable, Equatable {
    var label: String
    var x: Int
    var y: Int
    var delayMs: Int
    /// "click", "press", "release", or "move".
    var kind: String = "click"
    var button: MouseButton = .left
    /// .double when the source events carried a multi-click state.
    var clickType: ClickType = .single
}

// MARK: - Lenient decoder

extension DisplayStep {
    private enum CodingKeys: String, CodingKey { case label, x, y, delayMs, kind, button, clickType }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label     = try c.decodeIfPresent(String.self,      forKey: .label)     ?? ""
        x         = try c.decodeIfPresent(Int.self,         forKey: .x)         ?? 0
        y         = try c.decodeIfPresent(Int.self,         forKey: .y)         ?? 0
        delayMs   = try c.decodeIfPresent(Int.self,         forKey: .delayMs)   ?? 0
        kind      = try c.decodeIfPresent(String.self,      forKey: .kind)      ?? "click"
        button    = try c.decodeIfPresent(MouseButton.self,  forKey: .button)    ?? .left
        clickType = try c.decodeIfPresent(ClickType.self,   forKey: .clickType) ?? .single
    }
}

/// Maps a Core Graphics event type to a recorder button + kind, or nil if the
/// event is not a mouse button event we record.
enum RecordEventMapping {
    static func event(for type: CGEventType) -> (button: MouseButton, kind: RecordedEvent.Kind)? {
        switch type {
        case .leftMouseDown:  return (.left, .down)
        case .leftMouseUp:    return (.left, .up)
        case .rightMouseDown: return (.right, .down)
        case .rightMouseUp:   return (.right, .up)
        case .otherMouseDown: return (.middle, .down)
        case .otherMouseUp:   return (.middle, .up)
        default:              return nil
        }
    }
}

enum RecordedSequence {
    /// The macro steps the sequencer's "Import last recording" appends for a
    /// recording (app.js importRecording builds the same list from these
    /// display steps; keep the two in step). Used to carry an unverified
    /// recording's flag over to the macro it is imported into.
    static func importedMacroSteps(_ display: [DisplayStep]) -> [MacroStep] {
        var out: [MacroStep] = []
        for s in display {
            if s.delayMs > 0 {
                out.append(MacroStep(kind: .wait, button: .left, clickType: .single, x: 0, y: 0, ms: s.delayMs))
            }
            switch s.kind {
            case "click", "press":
                out.append(MacroStep(kind: .click, button: s.button, clickType: s.clickType == .double ? .double : .single, x: s.x, y: s.y, ms: 0))
            case "move":
                out.append(MacroStep(kind: .move, button: .left, clickType: .single, x: s.x, y: s.y, ms: 0))
            default:
                break
            }
        }
        return out
    }

    /// Coalesce a down+up of the same button at the same point into one "click"
    /// row; render anything else as a press/release row. A coalesced click shows
    /// the down event's delay.
    static func displaySteps(_ events: [RecordedEvent]) -> [DisplayStep] {
        var steps: [DisplayStep] = []
        var i = 0
        while i < events.count {
            let e = events[i]
            if e.kind == .down, i + 1 < events.count {
                let n = events[i + 1]
                if n.kind == .up, n.button == e.button, n.x == e.x, n.y == e.y {
                    var multi = max(e.clickState, n.clickState) >= 2
                    var consumed = 2
                    // Fold in any further down/up pairs of the same button at
                    // the same point that carry a multi-click state, so a
                    // physical double- (or triple-) click's four (or six) raw
                    // events become exactly one display step.
                    while i + consumed + 1 < events.count {
                        let d = events[i + consumed]
                        let u = events[i + consumed + 1]
                        guard d.kind == .down, u.kind == .up,
                              d.button == e.button, u.button == e.button,
                              d.x == e.x, d.y == e.y, u.x == e.x, u.y == e.y,
                              max(d.clickState, u.clickState) >= 2
                        else { break }
                        multi = true
                        consumed += 2
                    }
                    steps.append(DisplayStep(label: "\(name(e.button)) click",
                                             x: e.x, y: e.y, delayMs: e.delayMs,
                                             kind: "click",
                                             button: e.button,
                                             clickType: multi ? .double : .single))
                    i += consumed
                    continue
                }
            }
            let verb: String
            switch e.kind {
            case .down: verb = "press"
            case .up:   verb = "release"
            case .move: verb = "move"
            }
            steps.append(DisplayStep(label: "\(name(e.button)) \(verb)",
                                     x: e.x, y: e.y, delayMs: e.delayMs,
                                     kind: verb,
                                     button: e.button,
                                     clickType: e.clickState >= 2 ? .double : .single))
            i += 1
        }
        return steps
    }

    private static func name(_ button: MouseButton) -> String {
        switch button {
        case .left:   return "Left"
        case .right:  return "Right"
        case .middle: return "Middle"
        }
    }
}
