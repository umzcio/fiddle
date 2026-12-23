//
//  MenuBar.swift
//  Fiddle
//
//  The menu-bar item is a skinned popover (a compact "mini fiddle") hosting a
//  second WKWebView wired to the shared FiddleController. A slim MenuState drives
//  the bar icon's running state.
//

import SwiftUI
import WebKit
import os

/// Drives the menu-bar icon (filled flame while running). A single shared
/// instance is observed by the App scene (so the MenuBarExtra label re-renders)
/// and updated by the FiddleController.
@MainActor
final class MenuState: ObservableObject {
    static let shared = MenuState()
    @Published var status: RunStatus = .idle
    @Published var skin: String = "red"
}

struct MenuLabel: View {
    @ObservedObject var state: MenuState
    var body: some View {
        Image(systemName: state.status == .running ? "flame.fill" : "flame")
            // Idle: the standard template look (adapts to the menu bar). Running:
            // a filled flame tinted with the current skin's accent color.
            .foregroundStyle(state.status == .running ? Self.accent(for: state.skin) : Color.primary)
    }

    /// The bright accent (`--ac-glow`) for each skin, mirroring index.html.
    static func accent(for skin: String) -> Color {
        switch skin {
        case "cobalt":   return Color(red: 0x4f/255, green: 0x93/255, blue: 0xff/255)
        case "graphite": return Color(red: 0x9a/255, green: 0xa2/255, blue: 0xad/255)
        case "emerald":  return Color(red: 0x3f/255, green: 0xe0/255, blue: 0x93/255)
        default:         return Color(red: 0xe2/255, green: 0x38/255, blue: 0x1f/255) // red
        }
    }
}

/// The view SwiftUI keeps in the popover's panel for the life of the app.
/// SwiftUI does not reliably say when that panel opens and closes (closing it
/// from code skips onDisappear), so this watches the panel itself.
final class PopoverHostView: NSView {
    var onVisibilityChange: ((Bool) -> Void)?

    private static let panelSignals = [
        NSWindow.didBecomeKeyNotification,
        NSWindow.didResignKeyNotification,
        NSWindow.didChangeOcclusionStateNotification,
    ]

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for name in Self.panelSignals {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(panelChanged), name: name, object: window)
            }
        }
        panelChanged()
    }

    @objc private func panelChanged() {
        onVisibilityChange?(window?.isVisible ?? false)
    }
}

/// Hosts the popover's page: a second bridge wired to the shared controller,
/// loading the compact `surface=menubar` UI while the popover is in use.
/// App-level window actions route to the AppDelegate.
@MainActor
final class PopoverController: NSObject, BridgeHost {
    private let log = Logger(subsystem: "com.zapps.fiddle", category: "menubar")

    /// Stays in the panel; the page's web view goes inside it.
    let view = PopoverHostView(frame: NSRect(x: 0, y: 0, width: 300, height: 322))
    private let controller: FiddleController
    private weak var app: AppDelegate?
    /// The page, while it is loaded.
    private(set) var bridge: FiddleBridge?
    private lazy var page = PageLifecycle(
        isBusy: { [controller] in controller.isCapturing },
        load: { [weak self] in self?.loadPage() },
        unload: { [weak self] in self?.unloadPage() }
    )

    init(controller: FiddleController, app: AppDelegate?) {
        self.controller = controller
        self.app = app
        super.init()
        view.onVisibilityChange = { [weak self] isVisible in
            if isVisible { self?.page.surfaceShown() } else { self?.page.surfaceHidden() }
        }
    }

    private func loadPage() {
        let bridge = FiddleBridge(host: self, surface: "menubar")
        bridge.controller = controller
        controller.addSink(bridge)
        bridge.webView.frame = view.bounds
        bridge.webView.autoresizingMask = [.width, .height]
        bridge.webView.alphaValue = 0   // until pageIsReady()
        view.addSubview(bridge.webView)
        self.bridge = bridge
    }

    private func unloadPage() {
        bridge?.retire()
        bridge = nil
    }

    func performWindowAction(_ action: WindowAction) {
        switch action {
        case .showWindow:
            // Dismiss before summoning the window. MenuBarExtra's window style
            // hosts this web view in its own panel, and that panel does not
            // close on its own when another window in the same app takes over,
            // so "Open fiddle" would leave the popover hanging over the app it
            // just opened.
            dismissPopover()
            app?.showMainWindow()
        case .quit:       NSApplication.shared.terminate(nil)
        case .minimize, .close, .help, .fit, .checkForUpdates:
            // The main window host owns these; arriving here means a
            // mis-routed message worth seeing in the log, not a crash.
            log.debug("window action \(String(describing: action), privacy: .public) ignored by the popover host")
        }
    }

    /// Hide the popover panel that hosts this web view. SwiftUI does not expose
    /// a dismiss action for MenuBarExtra's window style, so this goes through
    /// the hosting window directly.
    private func dismissPopover() {
        view.window?.orderOut(nil)
    }

    /// The panel is on screen while its page loads, so the page stays invisible
    /// until it has drawn itself with the saved skin and layout: two frames on,
    /// the first of them is on screen. (Not `isHidden`: a hidden page does not
    /// draw.)
    func pageIsReady() {
        guard let webView = bridge?.webView else { return }
        let drawn = "await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))"
        webView.callAsyncJavaScript(drawn, in: nil, in: .page) { [weak webView] _ in webView?.alphaValue = 1 }
    }

    /// The next time the popover opens starts over.
    func pageFailed() {
        let wasShown = page.isShown
        dismissPopover()
        page.discard()
        if wasShown { controller.presentPageFailure() }
    }
}

/// SwiftUI host for the popover, created once and reused.
struct PopoverContainer: NSViewRepresentable {
    let controller: FiddleController
    let app: AppDelegate

    @MainActor final class Coordinator { var popover: PopoverController? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        if context.coordinator.popover == nil {
            context.coordinator.popover = PopoverController(controller: controller, app: app)
        }
        return context.coordinator.popover!.view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
