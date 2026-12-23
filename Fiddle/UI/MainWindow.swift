//
//  MainWindow.swift
//  Fiddle
//
//  The custom borderless window that hosts the web UI. It has no system title
//  bar (the web chrome draws its own ? / - / x orbs), is draggable by its
//  background, sizes itself to the rendered shell, and is transparent so the
//  rounded chrome bezel reads correctly against the desktop.
//

import AppKit
import WebKit
import os

/// Borderless windows refuse key/main status by default; the web UI needs both
/// so its text fields and buttons are interactive.
final class FiddleWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The web view that hosts the UI. It must never start a window drag, otherwise
/// AppKit swallows mouse-downs on non-form elements (links, the permission
/// banner, task cards) before the page can handle them. It also accepts the
/// first click so controls work even when the window was not already focused.
final class FiddleWebView: WKWebView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A transparent strip over the top-left chrome that drags the borderless
/// window, since the web view itself no longer moves it. Sized to cover the
/// "fiddle" wordmark area only, leaving the device selector and ? / - / x orbs
/// clickable.
final class DragRegionView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

@MainActor
final class MainWindowController: NSObject, BridgeHost {
    private let log = Logger(subsystem: "com.zapps.fiddle", category: "window")

    let window: FiddleWindow
    let controller: FiddleController
    /// Wired by the app delegate (which owns the Sparkle updater) so the About
    /// overlay's "Check for Updates" button can trigger an update check.
    var onCheckForUpdates: (() -> Void)?

    /// The page, while it is loaded.
    private(set) var bridge: FiddleBridge?
    private lazy var page = PageLifecycle(
        isBusy: { [controller] in controller.isCapturing },
        load: { [weak self] in self?.loadPage() },
        unload: { [weak self] in self?.unloadPage() }
    )
    private var isPageReady = false
    private var showWhenPageIsReady = false
    private let dragHandle: DragRegionView

    /// Center exactly once (initial layout); later fits keep the position the
    /// user dragged the window to.
    private var hasCenteredOnce = false

    // Initial size; replaced by the measured shell size once the UI loads.
    private static let initialSize = NSSize(width: 844, height: 660)

    init(controller: FiddleController) {
        self.controller = controller
        // A titled window with a hidden, transparent title bar and full-size
        // content. Pure .borderless windows mis-route mouse/keyboard events to
        // hosted views (hover works but clicks are dropped); this style looks
        // identical (the web chrome draws its own ? / - / x orbs) but delivers
        // events correctly.
        window = FiddleWindow(
            contentRect: NSRect(origin: .zero, size: Self.initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        // Top-left drag handle, anchored to the top of the window.
        let bounds = NSRect(origin: .zero, size: Self.initialSize)
        let handleHeight: CGFloat = 90
        let handleWidth: CGFloat = 290
        dragHandle = DragRegionView(frame: NSRect(
            x: 0, y: bounds.height - handleHeight, width: handleWidth, height: handleHeight
        ))
        dragHandle.autoresizingMask = [.maxXMargin, .minYMargin]   // stay pinned top-left
        super.init()

        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false            // the shell draws its own drop shadow
        // Dragging is provided by an explicit handle (below), not the whole
        // background, so the web view keeps every click.
        window.isMovableByWindowBackground = false
        window.collectionBehavior = [.fullScreenNone, .managed]
        window.isReleasedWhenClosed = false // closing hides it; show() brings it back
        window.delegate = self

        let container = NSView(frame: bounds)
        container.addSubview(dragHandle)
        window.contentView = container
        window.center()
    }

    /// Bring the window up, loading its page first if needed. The window waits
    /// for the page, or it would be seen switching from the default skin and
    /// layout to the saved ones every time it is reopened.
    func show() {
        NSApp.activate(ignoringOtherApps: true)
        page.surfaceShown()
        if isPageReady {
            window.makeKeyAndOrderFront(nil)
        } else {
            showWhenPageIsReady = true
        }
    }

    // MARK: - Page

    private func loadPage() {
        let bridge = FiddleBridge(host: self)
        bridge.controller = controller
        controller.addSink(bridge)
        if let container = window.contentView {
            bridge.webView.frame = container.bounds
            bridge.webView.autoresizingMask = [.width, .height]
            container.addSubview(bridge.webView, positioned: .below, relativeTo: dragHandle)
        }
        // AppKit only does this by itself the first time a window is shown.
        window.makeFirstResponder(bridge.webView)
        self.bridge = bridge
    }

    private func unloadPage() {
        bridge?.retire()
        bridge = nil
        isPageReady = false
    }

    // MARK: - BridgeHost

    func performWindowAction(_ action: WindowAction) {
        switch action {
        case .minimize:
            window.miniaturize(nil)
        case .close:
            // Hide rather than destroy: the menu bar item keeps Fiddle running.
            // Quit lives in the MenuBarExtra menu.
            window.orderOut(nil)
            page.surfaceHidden()
        case .help:
            if let url = URL(string: "https://github.com/umzcio/fiddle") {
                NSWorkspace.shared.open(url)
            }
        case .fit:
            fitToContent()
        case .checkForUpdates:
            onCheckForUpdates?()
        case .showWindow, .quit:
            // The menu-bar host owns these; arriving here means a mis-routed
            // message worth seeing in the log, not a crash.
            log.debug("window action \(String(describing: action), privacy: .public) ignored by the main window host")
        }
    }

    /// Resize the borderless window to fit the rendered web shell exactly, so
    /// there is no empty chrome around it, then show it if it was waiting.
    func pageIsReady() {
        isPageReady = true
        fitToContent { [weak self] in
            guard let self, showWhenPageIsReady else { return }
            showWhenPageIsReady = false
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// An empty window could not even be closed, as its close button is in the
    /// page, so it goes away and the next `show()` starts over.
    func pageFailed() {
        let wasShown = page.isShown
        showWhenPageIsReady = false
        window.orderOut(nil)
        page.discard()
        if wasShown { controller.presentPageFailure() }
    }

    /// Re-measure the rendered web shell and resize + center the window to fit.
    /// Called on initial load and whenever the web layout changes size (e.g. the
    /// Simple/Advanced switch), via the `fit` window action.
    func fitToContent(then completion: (() -> Void)? = nil) {
        guard let webView = bridge?.webView else { return }
        // Measure the rendered shell itself (not the document, whose width is
        // pinned to the viewport and so never shrinks when the shell does), plus
        // the body padding that gives the shell's drop shadow room to render.
        let js = """
        (function(){
          var s=document.querySelector('.shell');
          if(!s) return JSON.stringify({w:0,h:0});
          var r=s.getBoundingClientRect();
          var cs=getComputedStyle(document.body);
          var pl=parseFloat(cs.paddingLeft)||0, pr=parseFloat(cs.paddingRight)||0;
          var pt=parseFloat(cs.paddingTop)||0, pb=parseFloat(cs.paddingBottom)||0;
          return JSON.stringify({w:Math.ceil(r.width+pl+pr), h:Math.ceil(r.height+pt+pb)});
        })()
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            defer { completion?() }
            guard
                let self,
                let json = result as? String,
                let data = json.data(using: .utf8),
                let size = try? JSONDecoder().decode([String: Double].self, from: data),
                let width = size["w"], let height = size["h"],
                width > 100, height > 100
            else { return }
            let newSize = NSSize(width: width, height: height)
            var frame = self.window.frame
            // Keep the visual top-left corner fixed while resizing (AppKit
            // frames are bottom-left anchored).
            frame.origin.y = frame.maxY - newSize.height
            frame.size = newSize
            self.window.setFrame(frame, display: true, animate: false)
            if !self.hasCenteredOnce {
                self.window.center()
                self.hasCenteredOnce = true
            }
        }
    }
}

// MARK: - NSWindowDelegate

extension MainWindowController: NSWindowDelegate {
    /// For anything that closes the window without the page's close orb, such
    /// as a window switcher pressing its (hidden) close button.
    func windowWillClose(_ notification: Notification) {
        page.surfaceHidden()
    }
}
