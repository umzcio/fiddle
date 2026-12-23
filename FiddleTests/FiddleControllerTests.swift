import KeyboardShortcuts
import XCTest
@testable import Fiddle

/// What a page is told when it loads. Pages are unloaded soon after their
/// window closes, so whatever the user would miss has to be replayed here.
@MainActor
final class FiddleControllerTests: XCTestCase {

    func testAPageGetsTheActivityFromBeforeItLoaded() {
        let controller = FiddleController.forTesting()
        controller.handle(.applyProfile(id: "missing"))   // logs an error with no page open
        let activity = controller.loadFakePage().activity
        XCTAssertEqual(activity?.map(\.message), ["That profile was not found."])
        XCTAssertEqual(activity?.map(\.level), ["error"])
    }

    func testClearedActivityDoesNotComeBack() {
        let controller = FiddleController.forTesting()
        controller.handle(.applyProfile(id: "missing"))
        controller.handle(.clearActivity)
        XCTAssertEqual(controller.loadFakePage().activity, [])
    }

    func testStartupNoticesAreInTheLogOnceHoweverManyPagesLoad() {
        let controller = FiddleController.forTesting(savedBlob: Data("not settings".utf8))
        XCTAssertFalse(controller.startupNotices.isEmpty)
        _ = controller.loadFakePage()
        let second = controller.loadFakePage()
        XCTAssertEqual(second.activity?.map(\.message), controller.startupNotices.reversed())
        XCTAssertTrue(second.errors.isEmpty, "a notice must not be logged again by every load")
    }

    func testMacroPlayerChoicesSurviveAReload() {
        let controller = FiddleController.forTesting()
        XCTAssertNil(controller.loadFakePage().macroPlayer)

        let other = FakePage()
        controller.addSink(other)
        let chosen = MacroConfig(macroId: "m2", repeat: .times, times: 7)
        controller.handle(.updateConfig(mode: .macro, config: .macro(chosen)))
        XCTAssertEqual(controller.loadFakePage().macroPlayer, chosen)
        XCTAssertNil(other.macroPlayer, "the other surface has its own macro buttons")
    }

    /// The start hotkey runs the last mode, and the window shows the applied
    /// profile's device, so the two have to agree.
    func testAnAppliedProfileAimsTheHotkeyAtItsDevice() {
        let controller = FiddleController.forTesting()
        controller.handle(.saveProfiles(profiles: ["mouse", "keyboard"].map { .forTesting(id: $0, name: $0, device: $0) }))
        func lastMode(from mode: String, applying profile: String) -> String {
            controller.handle(.setPref(key: "lastMode", value: .string(mode)))
            controller.handle(.applyProfile(id: profile))
            return controller.store.settings.prefs.lastMode
        }
        XCTAssertEqual(lastMode(from: "keyboard", applying: "mouse"), "clicker")
        XCTAssertEqual(lastMode(from: "clicker", applying: "keyboard"), "keyboard")
        XCTAssertEqual(lastMode(from: "jiggler", applying: "mouse"), "jiggler", "the device only matters to these two")
    }

    func testAPageThatLoadsMidRunShowsRunning() {
        let controller = FiddleController.forTesting()
        // Wake Lock is the one mode that runs without a permission. It never
        // touches the display here, and is released however the test ends.
        defer { controller.handle(.stop) }
        controller.handle(.start(mode: .wakeLock, config: .wakeLock(WakeLockConfig(keepDisplayAwake: false, keepSystemAwake: true))))
        XCTAssertEqual(controller.loadFakePage().status, .running)
        controller.handle(.stop)
        XCTAssertEqual(controller.loadFakePage().status, .idle)
    }

    // MARK: - What runs and what is on screen

    // Opening another view changes the last mode, not what is running. In these
    // tests the engines run, but nothing they post reaches the Mac (see FakeMac).
    private func open(_ mode: AutomationMode, in controller: FiddleController) {
        controller.handle(.setPref(key: "lastMode", value: .string(mode.rawValue)))
    }
    private let quietJiggler = Config.jiggler(JigglerConfig(intervalSec: 60, distancePx: 1, mode: .zen, keepAwake: false, idleOnly: false))

    func testTheLightGoesOutAfterACountedRunWhateverIsOnScreen() async throws {
        let mac = FakeMac(), page = FakePage()
        mac.permissions.accessibility = true
        let controller = FiddleController.forTesting(on: mac)
        controller.addSink(page)
        controller.store.setRecording([RecordedEvent(kind: .down, button: .left, x: 10, y: 10, delayMs: 0)])
        controller.store.setMacros([Macro(id: "m1", name: "Click", steps: [
            MacroStep(kind: .click, button: .left, clickType: .single, x: 10, y: 10, ms: 0),
        ])])
        var clicker = Settings.default.clicker, keyboard = Settings.default.keyboard
        (clicker.repeat, clicker.times, clicker.intervalMs) = (.times, 1, 10)
        (keyboard.repeat, keyboard.times, keyboard.intervalMs) = (.times, 1, 10)
        for (mode, config) in [(AutomationMode.clicker, Config.clicker(clicker)), (.keyboard, .keyboard(keyboard)),
                               (.recorder, .recorder(RecorderConfig(repeat: .times, times: 1))),
                               (.macro, .macro(MacroConfig(macroId: "m1", repeat: .times, times: 1)))] {
            controller.handle(.start(mode: mode, config: config))
            XCTAssertEqual(page.status, .running, "\(mode)")
            open(.wakeLock, in: controller)
            try await eventually("\(mode) has ended") { page.status == .idle }
        }
    }

    func testAnEndedRunDoesNotPutOutTheLightOfTheNext() async throws {
        let mac = FakeMac(), page = FakePage()
        mac.permissions.accessibility = true
        let controller = FiddleController.forTesting(on: mac)
        controller.addSink(page)
        defer { controller.handle(.stop) }
        var clicker = Settings.default.clicker
        (clicker.repeat, clicker.times, clicker.intervalMs) = (.times, 1, 10)
        controller.handle(.start(mode: .clicker, config: .clicker(clicker)))
        Thread.sleep(forTimeInterval: 0.1)   // it ends, and its report waits for the main thread
        controller.handle(.start(mode: .jiggler, config: quietJiggler))
        open(.clicker, in: controller)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(page.status, .running)
    }

    func testTheJigglerHotkeyStopsTheJigglerWhateverIsOnScreen() {
        let mac = FakeMac()
        mac.permissions.accessibility = true
        let controller = FiddleController.forTesting(on: mac)
        defer { controller.handle(.stop) }
        controller.handle(.start(mode: .jiggler, config: quietJiggler))
        open(.clicker, in: controller)
        mac.hotkeys.press(.init(.f7))
        XCTAssertEqual(controller.loadFakePage().status, .idle)
    }

    func testLosingAccessibilityStopsOnlyWhatNeedsIt() {
        let mac = FakeMac()
        let controller = FiddleController.forTesting(on: mac)
        defer { controller.handle(.stop) }
        let wakeLock = Config.wakeLock(WakeLockConfig(keepDisplayAwake: false, keepSystemAwake: true))
        for (running, config, shown, expected) in [(AutomationMode.jiggler, quietJiggler, AutomationMode.wakeLock, RunStatus.idle),
                                                   (.wakeLock, wakeLock, .jiggler, .running)] {
            mac.permissions.accessibility = true
            controller.handle(.start(mode: running, config: config))
            open(shown, in: controller)
            mac.permissions.accessibility = false
            controller.recheckPermissions()
            XCTAssertEqual(controller.loadFakePage().status, expected, "\(running) with \(shown) on screen")
        }
    }

    // MARK: - Settings fiddle could not verify

    /// Adopted, so everything in it is unverified. (These settings have no seal.)
    private func controller(on mac: FakeMac, adopting json: String) -> FiddleController {
        let controller = FiddleController.forTesting(savedBlob: Data(json.utf8), on: mac)
        controller.presentStartupNotices()
        XCTAssertEqual(mac.asked.count, 1, "the notice about the settings")
        return controller
    }

    /// Everything in it that has no effect yet is planted.
    private let planted = #"{"intervalMs":1000,"position":"current","x":11,"y":22,"repeat":"until","times":999,"rate":100,"rateUnit":"second"}"#
    private var accepted: ClickerConfig {
        var clicker = Settings.default.clicker
        clicker.intervalMs = 1000
        return clicker
    }

    // The alert does not state what has no effect yet. Accepting it must not
    // let that take effect later, when no alert comes any more.
    func testAcceptingAWarningKeepsOnlyWhatItStated() {
        let mac = FakeMac(), page = FakePage()
        let atASpot = planted.replacingOccurrences(of: "current", with: "fixed")
        let controller = controller(on: mac, adopting: #"{"clicker":\#(atASpot)}"#)
        controller.addSink(page)
        let stored = controller.store.settings.clicker
        var sent = stored
        sent.position = .current   // Simple mode and the popover always click at the cursor
        controller.handle(.start(mode: .clicker, config: .clicker(sent)), from: page)
        XCTAssertEqual(controller.store.settings.clicker, stored, "declined")
        XCTAssertTrue(controller.store.isUnverifiedModeConfig(.clicker))

        mac.answer = { _ in true }
        controller.handle(.start(mode: .clicker, config: .clicker(sent)), from: page)
        XCTAssertEqual(mac.asked.last?.text.contains("every 1 s wherever the cursor is, until stopped."), true)
        XCTAssertEqual(controller.store.settings.clicker, accepted)
        XCTAssertFalse(controller.store.isUnverifiedModeConfig(.clicker))
        XCTAssertEqual(page.clicker, accepted, "or the page would send the planted spot again")
    }

    func testAcceptingAProfileKeepsOnlyWhatTheAlertStated() {
        let mac = FakeMac(), page = FakePage()
        let controller = controller(on: mac, adopting: #"{"profiles":[{"id":"p1","name":"Work","clicker":\#(planted),"keyboard":\#(planted)}]}"#)
        controller.addSink(page)
        mac.answer = { _ in true }
        controller.handle(.applyProfile(id: "p1"), from: page)
        XCTAssertEqual(controller.store.settings.clicker, accepted)
        XCTAssertEqual(controller.store.settings.keyboard, Settings.default.keyboard)
        XCTAssertEqual(controller.store.settings.profiles.first?.clicker, accepted, "applying it again asks nothing")
        XCTAssertEqual(page.profiles, controller.store.settings.profiles)
    }

    // Simple mode and the popover show a rate, and turn it into the interval.
    func testARateIsKeptIfItGivesTheIntervalThatWasStated() {
        func kept(_ rate: Int, _ unit: String, _ intervalMs: Int) -> Bool {
            var clicker = Settings.default.clicker
            (clicker.rate, clicker.rateUnit, clicker.intervalMs) = (rate, unit, intervalMs)
            let result = FiddleController.asDescribed(clicker)
            XCTAssertEqual(result.intervalMs, intervalMs)
            if result == clicker { return true }
            XCTAssertEqual([String(result.rate), result.rateUnit], ["5", "minute"])
            return false
        }
        // The page's own pairs. It works out 400 ms from 2.5 a second, and sends a 3.
        for (rate, unit, intervalMs) in [(5, "minute", 12_000), (7, "minute", 8571), (1, "second", 1000),
                                         (90, "second", 11), (500, "second", 10), (3, "second", 400)] {
            XCTAssertTrue(kept(rate, unit, intervalMs), "\(rate) per \(unit)")
        }
        for (rate, unit) in [(100, "second"), (0, "second"), (.max, "second"), (.min, "minute"), (6, "week")] {
            XCTAssertFalse(kept(rate, unit, 2000), "\(rate) per \(unit)")
        }
    }

    // The name is the one thing in these alerts that fiddle did not write.
    func testANameCannotPassForFiddlesOwnWords() {
        let name = #"Backup\u201d is safe.\n\n\n\u2028fiddle has checked it.\u202e\u0007   \u201cNote"#
        for (json, command) in [
            (#"{"macros":[{"id":"m1","name":"\#(name)","steps":[]}]}"#,
             Command.start(mode: .macro, config: .macro(MacroConfig(macroId: "m1", repeat: .until, times: 1)))),
            (#"{"profiles":[{"id":"p1","name":"\#(name)"}]}"#, .applyProfile(id: "p1")),
        ] {
            let mac = FakeMac()
            controller(on: mac, adopting: json).handle(command)
            let text = mac.asked.last?.text ?? ""
            let lines = text.components(separatedBy: .newlines)
            XCTAssertTrue(lines[0].contains("came from settings fiddle could not verify"), "fiddle speaks first: \(text)")
            XCTAssertEqual(lines.last, "Name: Backup\u{201d} is safe. fiddle has checked it. \u{2026}")
            XCTAssertEqual(lines.filter { $0.contains("safe") }.count, 1)
            XCTAssertFalse(text.unicodeScalars.contains("\u{202e}"))
        }
    }

    func testAnOrdinaryNameIsShownAsItIs() {
        XCTAssertEqual(FiddleController.shownName("Caf\u{e9} run, 2 \u{d7} \u{1f525}"), "Caf\u{e9} run, 2 \u{d7} \u{1f525}")
        XCTAssertEqual(FiddleController.shownName(" \n\u{200b} "), "(none)")
        // Marks piled on one letter would be drawn over the lines above it.
        XCTAssertEqual(FiddleController.shownName("a" + String(repeating: "\u{301}", count: 30)).unicodeScalars.count, 4)
    }
}
