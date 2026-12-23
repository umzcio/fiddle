import WebKit
import XCTest
@testable import Fiddle

/// Real pages, on their own and in the window and the popover: when they are
/// loaded and let go, what happens to one that fails, and what using them does.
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

    // MARK: - Using it

    private func openPage(_ controller: FiddleController) async throws -> FiddleBridge {
        let bridge = FiddleBridge(host: host)
        bridge.controller = controller
        controller.addSink(bridge)
        try await eventually("the page is ready") { host.ready == 1 }
        return bridge
    }

    /// Answer the page's question as a user does: type, then press Return.
    private func answer(_ name: String, in bridge: FiddleBridge) async throws {
        _ = try await bridge.webView.evaluateJavaScript("""
            document.execCommand('insertText', false, '\(name)');
            document.activeElement.form?.requestSubmit(); true
            """)
    }

    func testSavingAProfileAsksForItsName() async throws {
        let controller = FiddleController.forTesting()
        let bridge = try await openPage(controller)
        let suggestion = try await bridge.webView.evaluateJavaScript("""
            document.querySelector('.miniorb.save').click();
            document.activeElement.value ?? 'nothing was asked'
            """) as? String
        XCTAssertEqual(suggestion, "Profile 1")
        try await answer("Work", in: bridge)
        try await eventually("typing replaced the suggestion, and it is saved") {
            controller.store.settings.profiles.map(\.name) == ["Work"]
        }
    }

    func testANameLeftBlankIsTheSuggestedOne() async throws {
        let controller = FiddleController.forTesting()
        let bridge = try await openPage(controller)
        _ = try await bridge.webView.evaluateJavaScript("document.querySelector('.miniorb.save').click(); true")
        try await answer("  ", in: bridge)
        try await eventually("it is saved") { controller.store.settings.profiles.map(\.name) == ["Profile 1"] }
    }

    func testCancelingANameSavesNothing() async throws {
        let bridge = try await openPage(.forTesting())
        let saved = try await bridge.webView.evaluateJavaScript("""
            document.querySelector('.miniorb.save').click();
            document.getElementById('nameCancel').click();
            const open = document.getElementById('nameDialog').open;
            open ? 'still asking' : state.profiles.length
            """) as? Int
        XCTAssertEqual(saved, 0)
    }

    func testRenamingAMacro() async throws {
        let controller = FiddleController.forTesting()
        let bridge = try await openPage(controller)
        _ = try await bridge.webView.evaluateJavaScript("""
            document.querySelector('.app[data-cat="sequencer"]').click();
            document.getElementById('macroNew').click();
            document.getElementById('macroRen').click(); true
            """)
        // Which sends the page a new list, while it is asking.
        try await eventually("the new macro is saved") { controller.store.settings.macros.map(\.name) == ["Macro 1"] }
        try await answer("Login", in: bridge)
        try await eventually("it is renamed") { controller.store.settings.macros.map(\.name) == ["Login"] }
    }

    func testAKeyBeingChosenIsNotTakenFromTheName() async throws {
        let bridge = try await openPage(.forTesting())
        for view in ["hotkeys", "clicker"] {
            let typed = try await bridge.webView.evaluateJavaScript("""
                state.device = 'keyboard';
                document.querySelector('[data-cat="\(view)"]').click();
                document.querySelector('#content .keycap').click();
                document.querySelector('.miniorb.save').click();
                var key = new KeyboardEvent('keydown', { code: 'KeyW', bubbles: true, cancelable: true });
                var reached = document.activeElement.dispatchEvent(key);
                document.getElementById('nameCancel').click();
                reached
                """) as? Bool
            XCTAssertEqual(typed, true, "\(view) took the first letter")
        }
    }

    /// The gaps, in points, below the popover's flame and its Quit button, with
    /// this many profiles and macros to list above them.
    private func roomInPopover(listing count: Int) async throws -> [Double] {
        let bridge = FiddleBridge(host: host, surface: "menubar")
        bridge.webView.frame = PopoverController(controller: .forTesting(), app: nil).view.frame
        let ready = host.ready
        try await eventually("the page is ready") { host.ready == ready + 1 }
        let gaps = try await bridge.webView.evaluateJavaScript("""
            needsAccessibility = false;
            state.profiles = state.macros = Array.from({length: \(count)}, (_, i) => ({id: 'x' + i, name: 'Profile ' + i}));
            viewMenubar(); applyBanner();
            const bottom = id => document.getElementById(id).getBoundingClientRect().bottom;
            [document.querySelector('.stage').getBoundingClientRect().bottom - bottom('startBtn'),
             document.querySelector('.dock').getBoundingClientRect().top - bottom('mQuit')]
            """) as? [Double]
        return try XCTUnwrap(gaps)
    }

    func testThePopoverKeepsItsFlameHoweverMuchItLists() async throws {
        let one = try await roomInPopover(listing: 1)
        XCTAssertGreaterThanOrEqual(one[0], 0, "the flame is cut off")
        XCTAssertGreaterThanOrEqual(one[1], 0, "a list this short needs no scrolling")
        let many = try await roomInPopover(listing: 12)
        XCTAssertGreaterThanOrEqual(many[0], 0, "the flame is cut off")
    }

    /// What the page sends about recordings, and does not deliver: recording
    /// asks macOS for a permission.
    private func recordingCommands(after clicks: String, in bridge: FiddleBridge) async throws -> String? {
        try await bridge.webView.evaluateJavaScript("""
            var sent = [];
            window.webkit.messageHandlers.fiddle.postMessage = m => sent.push(m.type);
            document.querySelector('.app[data-cat="recorder"]').click();
            \(clicks)
            window.fiddleFlush();   // whatever is still waiting
            sent.filter(type => /record/i.test(type)).join(', ')
            """) as? String
    }
    private let oneClick = [RecordedEvent(kind: .down, button: .left, x: 1, y: 1, delayMs: 0)]

    func testRecordingAfterAClearDoesNotLeaveTheClearForLater() async throws {
        let controller = FiddleController.forTesting()
        controller.store.setRecording(oneClick)
        let bridge = try await openPage(controller)
        let sent = try await recordingCommands(after: """
            document.getElementById('recClear').click();
            document.getElementById('recBtn').click();
            """, in: bridge)
        XCTAssertEqual(sent, "clearRecording, recordStart", "a later clear would take the new recording with it")
    }

    func testARecordingUnderWayCannotBeCleared() async throws {
        let bridge = try await openPage(.forTesting())
        bridge.emit(.recording(active: true, steps: RecordedSequence.displaySteps(oneClick)))
        let sent = try await recordingCommands(after: "document.getElementById('recClear').click();", in: bridge)
        XCTAssertEqual(sent, "")
    }

    private let groups = "[...document.querySelectorAll('#content h4')].map(h => h.textContent).join(', ')"

    func testAWindowInSimpleModeOpensInIt() async throws {
        let controller = FiddleController.forTesting()
        controller.handle(.setPref(key: "interfaceMode", value: .string("simple")))
        controller.handle(.setPref(key: "lastMode", value: .string("recorder")))
        let bridge = try await openPage(controller)
        let shown = try await bridge.webView.evaluateJavaScript(groups) as? String
        XCTAssertEqual(shown, "Mode, Click Rate, Run")
    }

    func testSimpleModeShowsAChangeMadeInThePopover() async throws {
        let controller = FiddleController.forTesting()
        let bridge = try await openPage(controller)
        _ = try await bridge.webView.evaluateJavaScript("selectCat('clicker'); setMode('simple'); true")
        var clicker = controller.store.settings.clicker
        clicker.rate = 7
        controller.handle(.updateConfig(mode: .clicker, config: .clicker(clicker)), from: FakePage())
        let shown = try await bridge.webView.evaluateJavaScript("\(groups) + ': ' + document.getElementById('sc-rate')?.value") as? String
        XCTAssertEqual(shown, "Mode, Click Rate, Run: 7")
        let advanced = try await bridge.webView.evaluateJavaScript("setMode('advanced'); \(groups)") as? String
        XCTAssertEqual(advanced, "Click Interval, Click Options, Click Repeat, Cursor Position", "the view from before comes back")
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
