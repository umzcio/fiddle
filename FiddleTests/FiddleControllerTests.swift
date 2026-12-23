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

    // MARK: - Settings fiddle could not verify

    /// Adopted, so everything in it is unverified. (These settings have no seal.)
    private func controller(on mac: FakeMac, adopting json: String) -> FiddleController {
        let controller = FiddleController.forTesting(savedBlob: Data(json.utf8), on: mac)
        controller.presentStartupNotices()
        XCTAssertEqual(mac.asked.count, 1, "the notice about the settings")
        return controller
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
