//
//  Macro.swift
//  Fiddle
//
//  A macro is a named, ordered list of steps (click / wait / move). It compiles
//  to the same [RecordedEvent] timeline the PlaybackEngine already plays, so the
//  sequencer reuses the recorder's playback path. Pure and unit testable.
//

import Foundation

enum MacroStepKind: String, Codable { case click, wait, move }

struct MacroStep: Codable, Equatable {
    var kind: MacroStepKind
    var button: MouseButton    // click only
    var clickType: ClickType   // click only
    var x: Int                 // click / move
    var y: Int                 // click / move
    var ms: Int                // wait only
}

struct Macro: Codable, Equatable {
    var id: String
    var name: String
    var steps: [MacroStep]
}

/// Macro and profile ids are opaque tokens (the page mints `m<N>` / `p<N>`).
/// The page interpolates them into markup, so anything outside a plain token
/// alphabet is rejected at decode time, from the settings blob or the bridge.
/// So is an empty id, which a `MacroConfig` uses for "no macro".
enum LibraryID {
    static func isValid(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
    }

    static func decode<K: CodingKey>(from c: KeyedDecodingContainer<K>, forKey key: K) throws -> String {
        let id = try c.decodeIfPresent(String.self, forKey: key) ?? ""
        guard isValid(id) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "id is not a plain token")
        }
        return id
    }
}

// MARK: - Lenient decoders

extension MacroStep {
    private enum CodingKeys: String, CodingKey { case kind, button, clickType, x, y, ms }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind      = try c.decodeIfPresent(MacroStepKind.self, forKey: .kind)      ?? .click
        button    = try c.decodeIfPresent(MouseButton.self,   forKey: .button)    ?? .left
        clickType = try c.decodeIfPresent(ClickType.self,     forKey: .clickType) ?? .single
        x         = StepBounds.coordinate(try c.decodeIfPresent(Int.self, forKey: .x) ?? 0)
        y         = StepBounds.coordinate(try c.decodeIfPresent(Int.self, forKey: .y) ?? 0)
        ms        = StepBounds.delay(try c.decodeIfPresent(Int.self,      forKey: .ms) ?? 0)
    }
}

/// Ranges every stored or bridged step field is clamped to on decode. Values
/// outside them mean nothing to the engines, and they keep each number exact
/// as a JavaScript double, so the page and the native side always agree on a
/// step (the unverified-recording check compares them).
enum StepBounds {
    static func coordinate(_ v: Int) -> Int { min(max(v, -1_000_000), 1_000_000) }
    /// At most a day.
    static func delay(_ v: Int) -> Int { min(max(v, 0), 86_400_000) }
}

extension Macro {
    private enum CodingKeys: String, CodingKey { case id, name, steps }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id    = try LibraryID.decode(from: c, forKey: .id)
        name  = try c.decodeIfPresent(String.self,      forKey: .name)  ?? ""
        steps = try c.decodeIfPresent([MacroStep].self, forKey: .steps) ?? []
    }
}

/// Playback selector for a saved macro.
struct MacroConfig: Codable, Equatable {
    var macroId: String
    var `repeat`: RepeatMode
    var times: Int
}

enum MacroCompiler {
    /// Compile macro steps into a playback timeline. Wait steps accumulate into
    /// the delay before the next action; clicks emit down/up pairs; moves emit a
    /// single move event.
    static func compile(_ steps: [MacroStep]) -> [RecordedEvent] {
        var out: [RecordedEvent] = []
        var pending = 0
        for step in steps {
            switch step.kind {
            case .wait:
                pending += max(0, step.ms)
            case .move:
                out.append(RecordedEvent(kind: .move, button: .left, x: step.x, y: step.y, delayMs: pending))
                pending = 0
            case .click:
                let pairs = step.clickType == .double ? 2 : 1
                for pair in 0..<pairs {
                    // The second pair of a double click carries clickState 2 on
                    // both events so target apps register a real double-click.
                    out.append(RecordedEvent(kind: .down, button: step.button, x: step.x, y: step.y, delayMs: pair == 0 ? pending : 30, clickState: pair + 1))
                    out.append(RecordedEvent(kind: .up, button: step.button, x: step.x, y: step.y, delayMs: 10, clickState: pair + 1))
                }
                pending = 0
            }
        }
        return out
    }
}
