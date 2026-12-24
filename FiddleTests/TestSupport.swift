import KeyboardShortcuts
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

    /// Wait without blocking the main thread, for what needs it too. Giving up
    /// ends the test, whose other waits would only time out as well.
    @MainActor
    func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                    _ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        guard !condition() else { return }
        XCTFail("not so: \(what)", file: file, line: line)
        throw CancellationError()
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
    var clicker: ClickerConfig? {
        events.compactMap { if case .config(_, .clicker(let clicker)) = $0 { return clicker } else { return nil } }.last
    }
    var profiles: [Profile]? {
        events.compactMap { if case .profiles(let list) = $0 { return list } else { return nil } }.last
    }
    var status: RunStatus? {
        events.compactMap { if case .status(let status) = $0 { return status } else { return nil } }.last
    }
    var errors: [String] {
        events.compactMap { if case .error(let message) = $0 { return message } else { return nil } }
    }
}

/// The KeyboardShortcuts package (2.4.0) without its effects but with its
/// catch: storing a shortcut unregisters the one stored before it, even when
/// another action uses that one too.
@MainActor
final class FakeHotkeys: HotkeyRegistry {
    typealias Name = KeyboardShortcuts.Name
    typealias Shortcut = KeyboardShortcuts.Shortcut

    private(set) var stored: [Name: Shortcut] = [:]
    private(set) var registered: Set<Shortcut> = []
    private var actions: [Name: () -> Void] = [:]
    private var onChange: (() -> Void)?
    /// Another program that is quick to answer whatever fiddle stores.
    var afterStoring: (() -> Void)?

    init() {
        for action in HotkeyAction.allCases {
            let name = HotkeyManager.name(for: action)
            stored[name] = name.defaultShortcut
        }
    }

    func shortcut(for name: Name) -> Shortcut? { stored[name] }
    func setShortcut(_ shortcut: Shortcut?, for name: Name) {
        if let old = stored[name] { registered.remove(old) }
        if let shortcut { registered.insert(shortcut) }
        stored[name] = shortcut
        afterStoring?()
    }
    func isRegistered(_ name: Name) -> Bool { stored[name].map(registered.contains) ?? false }
    func onKeyDown(for name: Name, action: @escaping () -> Void) {
        actions[name] = action
        if let shortcut = stored[name] { registered.insert(shortcut) }
    }
    func observe(_ names: [Name], onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }

    /// Another program writes fiddle's defaults.
    func overwrite(_ name: Name, with shortcut: Shortcut) {
        stored[name] = shortcut
        onChange?()
    }

    /// macOS reports a key only while it is registered, and the package then
    /// runs every action it is stored for.
    func press(_ shortcut: Shortcut) {
        guard registered.contains(shortcut) else { return }
        for (name, action) in actions where stored[name] == shortcut { action() }
    }
}

/// The Mac and its user, as far as a controller can tell. Nothing a controller
/// does here clicks, types, moves the cursor, asks for a permission or opens an
/// alert.
@MainActor
final class FakeMac {
    let hotkeys = FakeHotkeys()
    let clicks = RecordingClickPoster()
    let keys = RecordingKeyPoster()
    /// What the user has been asked, and how they answer: they say no to
    /// everything they can, which includes quitting, until a test says otherwise.
    private(set) var asked: [FiddleController.Question] = []
    var answer: (FiddleController.Question) -> Bool = { $0.confirm == nil }

    let permissions = Permissions()
    final class Permissions: PermissionsManager {
        var accessibility = false
        override func accessibilityTrusted(promptIfNeeded: Bool) -> Bool { accessibility }
        override func inputMonitoringGranted() -> Bool { false }
    }

    var parts: FiddleController.Parts {
        .init(permissions: permissions,
              hotkeys: HotkeyManager(registry: hotkeys),
              clickEngine: ClickEngine(poster: clicks),
              jiggleEngine: JiggleEngine(mover: RecordingMover()),
              antiAFKEngine: AntiAFKEngine(mover: RecordingMover()),
              playbackEngine: PlaybackEngine(poster: RecordingPoster()),
              keyEngine: KeyEngine(poster: keys),
              ask: { [self] question in
                  asked.append(question)
                  return answer(question)
              })
    }
}

extension FiddleController {
    /// A controller on throwaway settings, or on `savedBlob` as if saved earlier.
    static func forTesting(savedBlob: Data? = nil, on mac: FakeMac? = nil) -> FiddleController {
        let suite = "FiddleControllerTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        if let savedBlob { defaults.set(savedBlob, forKey: "fiddle.settings.v1") }
        let controller = FiddleController(store: SettingsStore(defaults: defaults, keys: EphemeralSettingsKey(), isScratch: true),
                                          parts: (mac ?? FakeMac()).parts)
        defaults.removePersistentDomain(forName: suite)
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
