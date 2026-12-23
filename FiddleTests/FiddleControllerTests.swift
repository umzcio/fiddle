import XCTest
@testable import Fiddle

/// What a page is told when it loads. Pages are unloaded soon after their
/// window closes, so whatever the user would miss has to be replayed here.
@MainActor
final class FiddleControllerTests: XCTestCase {

    private final class Page: EngineEventSink {
        private(set) var events: [Event] = []
        func emit(_ event: Event) { events.append(event) }

        var activity: [ActivityEntry]? {
            events.compactMap { if case .activity(let list) = $0 { return list } else { return nil } }.last
        }
        var macroPlayer: MacroConfig? {
            events.compactMap { if case .config(_, .macro(let macro)) = $0 { return macro } else { return nil } }.last
        }
        var status: RunStatus? {
            events.compactMap { if case .status(let status) = $0 { return status } else { return nil } }.last
        }
        var errors: [String] {
            events.compactMap { if case .error(let message) = $0 { return message } else { return nil } }
        }
    }

    /// Controllers observe the hotkey bindings for the life of the process, as
    /// the app's own does, so the ones made here are never let go.
    private static var keptAlive: [FiddleController] = []

    private func makeController(savedBlob: Data? = nil) -> FiddleController {
        let suite = "FiddleControllerTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        if let savedBlob { defaults.set(savedBlob, forKey: "fiddle.settings.v1") }
        let controller = FiddleController(store: SettingsStore(defaults: defaults, keys: EphemeralSettingsKey(), isScratch: true))
        defaults.removePersistentDomain(forName: suite)
        Self.keptAlive.append(controller)
        return controller
    }

    private func load(_ controller: FiddleController) -> Page {
        let page = Page()
        controller.handle(.ready, from: page)
        return page
    }

    func testAPageGetsTheActivityFromBeforeItLoaded() {
        let controller = makeController()
        controller.handle(.applyProfile(id: "missing"))   // logs an error with no page open
        let activity = load(controller).activity
        XCTAssertEqual(activity?.map(\.message), ["That profile was not found."])
        XCTAssertEqual(activity?.map(\.level), ["error"])
    }

    func testClearedActivityDoesNotComeBack() {
        let controller = makeController()
        controller.handle(.applyProfile(id: "missing"))
        controller.handle(.clearActivity)
        XCTAssertEqual(load(controller).activity, [])
    }

    func testStartupNoticesAreInTheLogOnceHoweverManyPagesLoad() {
        let controller = makeController(savedBlob: Data("not settings".utf8))
        XCTAssertFalse(controller.startupNotices.isEmpty)
        _ = load(controller)
        let second = load(controller)
        XCTAssertEqual(second.activity?.map(\.message), controller.startupNotices.reversed())
        XCTAssertTrue(second.errors.isEmpty, "a notice must not be logged again by every load")
    }

    func testMacroPlayerChoicesSurviveAReload() {
        let controller = makeController()
        XCTAssertNil(load(controller).macroPlayer)

        let other = Page()
        controller.addSink(other)
        let chosen = MacroConfig(macroId: "m2", repeat: .times, times: 7)
        controller.handle(.updateConfig(mode: .macro, config: .macro(chosen)))
        XCTAssertEqual(load(controller).macroPlayer, chosen)
        XCTAssertNil(other.macroPlayer, "the other surface has its own macro buttons")
    }

    func testAPageThatLoadsMidRunShowsRunning() {
        let controller = makeController()
        // Wake Lock needs no permission, so this never prompts.
        controller.handle(.start(mode: .wakeLock, config: .wakeLock(WakeLockConfig(keepDisplayAwake: true, keepSystemAwake: false))))
        XCTAssertEqual(load(controller).status, .running)
        controller.handle(.stop)
        XCTAssertEqual(load(controller).status, .idle)
    }

    private final class Host: BridgeHost {
        let ready: XCTestExpectation
        init(ready: XCTestExpectation) { self.ready = ready }
        func performWindowAction(_ action: WindowAction) {}
        func pageIsReady() { ready.fulfill() }
    }

    func testARetiredPageSendsItsPendingEditAndIsFreed() async throws {
        let controller = makeController()
        let host = Host(ready: expectation(description: "page loaded"))
        var bridge: FiddleBridge? = FiddleBridge(host: host)
        bridge?.controller = controller
        await fulfillment(of: [host.ready], timeout: 20)

        // Still inside the page's 250 ms save delay when it is let go.
        _ = try await bridge?.webView.evaluateJavaScript("""
            document.querySelector('[data-cat="jiggler"]').click();
            var field = document.getElementById('js');
            field.value = '77';
            field.dispatchEvent(new Event('input'));
            true
            """)
        XCTAssertNotEqual(controller.store.settings.jiggler.intervalSec, 77)
        weak var retired = bridge
        weak var webView = bridge?.webView
        bridge?.retire()
        bridge = nil

        for _ in 0..<100 where retired != nil || webView != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(retired)
        XCTAssertNil(webView, "a page that is kept alive keeps its processes too")
        XCTAssertEqual(controller.store.settings.jiggler.intervalSec, 77)
    }

    func testTheMainWindowLoadsNoPageUntilItIsShown() {
        let window = MainWindowController(controller: makeController())
        XCTAssertNil(window.bridge)
    }
}
