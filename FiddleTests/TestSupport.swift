import XCTest
@testable import Fiddle

extension XCTestCase {
    /// Poll until `condition` is true or fail the test at `timeout`.
    /// A silent timeout would let downstream assertions pass vacuously.
    func waitUntil(timeout: TimeInterval = 2,
                   file: StaticString = #filePath, line: UInt = #line,
                   _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if !condition() {
            XCTFail("timed out after \(timeout)s waiting for condition", file: file, line: line)
        }
    }
}

/// A page as the controller sees it: it keeps every event it is sent.
@MainActor
final class FakePage: EngineEventSink {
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

extension FiddleController {
    /// Controllers observe the hotkey bindings for the life of the process, as
    /// the app's own does, so the ones made for tests are never let go.
    private static var keptAlive: [FiddleController] = []

    /// A controller on throwaway settings, or on `savedBlob` as if saved earlier.
    static func forTesting(savedBlob: Data? = nil) -> FiddleController {
        let suite = "FiddleControllerTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        if let savedBlob { defaults.set(savedBlob, forKey: "fiddle.settings.v1") }
        let controller = FiddleController(store: SettingsStore(defaults: defaults, keys: EphemeralSettingsKey(), isScratch: true))
        defaults.removePersistentDomain(forName: suite)
        keptAlive.append(controller)
        return controller
    }

    /// What a page is told when it loads now.
    func loadFakePage() -> FakePage {
        let page = FakePage()
        handle(.ready, from: page)
        return page
    }
}

extension Profile {
    static func forTesting(id: String, name: String, device: String = "mouse") -> Profile {
        let s = Settings.default
        return Profile(id: id, name: name, clicker: s.clicker, jiggler: s.jiggler, wakeLock: s.wakeLock,
                       antiAFK: s.antiAFK, keyboard: s.keyboard, device: device)
    }
}
