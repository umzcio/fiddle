import Carbon.HIToolbox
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

    private func openPage(_ controller: FiddleController, surface: String? = nil) async throws -> FiddleBridge {
        let ready = host.ready
        let bridge = FiddleBridge(host: host, surface: surface)
        bridge.controller = controller
        controller.addSink(bridge)
        try await eventually("the page is ready") { host.ready == ready + 1 }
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

    /// Real key presses are tried in a running copy: WebKit ignores these except
    /// for what the page itself does with them.
    private let press = """
        var press = (on, key, repeat) => on.dispatchEvent(
            new KeyboardEvent('keydown', { key, repeat, bubbles: true, cancelable: true }));
        var orb = document.querySelector('.miniorb.save'), dialog = document.getElementById('nameDialog');
        var field = document.getElementById('nameField');

        """

    func testAReturnHeldDownNeitherAsksNorAnswers() async throws {
        let bridge = try await openPage(.forTesting())
        let wrong = try await bridge.webView.evaluateJavaScript(press + """
            var wrong = [];
            press(orb, 'Enter', true);
            if (dialog.open) wrong.push('it asked');
            press(orb, 'Enter', false);
            if (!dialog.open) wrong.push('a new press did not ask');
            if (press(field, 'Enter', true)) wrong.push('it answered');
            if (!press(field, 'Enter', false)) wrong.push('a new press did not answer');
            wrong.join(', ')
            """) as? String
        XCTAssertEqual(wrong, "")
    }

    func testAClickDoesNotLeaveTheKeyboardOnTheSaveOrb() async throws {
        let bridge = try await openPage(.forTesting())
        let focuses = try await bridge.webView.evaluateJavaScript("""
            document.querySelector('.miniorb.save').dispatchEvent(
                new MouseEvent('mousedown', { bubbles: true, cancelable: true }))
            """) as? Bool
        XCTAssertEqual(focuses, false, "the next Return would save another profile")
    }

    func testEscapeClosesTheQuestionWithoutAnAlertSound() async throws {
        let bridge = try await openPage(.forTesting())
        let result = try await bridge.webView.evaluateJavaScript(press + """
            orb.click();
            var unused = press(field, 'Escape', false);   // macOS plays the sound for a key nobody used
            [dialog.open, unused]
            """) as? [Bool]
        XCTAssertEqual(result, [false, false])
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

    func testUndoingADeletionAfterMakingANewOneKeepsBoth() async throws {
        let controller = FiddleController.forTesting()
        controller.store.setMacros([1, 2].map { Macro(id: "m\($0)", name: "Macro \($0)", steps: []) })
        controller.store.setProfiles([1, 2].map { .forTesting(id: "p\($0)", name: "Profile \($0)") })
        let bridge = try await openPage(controller)
        let macros = try await bridge.webView.evaluateJavaScript("""
            document.querySelector('.app[data-cat="sequencer"]').click();
            selectMacro('m2');
            document.getElementById('macroDel').click();
            document.getElementById('macroNew').click();
            document.getElementById('undoBtn').click();
            state.macros.map(m => m.id + ' ' + m.name).join(', ')
            """) as? String
        XCTAssertEqual(macros, "m1 Macro 1, m2 Macro 2, m3 Macro 3")

        let profiles = try await bridge.webView.evaluateJavaScript("""
            document.querySelector('.app[data-cat="profiles"]').click();
            document.querySelector('[data-delp="p2"]').click();
            document.getElementById('profSave').click();
            document.getElementById('nameField').form.requestSubmit();
            document.getElementById('undoBtn').click();
            state.profiles.map(p => p.id + ' ' + p.name).join(', ')
            """) as? String
        XCTAssertEqual(profiles, "p1 Profile 1, p2 Profile 2, p3 Profile 3")
    }

    // Another program can store any plain token as an id, also one that is not a
    // number, or too large a one to count on from. And it can store numbers that
    // the page, where they are all doubles, would not send back whole.
    func testWhatIsMadeNextIsSavedWhateverIsStored() async throws {
        let ids = ["1e300", "9007199254740993", "Infinity", "999999999", "1000000000"]
        let huge = ["intervalMs", "times", "x", "y", "rate", "intervalSec", "distancePx", "ms"].map { "\"\($0)\":\(Int.max)" }.joined(separator: ",")
        let macros = ids.map { #"{"id":"m\#($0)","steps":[{\#(huge)}]}"# }
        let profiles = ids.map { #"{"id":"p\#($0)","clicker":{\#(huge)},"keyboard":{\#(huge)},"jiggler":{\#(huge)},"antiAFK":{\#(huge)}}"# }
        let controller = FiddleController.forTesting(savedBlob: Data("{\"macros\":[\(macros.joined(separator: ","))],\"profiles\":[\(profiles.joined(separator: ","))]}".utf8))
        let bridge = try await openPage(controller)
        _ = try await bridge.webView.evaluateJavaScript("""
            document.querySelector('.app[data-cat="sequencer"]').click();
            for (let i = 0; i < 2; i++) document.getElementById('macroNew').click();
            flushSaveMacros();
            for (let i = 0; i < 2; i++) {
                document.querySelector('.miniorb.save').click();
                document.getElementById('nameField').form.requestSubmit();
            }
            true
            """)
        try await eventually("all of it is saved") {
            controller.store.settings.macros.count == 7 && controller.store.settings.profiles.count == 7
        }
        XCTAssertEqual(Set(controller.store.settings.macros.map(\.id)).count, 7)
        XCTAssertEqual(Set(controller.store.settings.profiles.map(\.id)).count, 7)
    }

    // Edits are sent a moment after they are made.
    func testStartPlaysTheStepsOnScreen() async throws {
        let controller = FiddleController.forTesting()
        controller.store.setMacros([Macro(id: "m1", name: "Login", steps: [1, 2].map {
            MacroStep(kind: .click, button: .left, clickType: .single, x: $0, y: $0, ms: 0)
        })])
        let bridge = try await openPage(controller)
        let sent = try await bridge.webView.evaluateJavaScript("""
            var sent = [];
            window.webkit.messageHandlers.fiddle.postMessage = m => sent.push(m);
            document.querySelector('.app[data-cat="sequencer"]').click();
            document.querySelector('[data-del="1"]').click();
            document.getElementById('startBtn').click();
            sent.filter(m => m.type === 'saveMacros' || m.type === 'start').map(m => m.macros ? m.macros[0].steps.length : m.mode).join()
            """) as? String
        XCTAssertEqual(sent, "1,macro")
    }

    func testTheMacroPlayerStartsTheMacroItShows() async throws {
        let bridge = try await openPage(.forTesting())
        let result = try await bridge.webView.evaluateJavaScript("""
            selectCat('macro');
            fiddleEvent({ type: 'macros', list: [{ id: 'm1', name: 'First', steps: [] }, { id: '', name: 'Second', steps: [] }] });
            document.getElementById('mpSel').value = '';
            document.getElementById('mpSel').onchange();
            var starts = currentConfig('macro').macroId;
            [document.getElementById('mpSel').selectedOptions[0].textContent, state.macros.find(m => m.id === starts).name]
            """) as? [String]
        XCTAssertEqual(result, ["Second", "Second"])
    }

    // START sends what is on screen. The hotkey goes by what is stored, also
    // when there is no page.
    func testTheStartHotkeyStartsWhatStartWould() async throws {
        let controller = FiddleController.forTesting()
        controller.store.setClicker(ClickerConfig(intervalMs: 2000, button: .right, clickType: .double, repeat: .times, times: 3,
                                                  position: .fixed, x: 11, y: 22, rate: 7, rateUnit: "minute"))
        controller.store.setRecorder(RecorderConfig(repeat: .times, times: 4))
        let bridge = try await openPage(controller)
        _ = try await bridge.webView.evaluateJavaScript("""
            var handler = window.webkit.messageHandlers.fiddle, post = handler.postMessage.bind(handler), started;
            handler.postMessage = m => { if (m.type === 'start') started = m; else post(m); };
            function click(what) { document.querySelector(what).click(); }
            function enter(id, value) {
                var field = document.getElementById(id);
                field.value = value;
                field.dispatchEvent(new Event(field.tagName === 'SELECT' ? 'change' : 'input'));
            }
            true
            """)
        func after(_ step: String) async throws -> (mode: AutomationMode, config: Config) {
            let sent = try await bridge.webView.evaluateJavaScript("\(step); click('#startBtn'); started")
            guard case .start(let mode, let config) = try Bridge.decodeCommand(from: sent as Any) else { throw CancellationError() }
            try await eventually("the hotkey starts \(config) after \(step)") { controller.hotkeyRun == (mode, config) }
            return (mode, config)
        }
        let simple = "click('#modeToggle [data-v=simple]')", advanced = "click('#modeToggle [data-v=advanced]')"
        var clicker = controller.store.settings.clicker
        func byRate(_ intervalMs: Int) -> Config {
            var clicker = clicker
            (clicker.intervalMs, clicker.repeat, clicker.position) = (intervalMs, .until, .current)
            return .clicker(clicker)
        }

        var run = try await after("click('.app[data-cat=recorder]')")
        XCTAssertEqual(run.mode, .recorder)
        run = try await after(simple)
        XCTAssertEqual(run.config, byRate(8571))
        run = try await after("click('#simpleTab [data-v=jiggle]')")
        XCTAssertEqual(run.mode, .jiggler)
        run = try await after(advanced)
        XCTAssertEqual(run.mode, .recorder, "the view from before")
        run = try await after("click('.app[data-cat=clicker]')")
        XCTAssertEqual(run.config, .clicker(clicker), "as it was set here")
        run = try await after("enter('iv-s', '5'); \(simple)")
        XCTAssertEqual(run.mode, .jiggler, "the tab from before")
        run = try await after("click('#simpleTab [data-v=click]'); enter('sc-unit', 'second'); enter('sc-rate', '4')")
        (clicker.rate, clicker.rateUnit) = (4, "second")
        XCTAssertEqual(run.config, byRate(250))
        run = try await after(advanced)
        clicker.intervalMs = 5000
        XCTAssertEqual(run.config, .clicker(clicker), "an edit made just before leaving is kept too")
    }

    func testSimpleModeLeavesAdvancedOnTheModeItWasLeftOn() async throws {
        let mac = FakeMac()
        mac.permissions.accessibility = true
        let controller = FiddleController.forTesting(on: mac)
        defer { controller.handle(.stop) }
        let bridge = try await openPage(controller)
        func click(_ all: String...) async throws {
            for one in all { _ = try await bridge.webView.evaluateJavaScript("document.querySelector('\(one)').click(); true") }
        }
        try await click(".app[data-cat=clicker]", "#deviceMenu li[data-value=keyboard]", ".cat[data-cat=home]")
        try await eventually("it is the Auto Presser") { controller.hotkeyRun.mode == .keyboard }
        try await click("#modeToggle [data-v=simple]", "#simpleTab [data-v=jiggle]", "#simpleTab [data-v=click]", "#startBtn")
        try await eventually("it runs") { controller.loadFakePage().status == .running }
        controller.handle(.stop)
        try await click("#modeToggle [data-v=advanced]")
        _ = try await bridge.webView.evaluateJavaScript("send({type:'setPref', key:'skin', value:'cobalt'}); true")
        try await eventually("all of it has arrived") { controller.store.settings.prefs.skin == "cobalt" }
        XCTAssertEqual(controller.hotkeyRun.mode, .keyboard)
    }

    func testSimpleModesTabIsTheSameInThePopover() async throws {
        let controller = FiddleController.forTesting()
        controller.handle(.setPref(key: "interfaceMode", value: .string("simple")))
        let window = try await openPage(controller)
        let popover = try await openPage(controller, surface: "menubar")
        _ = try await popover.webView.evaluateJavaScript("viewMenubar(); document.querySelector('#mTab [data-v=jiggle]').click(); true")
        try await eventually("the hotkey goes by it") { controller.hotkeyRun.mode == .jiggler }
        let shown = try await window.webView.evaluateJavaScript("document.querySelector('#simpleTab .on').dataset.v") as? String
        XCTAssertEqual(shown, "jiggle", "so does the window")
        _ = try await window.webView.evaluateJavaScript("document.querySelector('#simpleTab [data-v=click]').click(); true")
        try await eventually("and by the window's") { controller.hotkeyRun.mode == .clicker }
        let next = try await popover.webView.evaluateJavaScript("viewMenubar(); document.querySelector('#mTab .on').dataset.v") as? String
        XCTAssertEqual(next, "click", "so does the popover")
    }

    // Whoever uses only the popover may never leave Advanced mode, the default.
    func testInAdvancedModeThePopoversTabIsTheLastMode() async throws {
        let controller = FiddleController.forTesting()
        controller.handle(.setPref(key: "lastMode", value: .string("jiggler")))
        let popover = try await openPage(controller, surface: "menubar")
        let shown = try await popover.webView.evaluateJavaScript("viewMenubar(); document.querySelector('#mTab .on').dataset.v") as? String
        XCTAssertEqual(shown, "jiggle")
        _ = try await popover.webView.evaluateJavaScript("document.querySelector('#mTab [data-v=click]').click(); true")
        try await eventually("the hotkey goes by the tab") { controller.hotkeyRun.mode == .clicker }
    }

    // MARK: - The key to press

    /// A key going down on a keyboard, sent to the page alone.
    private func pressKey(_ keyCode: Int, in bridge: FiddleBridge) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                           isARepeat: false, keyCode: UInt16(keyCode)) else { return XCTFail("no event") }
        bridge.webView.keyDown(with: event)
    }

    func testChoosingEnterPressesEnter() async throws {
        let mac = FakeMac()
        mac.permissions.accessibility = true
        let controller = FiddleController.forTesting(on: mac)
        defer { controller.handle(.stop) }
        controller.store.setPref("device", .string("keyboard"))
        controller.store.setKeyboard(KeyboardConfig(combo: "Space", intervalMs: 10, repeat: .times, times: 1))
        let bridge = try await openPage(controller)
        _ = try await bridge.webView.evaluateJavaScript("selectCat('clicker', true); document.getElementById('kKey').click(); true")
        pressKey(kVK_Return, in: bridge)
        try await eventually("a chosen key is saved") { controller.store.settings.keyboard.combo != "Space" }
        let shown = try await bridge.webView.evaluateJavaScript("document.getElementById('kKey').textContent") as? String
        XCTAssertEqual(shown, "Enter")
        _ = try await bridge.webView.evaluateJavaScript("document.getElementById('startBtn').click(); true")
        try await eventually("a key is pressed") { !mac.keys.presses.isEmpty }
        XCTAssertEqual(mac.keys.presses.map { Int($0.keyCode) }, [kVK_Return])
    }

    // The page goes by the names WebKit gives the keys, and fiddle by its own
    // table of those names. A key missing from it was shown but not pressed.
    func testEveryKeyThatCanBeChosenIsTheOneThatIsPressed() async throws {
        let bridge = try await openPage(.forTesting())
        _ = try await bridge.webView.evaluateJavaScript("var codes = []; window.addEventListener('keydown', e => { codes.push(e.code); e.preventDefault(); }, true); true")
        for keyCode in 0..<128 { pressKey(keyCode, in: bridge) }
        var codes: [String] = []
        for _ in 0..<500 where codes.count < 128 {
            try await Task.sleep(for: .milliseconds(10))
            codes = try await bridge.webView.evaluateJavaScript("codes") as? [String] ?? []
        }
        XCTAssertEqual(codes.count, 128)
        let chosen = try await bridge.webView.evaluateJavaScript("""
            state.device = 'keyboard';
            selectCat('clicker');
            codes.map(code => {
                state.keyboard.combo = '';
                viewKeyboard();
                document.getElementById('kKey').click();
                document.dispatchEvent(new KeyboardEvent('keydown', { code: code }));
                return state.keyboard.combo;
            })
            """) as? [String] ?? []
        for (keyCode, combo) in chosen.enumerated() where !combo.isEmpty {
            XCTAssertEqual(HotkeyCombo.parse(combo)?.carbonKeyCode, keyCode, combo)
        }
        XCTAssertEqual(Set(chosen).subtracting([""]), Set(HotkeyCombo.codeToKey.keys).subtracting(["Escape"]), "Escape is how to cancel")
    }

    func testAKeyFiddleCannotPressIsNotTaken() async throws {
        let bridge = try await openPage(.forTesting())
        let result = try await bridge.webView.evaluateJavaScript("""
            function down(code, repeat) { document.dispatchEvent(new KeyboardEvent('keydown', { code: code, repeat: !!repeat })); return state.keyboard.combo; }
            state.device = 'keyboard';
            selectCat('clicker');
            document.getElementById('kKey').click();
            var asking = document.getElementById('kKey').textContent;
            var held = down('Enter', true);   // from pressing the keycap itself
            var refused = down('AudioVolumeUp');
            var told = document.getElementById('kKey')?.textContent;
            [held, refused, String(told !== asking && told !== 'Space'), down('NumpadEnter'), document.getElementById('kKey').textContent]
            """) as? [String]
        XCTAssertEqual(result, ["Space", "Space", "true", "NumpadEnter", "Num Enter"])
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

    /// What is left, in points, below the popover's flame, to the right of its
    /// red panel, and below its list of profiles and macros with these names.
    private func roomInPopover(listing names: [String]) async throws -> [String: Double] {
        let bridge = FiddleBridge(host: host, surface: "menubar")
        bridge.webView.frame = PopoverController(controller: .forTesting(), app: nil).view.frame
        let ready = host.ready
        try await eventually("the page is ready") { host.ready == ready + 1 }
        let room = try await bridge.webView.evaluateJavaScript("""
            needsAccessibility = false;
            state.profiles = state.macros = \(names).map((name, i) => ({ id: 'x' + i, name }));
            viewMenubar(); applyBanner();
            const box = selector => document.querySelector(selector).getBoundingClientRect();
            ({ below: box('.stage').bottom - box('#startBtn').bottom,
               right: innerWidth - box('.stage').right,
               list: box('.dock').top - box('#mQuit').bottom })
            """) as? [String: Double]
        return try XCTUnwrap(room)
    }

    func testThePopoverKeepsItsFlameWhateverItLists() async throws {
        let oneEach = try await roomInPopover(listing: ["Work"])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(oneEach["list"]), 0, "a list this short needs no scrolling")
        for names in [["Work"], (1...12).map { "Profile \($0)" }, [String(repeating: "W", count: 60)]] {
            let room = try await roomInPopover(listing: names)
            for side in ["below", "right"] {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(room[side]), 0, "the flame is cut off, listing \(names)")
            }
        }
    }

    func testALongNameLeavesRoomForItsButtons() async throws {
        let controller = FiddleController.forTesting()
        let bridge = try await openPage(controller)
        _ = try await bridge.webView.evaluateJavaScript("document.querySelector('.miniorb.save').click(); true")
        try await answer(String(repeating: "W", count: 80), in: bridge)
        let wrong = try await bridge.webView.evaluateJavaScript("""
            var box = selector => document.querySelector(selector).getBoundingClientRect();
            var lines = selector => {
                const text = document.createRange();
                text.selectNodeContents(document.querySelector(selector));
                return text.getClientRects().length;
            };
            var wrong = [];
            document.querySelector('.app[data-cat="profiles"]').click();
            if (box('[data-delp]').right > box('.reclist').right) wrong.push('Delete is out of sight');
            if (lines('[data-apply]') > 1 || box('[data-apply]').top < box('[data-delp]').top) wrong.push('Apply is squeezed');
            document.querySelector('[data-delp]').click();
            if (lines('#undoBtn') > 1) wrong.push('Undo is squeezed');
            wrong.join(', ')
            """) as? String
        XCTAssertEqual(wrong, "")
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

    // An edit is sent a moment after it is made. One that came in after the
    // alert would bring back the spot it did not mention.
    func testAnEditMadeJustBeforeTheAlertDoesNotOutliveIt() async throws {
        let mac = FakeMac()
        let controller = FiddleController.forTesting(savedBlob: Data(#"""
            {"clicker":{"position":"fixed","x":11,"y":22},"prefs":{"interfaceMode":"simple"}}
            """#.utf8), on: mac)
        controller.presentStartupNotices()
        mac.answer = { _ in
            RunLoop.main.run(until: Date() + 0.5)   // as long as a quick user needs
            return true
        }
        let bridge = try await openPage(controller)
        _ = try await bridge.webView.evaluateJavaScript("""
            var rate = document.getElementById('sc-rate');
            rate.value = 7;
            rate.dispatchEvent(new Event('input', { bubbles: true }));
            document.getElementById('startBtn').click(); true
            """)
        try await eventually("the alert is accepted") { !controller.store.isUnverifiedModeConfig(.clicker) }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(mac.asked.count, 2)
        XCTAssertEqual(controller.store.settings.clicker.rate, 7)
        XCTAssertEqual(controller.store.settings.clicker.position, .current)
        let shown = try await bridge.webView.evaluateJavaScript("[state.clicker.pos, state.clicker.x, state.clicker.rate].join()") as? String
        XCTAssertEqual(shown, "current,640,7")
    }

    private let groups = "[...document.querySelectorAll('#content h4')].map(h => h.textContent).join(', ')"

    func testAWindowInSimpleModeOpensInIt() async throws {
        let controller = FiddleController.forTesting()
        controller.handle(.setPref(key: "interfaceMode", value: .string("simple")))
        controller.handle(.setPref(key: "simpleMode", value: .string("jiggler")))
        controller.handle(.setPref(key: "lastMode", value: .string("recorder")))
        let bridge = try await openPage(controller)
        let shown = try await bridge.webView.evaluateJavaScript(groups) as? String
        XCTAssertEqual(shown, "Mode, Jiggle Interval, Run")
        let advanced = try await bridge.webView.evaluateJavaScript("setMode('advanced'); document.getElementById('catTitle').textContent") as? String
        XCTAssertEqual(advanced, "Click Recorder")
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
