//
//  HotkeyManager.swift
//  Fiddle
//
//  Global shortcuts via the KeyboardShortcuts package. Defaults mirror the
//  mockup: Start/Stop = F6, Toggle jiggler = F7, Pick position = Ctrl+Opt+P,
//  Panic = Command+Escape. The panic key force-stops every engine and works even
//  when Fiddle is not focused. Bindings persist in UserDefaults via the package;
//  a sealed copy kept by SettingsStore lets launch undo changes made outside.
//

import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let startStop = Self("startStop", default: .init(.f6))
    static let toggleJiggler = Self("toggleJiggler", default: .init(.f7))
    static let pickPosition = Self("pickPosition", default: .init(.p, modifiers: [.control, .option]))
    static let panic = Self("panic", default: .init(.escape, modifiers: [.command]))
}

/// The part of the KeyboardShortcuts package that fiddle uses. Tests replace it,
/// because the package's bindings are the user's real ones there too.
@MainActor
protocol HotkeyRegistry: AnyObject {
    func shortcut(for name: KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut?
    /// Store a shortcut and register it with macOS.
    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for name: KeyboardShortcuts.Name)
    /// Whether the shortcut stored for a name is registered with macOS.
    func isRegistered(_ name: KeyboardShortcuts.Name) -> Bool
    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void)
    /// Call `onChange` whenever a stored shortcut changes, including writes by
    /// other processes (KVO on the defaults reports those).
    func observe(_ names: [KeyboardShortcuts.Name], onChange: @escaping @MainActor () -> Void)
}

@MainActor
final class PackageHotkeys: HotkeyRegistry {
    private var observer: StoredShortcutObserver?

    func shortcut(for name: KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? { KeyboardShortcuts.getShortcut(for: name) }
    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for name: KeyboardShortcuts.Name) {
        KeyboardShortcuts.setShortcut(shortcut, for: name)
        if self.shortcut(for: name) != shortcut { Self.removeOverrides(of: Self.key(for: name)) }
    }
    func isRegistered(_ name: KeyboardShortcuts.Name) -> Bool { KeyboardShortcuts.isEnabled(for: name) }
    func onKeyDown(for name: KeyboardShortcuts.Name, action: @escaping () -> Void) { KeyboardShortcuts.onKeyDown(for: name, action: action) }

    private static func key(for name: KeyboardShortcuts.Name) -> String { "KeyboardShortcuts_\(name.rawValue)" }

    /// Remove the values that are read before the one fiddle stores: one written
    /// for this Mac only (`defaults -currentHost`) and one given at launch.
    /// fiddle uses neither, and no hotkey could be put back while they are there.
    static func removeOverrides(of key: String, in domain: CFString = kCFPreferencesCurrentApplication) {
        CFPreferencesSetValue(key as CFString, nil, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[key] = nil
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    func observe(_ names: [KeyboardShortcuts.Name], onChange: @escaping @MainActor () -> Void) {
        let observer = StoredShortcutObserver(onChange: onChange)
        for name in names {
            UserDefaults.standard.addObserver(observer, forKeyPath: Self.key(for: name), options: [.new], context: nil)
        }
        self.observer = observer
    }
}

final class StoredShortcutObserver: NSObject {
    private let onChange: @MainActor () -> Void
    init(onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let onChange = self.onChange
        // Through the run loop: an open alert can hold up the main queue.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated { onChange() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

@MainActor
final class HotkeyManager {
    private let registry: HotkeyRegistry
    private static let names = HotkeyAction.allCases.map(name)

    init(registry: HotkeyRegistry? = nil) { self.registry = registry ?? PackageHotkeys() }

    #if DEBUG
    /// Whether these are the user's stored hotkeys and not a test's.
    var areReal: Bool { registry is PackageHotkeys }
    #endif

    var onStartStop: (() -> Void)?
    var onToggleJiggler: (() -> Void)?
    var onPickPosition: (() -> Void)?
    var onPanic: (() -> Void)?
    /// Actions whose stored binding was put back by `register(trusted:)`
    /// (changed outside fiddle, or not safe as a system-wide hotkey), so the
    /// controller can tell the user.
    private(set) var resetActions: [HotkeyAction] = []
    func acknowledgeResets() { resetActions = [] }

    /// The binding an action must have at launch. The package registers
    /// whatever UserDefaults holds, and another process can write it, so the
    /// stored value is checked against `trusted`, the sealed copy of what
    /// fiddle last set. With no trusted copy, or a trusted binding that is no
    /// longer acceptable, the action expects its default.
    nonisolated static func expectedBinding(for action: HotkeyAction, trusted: [String: String]?) -> KeyboardShortcuts.Shortcut? {
        let fallback = name(for: action).defaultShortcut
        guard let token = trusted?[action.rawValue],
              let shortcut = HotkeyCombo.parse(token),
              HotkeyCombo.isAcceptableGlobalHotkey(shortcut) else { return fallback }
        return shortcut
    }

    /// Actions whose current binding differs from the expected one.
    nonisolated static func actionsToReset(current: (HotkeyAction) -> KeyboardShortcuts.Shortcut?, trusted: [String: String]?) -> [HotkeyAction] {
        HotkeyAction.allCases.filter { current($0) != expectedBinding(for: $0, trusted: trusted) }
    }

    /// The expected bindings as tokens: what fiddle seals after launch puts
    /// every binding back to it. Computed, never read back from defaults.
    nonisolated static func expectedTokens(trusted: [String: String]?) -> [String: String] {
        var out: [String: String] = [:]
        for action in HotkeyAction.allCases {
            if let shortcut = expectedBinding(for: action, trusted: trusted),
               let token = HotkeyCombo.string(from: shortcut) {
                out[action.rawValue] = token
            }
        }
        return out
    }

    /// Make every action's binding the expected one, stored and registered with
    /// macOS, and return the actions that had another one stored. All changes go
    /// through here, the user's too, once they are in the sealed copy.
    @discardableResult
    func reconcile(trusted: [String: String]?) -> [HotkeyAction] {
        func store(_ action: HotkeyAction) {
            registry.setShortcut(Self.expectedBinding(for: action, trusted: trusted), for: Self.name(for: action))
        }
        let changed = Self.actionsToReset(current: { shortcut(for: $0) }, trusted: trusted)
        changed.forEach(store)
        // Storing a binding unregisters the one it replaces, even when that is
        // another action's too: putting back a hotkey that had been given
        // Panic's keys used to switch Panic off. Storing the others again
        // registers them. The package could also register whatever is stored,
        // but by now that may be a key somebody needs for typing.
        HotkeyAction.allCases.filter { !registry.isRegistered(Self.name(for: $0)) }.forEach(store)
        return changed
    }

    func register(trusted: [String: String]?) {
        resetActions = reconcile(trusted: trusted)
        registry.onKeyDown(for: .startStop) { [weak self] in self?.onStartStop?() }
        registry.onKeyDown(for: .toggleJiggler) { [weak self] in self?.onToggleJiggler?() }
        registry.onKeyDown(for: .pickPosition) { [weak self] in self?.onPickPosition?() }
        registry.onKeyDown(for: .panic) { [weak self] in self?.onPanic?() }
    }

    /// The package shortcut name backing a given action.
    nonisolated static func name(for action: HotkeyAction) -> KeyboardShortcuts.Name {
        switch action {
        case .startStop:     return .startStop
        case .toggleJiggler: return .toggleJiggler
        case .pickPosition:  return .pickPosition
        case .panic:         return .panic
        }
    }

    /// Call `onChange` on the main actor whenever a stored binding changes. The
    /// package reads the stored value on every key press, so an outside write
    /// would otherwise retarget or silence a hotkey mid-session.
    func observeStoredBindings(_ onChange: @escaping @MainActor () -> Void) {
        registry.observe(Self.names, onChange: onChange)
    }

    /// Every bound action as a combo token keyed by action raw value: the
    /// shape the web keycaps use.
    func currentTokens() -> [String: String] {
        var out: [String: String] = [:]
        for action in HotkeyAction.allCases {
            if let shortcut = shortcut(for: action), let token = HotkeyCombo.string(from: shortcut) {
                out[action.rawValue] = token
            }
        }
        return out
    }

    /// The currently bound shortcut for an action, if any.
    func shortcut(for action: HotkeyAction) -> KeyboardShortcuts.Shortcut? {
        registry.shortcut(for: Self.name(for: action))
    }
}
