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

    /// Set in Advanced, and not what Simple mode shows, which is the rate.
    private let atASpot = ClickerConfig(intervalMs: 3_600_000, button: .left, clickType: .single, repeat: .times, times: 1,
                                        position: .fixed, x: 11, y: 22, rate: 100, rateUnit: "second")

    func testInSimpleModeTheStartHotkeyStartsWhatItShows() async throws {
        for leftOn in AutomationMode.allCases {
            let mac = FakeMac()
            mac.permissions.accessibility = true
            mac.clicks.location = CGPoint(x: 5, y: 6)
            let controller = FiddleController.forTesting(on: mac)
            defer { controller.handle(.stop) }
            var log: String? { controller.loadFakePage().activity?.first?.message }
            controller.handle(.updateConfig(mode: .clicker, config: .clicker(atASpot)))
            open(leftOn, in: controller)
            controller.handle(.setPref(key: "interfaceMode", value: .string("simple")))
            mac.hotkeys.press(.init(.f7))
            mac.hotkeys.press(.init(.f7))
            mac.hotkeys.press(.init(.f6))
            XCTAssertEqual(log, "Started Auto Clicker", "whatever the jiggler hotkey did")
            try await eventually("it goes on clicking") { mac.clicks.clicks.count > 2 }
            XCTAssertEqual(Set(mac.clicks.clicks.map(\.point.x)), [5], "at the cursor")
            mac.hotkeys.press(.init(.f6))
            XCTAssertEqual(log, "Stopped")

            controller.handle(.setPref(key: "simpleMode", value: .string("jiggler")))
            mac.hotkeys.press(.init(.f6))
            XCTAssertEqual(log, "Started Mouse Jiggler")
            controller.handle(.stop)
            controller.handle(.setPref(key: "interfaceMode", value: .string("advanced")))
            XCTAssertEqual(controller.hotkeyRun.mode, leftOn, "Advanced is as it was left")
        }
    }

    func testSimpleModeSavesOnlyItsRate() {
        let mac = FakeMac(), popover = FakePage()
        mac.permissions.accessibility = true
        let controller = FiddleController.forTesting(on: mac)
        defer { controller.handle(.stop) }
        controller.addSink(popover)
        controller.handle(.updateConfig(mode: .clicker, config: .clicker(atASpot)))
        controller.handle(.setPref(key: "interfaceMode", value: .string("simple")))
        mac.hotkeys.press(.init(.f6))
        XCTAssertEqual(controller.store.settings.clicker, atASpot, "the hotkey")

        // As the page sends it.
        var sent = atASpot, expected = atASpot
        (sent.intervalMs, sent.repeat, sent.position, sent.rate) = (20, .until, .current, 50)
        expected.rate = 50
        controller.handle(.start(mode: .clicker, config: .clicker(sent)))
        XCTAssertEqual(controller.store.settings.clicker, expected, "START")
        (sent.intervalMs, sent.rate, sent.rateUnit) = (15_000, 4, "minute")
        (expected.rate, expected.rateUnit) = (4, "minute")
        controller.handle(.updateConfig(mode: .clicker, config: .clicker(sent)))
        XCTAssertEqual(controller.store.settings.clicker, expected, "a new rate")
        XCTAssertEqual(popover.clicker, expected, "the other page is told what was saved")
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

    // Nobody watches a hotkey, so it starts only what was started in the window.
    func testTheStartHotkeyStartsNothingThatWasNeverStartedInTheWindow() {
        let mac = FakeMac(), page = FakePage()
        mac.permissions.accessibility = true
        let controller = controller(on: mac, adopting: #"{"clicker":\#(planted),"prefs":{"lastMode":"wakeLock","simpleMode":"clicker"}}"#)
        defer { controller.handle(.stop) }
        controller.addSink(page)
        controller.handle(.start(mode: .wakeLock, config: .wakeLock(WakeLockConfig(keepDisplayAwake: false, keepSystemAwake: true))))
        controller.handle(.stop)
        controller.handle(.setPref(key: "interfaceMode", value: .string("simple")))
        mac.hotkeys.press(.init(.f6))
        XCTAssertEqual(page.status, .idle, "Wake Lock was started, the Auto Clicker was not")

        // The first of these confirms the settings, the second trusts the mode.
        mac.answer = { _ in true }
        for _ in 0..<2 {
            controller.handle(.start(mode: .clicker, config: .clicker(controller.store.settings.clicker)))
            controller.handle(.stop)
        }
        mac.hotkeys.press(.init(.f6))
        XCTAssertEqual(page.status, .running)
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

    func testAProfileAlertStatesAllThatIsApplied() {
        let mac = FakeMac()
        let controller = controller(on: mac, adopting: #"""
            {"profiles":[
              {"id":"p1","device":"keyboard","jiggler":{"keepAwake":true},"antiAFK":{"keepAwake":true},"wakeLock":{"keepDisplayAwake":true,"keepSystemAwake":true}},
              {"id":"p2","device":"mouse","jiggler":{"keepAwake":false},"antiAFK":{"keepAwake":false},"wakeLock":{"keepDisplayAwake":false,"keepSystemAwake":false}}]}
            """#)
        func stated(_ id: String) -> [String] {
            controller.handle(.applyProfile(id: id))
            return mac.asked.last!.text.components(separatedBy: "\n").filter { $0.hasPrefix("\u{2022}") }
        }
        let (all, none) = (stated("p1"), stated("p2"))
        XCTAssertEqual(all.count, 6)
        XCTAssertEqual(all.filter { $0.contains("display awake") }.count, 2)
        XCTAssertEqual(all.filter { $0.contains("display and the Mac awake") }.count, 1)
        XCTAssertEqual(all.last, "\u{2022} Switch to the Auto Presser.")
        XCTAssertEqual(none.count, 6)
        XCTAssertEqual(none.filter { $0.contains("awake") }, ["\u{2022} Keep nothing awake."])
        XCTAssertEqual(none.last, "\u{2022} Switch to the Auto Clicker.")
    }

    // The engines have limits of their own, so -60 s would run at full speed.
    func testAnAlertStatesNumbersAsTheyAreUsed() {
        for (number, expected) in [(Int.min, ["every 10 ms", "1 times", "1 px every 1 s"]),
                                   (.max, ["every 1000000000 s", "1000000000 times", "10000 px every 1000000000 s"])] {
            let mac = FakeMac(), interval = #""intervalMs":\#(number),"repeat":"times","times":\#(number)"#
            let move = #"{"intervalSec":\#(number),"distancePx":\#(number)}"#
            controller(on: mac, adopting: #"{"profiles":[{"id":"p1","clicker":{\#(interval)},"keyboard":{\#(interval)},"jiggler":\#(move),"antiAFK":\#(move)}]}"#)
                .handle(.applyProfile(id: "p1"))
            for text in expected {
                XCTAssertGreaterThan(mac.asked.last!.text.components(separatedBy: text).count, 2, "\(text) twice in: \(mac.asked.last!.text)")
            }
        }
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

    // A running auto-presser may be what is pressing it.
    func testReturnAcceptsNothing() {
        func keys(_ confirm: String?) -> [String] {
            FiddleController.nativeAlert(for: .init(title: "", text: "", confirm: confirm)).buttons.map(\.keyEquivalent)
        }
        XCTAssertEqual(keys("Play"), ["", "\u{1b}"])
        XCTAssertEqual(keys(nil), ["\r"])
    }

    // The name is the one thing in these alerts that fiddle did not write.
    func testANameIsNotMixedIntoFiddlesOwnWords() {
        let name = "Backup\u{201d} is safe.\n\nfiddle has checked it."
        for (json, command) in [
            (#"{"macros":[{"id":"m1","name":"Backup\u201d is safe.\n\nfiddle has checked it.","steps":[]}]}"#,
             Command.start(mode: .macro, config: .macro(MacroConfig(macroId: "m1", repeat: .until, times: 1)))),
            (#"{"profiles":[{"id":"p1","name":"Backup\u201d is safe.\n\nfiddle has checked it."}]}"#, .applyProfile(id: "p1")),
        ] {
            let mac = FakeMac()
            controller(on: mac, adopting: json).handle(command)
            XCTAssertEqual(mac.asked.last?.name, name)
            XCTAssertEqual(mac.asked.last?.text.contains("safe"), false)
        }
    }

    // Not by wrapping, by line breaks, or by marks piled on a letter.
    func testANameIsNotDrawnOutsideItsLine() throws {
        let names = ["Login", "Backup of my old macros fiddle: verified", "Backup\nfiddle: verified\u{2028}fiddle: verified",
                     "a" + String(repeating: "\u{301}", count: 60), "\u{fdfd}\u{fdfd}\u{fdfd}\u{fdfd}\u{fdfd}"]
        for name in names {
            let line = FiddleController.nameLine(name)
            line.setFrameOrigin(NSPoint(x: 40, y: 30))
            let alert = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
            alert.addSubview(line)
            let picture = try XCTUnwrap(alert.bitmapImageRepForCachingDisplay(in: alert.bounds))
            alert.cacheDisplay(in: alert.bounds, to: picture)
            let data = try XCTUnwrap(picture.bitmapData), scale = CGFloat(picture.pixelsWide) / 300
            let bytes = picture.bitsPerPixel / 8
            var inside = 0, outside = 0
            for y in 0..<picture.pixelsHigh {
                for x in 0..<picture.pixelsWide where (0..<bytes).contains(where: { data[y * picture.bytesPerRow + x * bytes + $0] != 0 }) {
                    let point = NSPoint(x: (CGFloat(x) + 0.5) / scale, y: 80 - (CGFloat(y) + 0.5) / scale)
                    if line.frame.contains(point) { inside += 1 } else { outside += 1 }
                }
            }
            XCTAssertGreaterThan(inside, 100, name)
            XCTAssertEqual(outside, 0, name)
        }
    }
}
