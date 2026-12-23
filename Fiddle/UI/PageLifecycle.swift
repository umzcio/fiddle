//
//  PageLifecycle.swift
//  Fiddle
//
//  Decides when a surface's web page exists. A loaded page keeps several WebKit
//  processes alive (over 100 MB between them), so the page is loaded when its
//  window or popover is first shown and unloaded a while after it is hidden.
//  Automation never depends on a page being loaded.
//

import Foundation

@MainActor
final class PageLifecycle {
    /// Long enough that closing and reopening in one sitting never reloads.
    /// Tests shorten it.
    static var unloadDelay: TimeInterval = 30

    private(set) var isLoaded = false
    /// Whether the user has the surface open, or is waiting for it to open.
    private(set) var isShown = false
    private var pendingUnload: DispatchWorkItem?

    private let isBusy: () -> Bool
    private let load: () -> Void
    private let unload: () -> Void
    private let schedule: (TimeInterval, DispatchWorkItem) -> Void

    /// - Parameters:
    ///   - isBusy: true while the page must stay loaded even though it is hidden.
    ///   - schedule: runs the work after the delay; tests replace it.
    init(isBusy: @escaping () -> Bool,
         load: @escaping () -> Void,
         unload: @escaping () -> Void,
         schedule: @escaping (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         }) {
        self.isBusy = isBusy
        self.load = load
        self.unload = unload
        self.schedule = schedule
    }

    func surfaceShown() {
        isShown = true
        cancelUnload()
        guard !isLoaded else { return }
        isLoaded = true
        load()
    }

    func surfaceHidden() {
        isShown = false
        guard isLoaded, pendingUnload == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.unloadUnlessBusy() }
        pendingUnload = work
        schedule(Self.unloadDelay, work)
    }

    /// Let go of a page that failed, so that showing the surface again starts
    /// over.
    func discard() {
        isShown = false
        cancelUnload()
        guard isLoaded else { return }
        isLoaded = false
        unload()
    }

    private func cancelUnload() {
        pendingUnload?.cancel()
        pendingUnload = nil
    }

    private func unloadUnlessBusy() {
        pendingUnload = nil
        guard !isBusy() else { return surfaceHidden() }   // look again later
        isLoaded = false
        unload()
    }
}
