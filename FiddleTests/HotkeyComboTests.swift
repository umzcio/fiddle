//
//  HotkeyComboTests.swift
//  FiddleTests
//
//  Round-trip tests for the combo-token <-> KeyboardShortcuts.Shortcut mapping.
//

import XCTest
import KeyboardShortcuts
@testable import Fiddle

final class HotkeyComboTests: XCTestCase {
    func testParsePlainFunctionKey() {
        let s = HotkeyCombo.parse("F6")
        XCTAssertEqual(s, KeyboardShortcuts.Shortcut(.f6))
    }

    func testParseWithModifiers() {
        let s = HotkeyCombo.parse("ctrl+opt+KeyP")
        XCTAssertEqual(s, KeyboardShortcuts.Shortcut(.p, modifiers: [.control, .option]))
    }

    func testParseCommandEscape() {
        let s = HotkeyCombo.parse("cmd+Escape")
        XCTAssertEqual(s, KeyboardShortcuts.Shortcut(.escape, modifiers: [.command]))
    }

    func testParseDigit() {
        XCTAssertEqual(HotkeyCombo.parse("Digit1"), KeyboardShortcuts.Shortcut(.one))
    }

    func testParseModifierOrderIsIrrelevant() {
        XCTAssertEqual(HotkeyCombo.parse("cmd+ctrl+KeyK"),
                       HotkeyCombo.parse("ctrl+cmd+KeyK"))
    }

    func testParseRejectsModifierOnly() {
        XCTAssertNil(HotkeyCombo.parse("cmd+shift"))
    }

    func testParseRejectsUnknownToken() {
        XCTAssertNil(HotkeyCombo.parse("Banana"))
    }

    func testParseRejectsEmpty() {
        XCTAssertNil(HotkeyCombo.parse(""))
    }

    func testGlobalHotkeyRejectsBareKeys() {
        XCTAssertFalse(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.a)))
        XCTAssertFalse(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.one)))
        XCTAssertFalse(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.space)))
        XCTAssertFalse(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.escape)))
    }

    // Shift alone is ordinary typing: Shift+A is just a capital A.
    func testGlobalHotkeyRejectsShiftOnly() {
        XCTAssertFalse(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.a, modifiers: [.shift])))
        XCTAssertFalse(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.escape, modifiers: [.shift])))
        XCTAssertTrue(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.f6, modifiers: [.shift])))
    }

    func testGlobalHotkeyAllowsFunctionKeysAndModifiedKeys() {
        XCTAssertTrue(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.f6)))
        XCTAssertTrue(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.f12)))
        XCTAssertTrue(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.a, modifiers: [.command])))
        XCTAssertTrue(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.a, modifiers: [.option, .shift])))
        XCTAssertTrue(HotkeyCombo.isAcceptableGlobalHotkey(KeyboardShortcuts.Shortcut(.escape, modifiers: [.command])))
    }

    func testStringFromShortcutCanonicalOrder() {
        let s = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .control])
        XCTAssertEqual(HotkeyCombo.string(from: s), "ctrl+cmd+KeyK")
    }

    func testStringFromPlainKey() {
        XCTAssertEqual(HotkeyCombo.string(from: KeyboardShortcuts.Shortcut(.f7)), "F7")
    }

    func testRoundTrip() {
        for token in ["ctrl+opt+KeyP", "cmd+Escape", "shift+KeyA"] + HotkeyCombo.codeToKey.keys {
            guard let shortcut = HotkeyCombo.parse(token) else {
                return XCTFail("failed to parse \(token)")
            }
            XCTAssertEqual(HotkeyCombo.string(from: shortcut), token,
                           "round trip mismatch for \(token)")
        }
    }
}

final class StoredHotkeyTests: XCTestCase {
    private let defaults: [HotkeyAction: KeyboardShortcuts.Shortcut] = [
        .startStop: .init(.f6),
        .toggleJiggler: .init(.f7),
        .pickPosition: .init(.p, modifiers: [.control, .option]),
        .panic: .init(.escape, modifiers: [.command]),
    ]

    // KeyboardShortcuts registers whatever is in UserDefaults at launch, and
    // another process can write it. With no sealed copy, everything must be
    // at its default.
    func testWithoutTrustedCopyEveryChangedBindingIsReset() {
        var stored = defaults
        stored[.startStop] = .init(.a, modifiers: [.command])
        stored[.panic] = nil
        let reset = HotkeyManager.actionsToReset(current: { stored[$0] }, trusted: nil)
        XCTAssertEqual(Set(reset), [.startStop, .panic])
        XCTAssertEqual(HotkeyManager.expectedBinding(for: .startStop, trusted: nil), defaults[.startStop])
    }

    func testBindingsMatchingTheSealedCopyAreKept() {
        var stored = defaults
        stored[.startStop] = .init(.s, modifiers: [.command, .option])
        let trusted = ["startStop": "opt+cmd+KeyS"]
        XCTAssertEqual(HotkeyCombo.string(from: stored[.startStop]!), "opt+cmd+KeyS")
        XCTAssertTrue(HotkeyManager.actionsToReset(current: { stored[$0] }, trusted: trusted).isEmpty)
    }

    // A planted Shift+A differs from the sealed F6, so it goes back to F6.
    func testPlantedBindingIsPutBackToTheSealedOne() {
        var stored = defaults
        stored[.startStop] = .init(.a, modifiers: [.shift])
        let trusted = ["startStop": "ctrl+KeyJ"]
        XCTAssertEqual(HotkeyManager.actionsToReset(current: { stored[$0] }, trusted: trusted), [.startStop])
        XCTAssertEqual(HotkeyManager.expectedBinding(for: .startStop, trusted: trusted), .init(.j, modifiers: [.control]))
    }

    // A sealed binding that the modifier rule now refuses falls back to the default.
    func testRefusedSealedBindingFallsBackToDefault() {
        let trusted = ["startStop": "shift+KeyA", "panic": "Space"]
        XCTAssertEqual(HotkeyManager.expectedBinding(for: .startStop, trusted: trusted), defaults[.startStop])
        XCTAssertEqual(HotkeyManager.expectedBinding(for: .panic, trusted: trusted), defaults[.panic])
    }

    // What launch seals is computed from the expected bindings, not read back.
    func testExpectedTokensFallBackToDefaults() {
        XCTAssertEqual(HotkeyManager.expectedTokens(trusted: nil),
                       ["startStop": "F6", "toggleJiggler": "F7", "pickPosition": "ctrl+opt+KeyP", "panic": "cmd+Escape"])
        XCTAssertEqual(HotkeyManager.expectedTokens(trusted: ["startStop": "ctrl+KeyJ"])["startStop"], "ctrl+KeyJ")
    }
}

/// What macOS has registered, which is not always what is stored: any program
/// can write the stored bindings, and the package loses track.
@MainActor
final class RegisteredHotkeyTests: XCTestCase {
    private let mac = FakeMac()
    private let panic = KeyboardShortcuts.Shortcut(.escape, modifiers: [.command])
    private let systemAwake = Config.wakeLock(WakeLockConfig(keepDisplayAwake: false, keepSystemAwake: true))

    func testPanicStillStopsARunAfterAnotherHotkeyWasGivenItsKeys() {
        let controller = FiddleController.forTesting(on: mac)
        defer { controller.handle(.stop) }
        controller.handle(.start(mode: .wakeLock, config: systemAwake))
        mac.hotkeys.overwrite(.startStop, with: panic)
        XCTAssertEqual(mac.hotkeys.stored[.startStop], .init(.f6), "it is put back")
        mac.hotkeys.press(panic)
        XCTAssertEqual(controller.loadFakePage().status, .idle)
    }

    func testRebindingAHotkeyLeavesTheOthersWorking() {
        let hotkeys = HotkeyManager(registry: mac.hotkeys)
        hotkeys.register(trusted: nil)
        mac.hotkeys.overwrite(.startStop, with: panic)
        hotkeys.setShortcut(.init(.f8), for: .startStop)
        XCTAssertTrue(mac.hotkeys.registered.isSuperset(of: mac.hotkeys.stored.values))
    }

    // Nobody has to interfere for this one: swap two keys, then reset.
    func testResettingSwappedHotkeysLeavesBothWorking() {
        let hotkeys = HotkeyManager(registry: mac.hotkeys)
        hotkeys.register(trusted: ["startStop": "F7", "toggleJiggler": "F6"])
        XCTAssertEqual(mac.hotkeys.stored[.startStop], .init(.f7))
        hotkeys.resetToDefaults()
        XCTAssertEqual(mac.hotkeys.stored[.startStop], .init(.f6))
        XCTAssertTrue(mac.hotkeys.registered.isSuperset(of: mac.hotkeys.stored.values))
    }

    // An alert must not give another program the time to silence Panic, or be
    // buried under more alerts.
    func testHotkeysArePutBackWhileAnAlertIsOpenAndToldAboutAfterIt() {
        let controller = FiddleController.forTesting(on: mac)
        var open = 0
        mac.answer = { [mac, panic] _ in
            open += 1
            defer { open -= 1 }
            XCTAssertEqual(open, 1, "one alert at a time")
            if mac.asked.count == 1 {
                mac.hotkeys.overwrite(.panic, with: .init(.f9))
                mac.hotkeys.overwrite(.toggleJiggler, with: .init(.f9))
                XCTAssertEqual(mac.hotkeys.stored[.panic], panic)
            }
            return true
        }
        mac.hotkeys.overwrite(.startStop, with: .init(.f9))
        for _ in 0..<20 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(mac.asked.map { $0.text.components(separatedBy: ": ").last },
                       ["Start / Stop.", "Panic, Toggle Jiggler."])
        withExtendedLifetime(controller) {}
    }
}
