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
}
