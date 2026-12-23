//
//  Bridge.swift
//  Fiddle
//
//  The WKWebView side of the typed contract in Protocol.swift. It owns the web
//  view, registers the "fiddle" message handler, decodes inbound Commands, and
//  emits Events back to the page. Window-chrome actions go to the host; every
//  other command is forwarded to the FiddleController.
//

import AppKit
import Foundation
import WebKit
import os

// A weak-forwarding proxy to break the retain cycle between
// WKUserContentController (which strongly retains message handlers) and
// FiddleBridge (which owns the WKWebView). Without this, the cycle is
// bridge -> webView -> configuration -> userContentController -> bridge.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// What the bridge needs from its host window.
@MainActor
protocol BridgeHost: AnyObject {
    func performWindowAction(_ action: WindowAction)
    /// The page has loaded and been sent the saved state.
    func pageIsReady()
    /// The page did not load, or its process keeps dying. It is of no more use.
    func pageFailed()
}

@MainActor
final class FiddleBridge: NSObject {
    let webView: WKWebView
    weak var host: BridgeHost?

    /// The engine coordinator. Window actions are handled by the host; every
    /// other command is forwarded here.
    weak var controller: FiddleController?

    private let log = Logger(subsystem: "com.zapps.fiddle", category: "bridge")

    /// Built by hand, because `Bundle` remembers a file it once failed to find.
    nonisolated static let bundledIndex = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/web/index.html")

    private let index: URL
    /// How many seconds the page may take to say `ready`. A fraction of one is
    /// usual, but a Mac that is busy logging in can need far longer.
    private let loadTimeout: Int
    private var isReady = false
    private var lastDeath: Date?

    init(host: BridgeHost?, surface: String? = nil,
         index: URL = FiddleBridge.bundledIndex, loadTimeout: Int = 60) {
        self.host = host
        self.index = index
        self.loadTimeout = loadTimeout

        let configuration = WKWebViewConfiguration()
        let controller = WKUserContentController()
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
        var boot = "window.__fiddleVersion = '\(version)';"
        if let surface {
            boot += " window.__fiddleSurface = '\(surface)';"
        }
        controller.addUserScript(WKUserScript(source: boot, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController = controller
        // The page stores nothing itself. With an in-memory store, WebKit's
        // network process can exit once every page is gone.
        configuration.websiteDataStore = .nonPersistent()

        let webView = FiddleWebView(frame: .zero, configuration: configuration)
        self.webView = webView
        super.init()

        controller.add(WeakScriptMessageHandler(self), name: Bridge.handlerName)
        webView.navigationDelegate = self
        // Transparent background so the rounded shell shows through the
        // borderless window. underPageBackgroundColor is the public control
        // (macOS 12+); the drawsBackground poke is what actually stops WebKit
        // painting its white base. KVC resolves the key through the underscored
        // SPI setter (_setDrawsBackground:), so the crash-guard must check THAT
        // selector; checking only the public-style name skips the poke and the
        // window grows a white ring (shipped briefly in 1.0.6).
        webView.underPageBackgroundColor = .clear
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:"))
            || webView.responds(to: NSSelectorFromString("setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }

        loadUI()
    }

    private func loadUI() {
        isReady = false
        webView.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
        waitForReady(seconds: loadTimeout)
    }

    /// Counted one second at a time, because an alert holds up the main queue,
    /// and the page's messages with it, for as long as it is open.
    private func waitForReady(seconds: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !isReady else { return }
            if seconds > 1 { waitForReady(seconds: seconds - 1) } else { fail("it never said ready") }
        }
    }

    private func fail(_ reason: String) {
        log.error("page failed: \(reason, privacy: .public)")
        // From the run loop, so that an alert about it does not hold up the
        // main queue, and waits for any other alert to close.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.host?.pageFailed() }
        }
    }

    /// Send an Event to the page.
    func emit(_ event: Event) {
        guard let js = try? Bridge.script(for: event) else {
            log.error("failed to encode event")
            return
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// Let go of the page. It is first asked to send anything it was still
    /// holding back (a debounced edit, a deferred "clear recording"), and the
    /// bridge stays alive until that has arrived.
    func retire() {
        host = nil
        webView.removeFromSuperview()
        guard isReady else { return }   // nothing to send, and it may never answer
        webView.evaluateJavaScript("window.fiddleFlush && window.fiddleFlush()") { _, _ in
            withExtendedLifetime(self) {}
        }
    }

    // MARK: - Command routing

    private func route(_ command: Command) {
        // Window chrome is the window host's job; everything else is the engine's.
        if case .window(let action) = command {
            host?.performWindowAction(action)
            return
        }
        controller?.handle(command, from: self)
        if case .ready = command {
            isReady = true
            host?.pageIsReady()
        }
    }
}

// MARK: - EngineEventSink

extension FiddleBridge: EngineEventSink {}

// MARK: - WKScriptMessageHandler

extension FiddleBridge: WKScriptMessageHandler {
    nonisolated func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        let body = message.body
        Task { @MainActor in
            do {
                route(try Bridge.decodeCommand(from: body))
            } catch {
                log.error("bad command: \(String(describing: error), privacy: .public)")
                controller?.broadcast(.error(message: "Bad command from UI"))
            }
        }
    }
}

// MARK: - WKNavigationDelegate

extension FiddleBridge: WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // The UI is a bundled file and must stay that way: the "fiddle" script
        // message handler drives input synthesis, so letting the web view
        // navigate to remote content would hand that bridge to a remote page.
        // Web links open in the user's browser instead.
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.isFileURL || url.scheme == "about" {
            decisionHandler(.allow)
            return
        }
        if url.scheme == "http" || url.scheme == "https" {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !isReady { fail("load error \((error as NSError).code)") }
    }

    /// Left alone, WebKit reloads such a page only once its window is showing,
    /// and the main window waits for the page before it shows.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let isRepeat = lastDeath.map { Date().timeIntervalSince($0) < 30 } ?? false
        lastDeath = Date()
        if isRepeat { fail("its process keeps dying") } else { loadUI() }
    }
}
