import WebKit
import XCTest
@testable import Fiddle

/// Real pages, on their own and in the window and the popover: when they are
/// loaded and let go, and what happens to one that fails.
@MainActor
final class PageLoadingTests: XCTestCase {

    private final class Host: BridgeHost {
        private(set) var ready = 0
        private(set) var failures = 0
        func performWindowAction(_ action: WindowAction) {}
        func pageIsReady() { ready += 1 }
        func pageFailed() { failures += 1 }
    }
    private let host = Host()

    /// Wait without blocking the main thread, which the page needs too.
    private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                            _ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    // MARK: - A page that fails

    func testAMissingPageIsReported() async throws {
        let bridge = FiddleBridge(host: host, index: URL(fileURLWithPath: "/nowhere/web/index.html"))
        try await eventually("the host is told") { host.failures == 1 }
        withExtendedLifetime(bridge) {}
    }

    func testAPageThatNeverAnswersIsReported() async throws {
        let blank = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).html")
        try Data("<!doctype html>".utf8).write(to: blank)
        defer { try? FileManager.default.removeItem(at: blank) }
        let bridge = FiddleBridge(host: host, index: blank, loadTimeout: 1)
        try await eventually("the host is told") { host.failures == 1 }
        XCTAssertEqual(host.ready, 0)
        withExtendedLifetime(bridge) {}
    }

    func testAPageWhoseProcessDiesIsLoadedAgainButNotForever() async throws {
        let bridge = FiddleBridge(host: host)
        try await eventually("the page is ready") { host.ready == 1 }
        killProcess(of: bridge)
        try await eventually("it is ready again") { host.ready == 2 }
        XCTAssertEqual(host.failures, 0)
        killProcess(of: bridge)
        try await eventually("dying again so soon is a failure") { host.failures == 1 }
        XCTAssertEqual(host.ready, 2)
    }

    private func killProcess(of bridge: FiddleBridge) {
        let pid = bridge.webView.value(forKey: "_webProcessIdentifier") as? pid_t ?? 0
        guard pid > 0 else { return XCTFail("the page has no process") }
        kill(pid, SIGKILL)
    }

    func testAWindowWhosePageFailedStartsOverWhenShownAgain() async throws {
        let window = MainWindowController(controller: .forTesting())
        defer { window.window.orderOut(nil) }
        window.show()
        window.pageFailed()   // while the window is still waiting for its page
        XCTAssertNil(window.bridge)
        window.show()
        try await eventually("the window opens") { window.window.isVisible }

        window.pageFailed()   // while the window is up
        XCTAssertNil(window.bridge)
        XCTAssertFalse(window.window.isVisible, "an empty window has no close button")
        window.show()
        try await eventually("the window opens again") { window.window.isVisible }
    }

    // MARK: - Letting go

    func testTheMainWindowLoadsNoPageUntilItIsShown() {
        XCTAssertNil(MainWindowController(controller: .forTesting()).bridge)
    }

    func testClosingTheWindowUnloadsItsPage() async throws {
        PageLifecycle.unloadDelay = 0.1
        defer { PageLifecycle.unloadDelay = 30 }
        let window = MainWindowController(controller: .forTesting())
        let ways: [(name: String, close: () -> Void)] = [
            ("its own close button", { window.performWindowAction(.close) }),
            ("another app", { window.window.performClose(nil) }),
        ]
        for way in ways {
            window.show()
            try await eventually("the window opens") { window.window.isVisible }
            XCTAssertTrue(window.window.firstResponder === window.bridge?.webView, "typing must reach a reloaded page too")
            way.close()
            try await eventually("closed by \(way.name), the page goes") { window.bridge == nil }
        }
    }

    func testThePopoverHasAPageOnlyWhileInUseAndShowsItOnceItIsReady() async throws {
        PageLifecycle.unloadDelay = 0.1
        defer { PageLifecycle.unloadDelay = 30 }
        let popover = PopoverController(controller: .forTesting(), app: nil)
        let panel = NSPanel(contentRect: popover.view.frame, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .popUpMenu   // a covered page does not draw
        panel.contentView?.addSubview(popover.view)
        XCTAssertNil(popover.bridge)
        panel.makeKeyAndOrderFront(nil)
        try await eventually("the page loads") { popover.bridge != nil }
        XCTAssertEqual(popover.bridge?.webView.alphaValue, 0, "the default skin must not be seen while it loads")
        try await eventually("the page is shown") { popover.bridge?.webView.alphaValue == 1 }
        panel.orderOut(nil)
        try await eventually("the page goes") { popover.bridge == nil }
    }

    func testARetiredPageSendsWhatItWasHoldingBackAndIsFreed() async throws {
        let controller = FiddleController.forTesting()
        controller.store.setRecording([RecordedEvent(kind: .down, button: .left, x: 1, y: 1, delayMs: 0)])
        var bridge: FiddleBridge? = FiddleBridge(host: host)
        bridge?.controller = controller
        try await eventually("the page is ready") { host.ready == 1 }

        // The page holds edits back for 250 ms, and a cleared recording for as
        // long as Undo is offered.
        _ = try await bridge?.webView.evaluateJavaScript("""
            document.querySelector('.app[data-cat="recorder"]').click();
            document.getElementById('recClear').click();
            document.querySelector('.app[data-cat="sequencer"]').click();
            document.getElementById('macroNew').click();
            document.querySelector('.app[data-cat="jiggler"]').click();
            var field = document.getElementById('js');
            field.value = '77';
            field.dispatchEvent(new Event('input'));
            true
            """)
        XCTAssertNotEqual(controller.store.settings.jiggler.intervalSec, 77)
        XCTAssertFalse(controller.store.settings.recording.isEmpty)
        weak var retired = bridge
        weak var webView = bridge?.webView
        bridge?.retire()
        bridge = nil

        try await eventually("a page that is kept alive keeps its processes too") { retired == nil && webView == nil }
        XCTAssertEqual(controller.store.settings.jiggler.intervalSec, 77)
        XCTAssertEqual(controller.store.settings.macros.count, 1)
        XCTAssertTrue(controller.store.settings.recording.isEmpty)
    }

    // MARK: - Messages

    func testACommandFiddleCannotReadIsInTheActivityLog() async throws {
        let controller = FiddleController.forTesting()
        let bridge = FiddleBridge(host: host)
        bridge.controller = controller
        try await eventually("the page is ready") { host.ready == 1 }
        _ = try await bridge.webView.evaluateJavaScript("window.webkit.messageHandlers.fiddle.postMessage({type:'nonsense'}); true")
        try await eventually("it is logged") {
            controller.loadFakePage().activity?.first?.message == "Bad command from UI"
        }
    }
}
