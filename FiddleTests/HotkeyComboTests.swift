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

    func testAllHotkeysWorkWhicheverHadBeenGivenTheKeysOfAnother() {
        let hotkeys = HotkeyManager(registry: mac.hotkeys)
        hotkeys.register(trusted: nil)
        let all = mac.hotkeys.registered
        XCTAssertEqual(all.count, 4)
        for changed in HotkeyAction.allCases {
            for other in HotkeyAction.allCases where other != changed {
                mac.hotkeys.overwrite(HotkeyManager.name(for: changed), with: HotkeyManager.name(for: other).defaultShortcut!)
                XCTAssertEqual(hotkeys.reconcile(trusted: nil), [changed])
                XCTAssertEqual(mac.hotkeys.registered, all, "\(changed) had the keys of \(other)")
            }
        }
    }

    // Nobody has to interfere for this one: swap two keys, then reset.
    func testResettingSwappedHotkeysLeavesBothWorking() {
        let controller = FiddleController.forTesting(on: mac)
        let all = mac.hotkeys.registered
        for (action, combo) in [(HotkeyAction.startStop, "F8"), (.toggleJiggler, "F6"), (.startStop, "F7")] {
            controller.handle(.setHotkey(action: action, combo: combo))
        }
        XCTAssertEqual(mac.hotkeys.stored[.startStop], .init(.f7))
        XCTAssertEqual(mac.hotkeys.stored[.toggleJiggler], .init(.f6))
        XCTAssertEqual(mac.hotkeys.registered, all)
        controller.handle(.resetHotkeys)
        XCTAssertEqual(mac.hotkeys.stored[.startStop], .init(.f6))
        XCTAssertEqual(mac.hotkeys.registered, all)
        XCTAssertEqual(mac.asked, [], "the user's own changes need no warning")
    }

    // The package can register what it finds stored. By then that may be a key
    // the user needs for typing, or one that crashes it.
    func testAKeyStoredByAnotherProgramIsNeverRegistered() {
        let hotkeys = HotkeyManager(registry: mac.hotkeys)
        hotkeys.register(trusted: nil)
        mac.hotkeys.afterStoring = { [mac] in mac.hotkeys.overwrite(.startStop, with: .init(.a)) }
        mac.hotkeys.overwrite(.startStop, with: panic)
        hotkeys.reconcile(trusted: nil)
        XCTAssertEqual(mac.hotkeys.registered, Set(HotkeyAction.allCases.compactMap { HotkeyManager.expectedBinding(for: $0, trusted: nil) }))
    }

    // `defaults -currentHost write` and an argument at launch both do this, and
    // Panic would stay dead however often fiddle put it back.
    func testWhatIsReadBeforeAStoredHotkeyIsRemoved() {
        let key = "KeyboardShortcuts_panic", domain = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            defaults.removePersistentDomain(forName: domain)
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        defaults.set("fiddle's", forKey: key)

        CFPreferencesSetValue(key as CFString, "for this Mac" as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        XCTAssertEqual(defaults.string(forKey: key), "for this Mac")
        PackageHotkeys.removeOverrides(of: key, in: domain as CFString)
        XCTAssertEqual(defaults.string(forKey: key), "fiddle's")

        UserDefaults.standard.setVolatileDomain(arguments.merging([key: "at launch"]) { $1 }, forName: UserDefaults.argumentDomain)
        XCTAssertEqual(defaults.string(forKey: key), "at launch")
        PackageHotkeys.removeOverrides(of: key, in: domain as CFString)
        XCTAssertEqual(defaults.string(forKey: key), "fiddle's")
        XCTAssertEqual(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain).count, arguments.count)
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

    // The app that runs these tests has the installed fiddle's hotkeys, and
    // used to store them again and register them a second time.
    func testTheTestHostLeavesTheInstalledHotkeysAlone() {
        KeyboardShortcuts.disable(.panic)   // in this process only
        var parts = mac.parts
        parts.hotkeys = HotkeyManager()
        let controller = FiddleController(store: SettingsStore(), parts: parts)
        XCTAssertFalse(KeyboardShortcuts.isEnabled(for: .panic))
        withExtendedLifetime(controller) {}
    }

    // An alert opened by a page's command holds up the main queue.
    func testAnOutsideChangeIsHeardWhileTheMainQueueIsHeldUp() {
        var heard = false
        let observer = StoredShortcutObserver { heard = true }
        let tried = expectation(description: "tried")
        DispatchQueue.main.async {
            observer.observeValue(forKeyPath: nil, of: nil, change: nil, context: nil)
            RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.1))
            XCTAssertTrue(heard)
            tried.fulfill()
        }
        wait(for: [tried], timeout: 5)
    }
}
