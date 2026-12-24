//
//  Settings.swift
//  Fiddle
//
//  The single Codable value that persists user configuration. Hotkey bindings
//  are persisted by the KeyboardShortcuts package; the store only keeps a
//  sealed copy of them in TrustState to detect changes made outside fiddle.
//

import CryptoKit
import Foundation
import os

/// Decodes an array element by element, dropping elements that fail, so one
/// corrupt entry cannot discard every profile, macro, and recorded event at
/// once when the settings blob loads.
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]

    /// Consumes one element of any shape to advance past an undecodable entry.
    private struct Discard: Decodable {
        init(from decoder: Decoder) throws {}
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var out: [Element] = []
        while !container.isAtEnd {
            let index = container.currentIndex
            if let value = try? container.decode(Element.self) {
                out.append(value)
            } else {
                _ = try? container.decode(Discard.self)
            }
            if container.currentIndex == index { break }   // cannot advance; bail
        }
        elements = out
    }
}

// Note: launch-at-login is intentionally NOT stored here. SMAppService owns
// that state (the user can change it in System Settings behind our back), so
// the UI always reads LoginItem.isEnabled live; a stored copy only drifts.
struct AppPrefs: Codable, Equatable {
    var menuBarOnly: Bool
    var soundOnClick: Bool
    var skin: String
    var device: String
    var interfaceMode: String
    var lastMode: String
    /// What Simple mode shows, "clicker" or "jiggler". Kept apart from
    /// `lastMode`, so that Advanced stays on the mode it was left on.
    var simpleMode: String
    /// Id of the macro most recently played, so the Start/Stop hotkey can
    /// replay it. Empty until a macro has been played. Not exposed to the UI.
    var lastMacroId: String

    static let `default` = AppPrefs(menuBarOnly: false, soundOnClick: false, skin: "red", device: "mouse", interfaceMode: "advanced", lastMode: "clicker", simpleMode: "clicker", lastMacroId: "")
}

extension AppPrefs {
    private enum CodingKeys: String, CodingKey { case menuBarOnly, soundOnClick, skin, device, interfaceMode, lastMode, simpleMode, lastMacroId }

    // Tolerate prefs saved before `skin`, `device`, `interfaceMode`, or
    // `lastMode` existed. Older blobs also contain a `launchAtLogin` key;
    // it is simply ignored.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        menuBarOnly   = try c.decodeIfPresent(Bool.self, forKey: .menuBarOnly) ?? false
        soundOnClick  = try c.decodeIfPresent(Bool.self, forKey: .soundOnClick) ?? false
        skin          = try c.decodeIfPresent(String.self, forKey: .skin) ?? "red"
        device        = try c.decodeIfPresent(String.self, forKey: .device) ?? "mouse"
        interfaceMode = try c.decodeIfPresent(String.self, forKey: .interfaceMode) ?? "advanced"
        lastMode      = try c.decodeIfPresent(String.self, forKey: .lastMode) ?? "clicker"
        // Up to 1.1.6 Simple mode went by lastMode.
        simpleMode    = try c.decodeIfPresent(String.self, forKey: .simpleMode) ?? (lastMode == "jiggler" ? "jiggler" : "clicker")
        lastMacroId   = try c.decodeIfPresent(String.self, forKey: .lastMacroId) ?? ""
    }
}

struct Settings: Codable, Equatable {
    var clicker: ClickerConfig
    var jiggler: JigglerConfig
    var prefs: AppPrefs
    var wakeLock: WakeLockConfig
    var antiAFK: AntiAFKConfig
    var recording: [RecordedEvent]
    var recorder: RecorderConfig
    var macros: [Macro]
    var keyboard: KeyboardConfig
    var profiles: [Profile]

    /// Matches the initial values shown in the web UI.
    static let `default` = Settings(
        clicker: ClickerConfig(intervalMs: 100, button: .left, clickType: .single, repeat: .until, times: 50, position: .current, x: 640, y: 480),
        jiggler: JigglerConfig(intervalSec: 30, distancePx: 40, mode: .zen, keepAwake: true, idleOnly: true),
        prefs: .default,
        wakeLock: WakeLockConfig(keepDisplayAwake: true, keepSystemAwake: false),
        antiAFK: AntiAFKConfig(intervalSec: 60, distancePx: 30, keepAwake: true),
        recording: [],
        recorder: RecorderConfig(repeat: .until, times: 5),
        macros: [],
        keyboard: KeyboardConfig(combo: "Space", intervalMs: 1000, repeat: .until, times: 50),
        profiles: []
    )

    private enum CodingKeys: String, CodingKey { case clicker, jiggler, prefs, wakeLock, antiAFK, recording, recorder, macros, keyboard, profiles }

    init(clicker: ClickerConfig, jiggler: JigglerConfig, prefs: AppPrefs, wakeLock: WakeLockConfig, antiAFK: AntiAFKConfig, recording: [RecordedEvent], recorder: RecorderConfig, macros: [Macro], keyboard: KeyboardConfig, profiles: [Profile]) {
        self.clicker = clicker; self.jiggler = jiggler; self.prefs = prefs
        self.wakeLock = wakeLock; self.antiAFK = antiAFK; self.recording = recording
        self.recorder = recorder; self.macros = macros; self.keyboard = keyboard; self.profiles = profiles
    }

    // Tolerate settings saved before `prefs`, `wakeLock`, `antiAFK`, `recording`, `recorder`, `macros`, or `keyboard` existed.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clicker = try c.decodeIfPresent(ClickerConfig.self, forKey: .clicker) ?? Settings.default.clicker
        jiggler = try c.decodeIfPresent(JigglerConfig.self, forKey: .jiggler) ?? Settings.default.jiggler
        prefs = try c.decodeIfPresent(AppPrefs.self, forKey: .prefs) ?? .default
        wakeLock = try c.decodeIfPresent(WakeLockConfig.self, forKey: .wakeLock) ?? WakeLockConfig(keepDisplayAwake: true, keepSystemAwake: false)
        antiAFK  = try c.decodeIfPresent(AntiAFKConfig.self,  forKey: .antiAFK)  ?? AntiAFKConfig(intervalSec: 60, distancePx: 30, keepAwake: true)
        // Arrays decode lossily: a single corrupt element is dropped instead of
        // failing the whole settings decode (which would reset everything).
        recording = (try? c.decode(LossyArray<RecordedEvent>.self, forKey: .recording))?.elements ?? []
        recorder = try c.decodeIfPresent(RecorderConfig.self, forKey: .recorder) ?? RecorderConfig(repeat: .until, times: 5)
        macros = (try? c.decode(LossyArray<Macro>.self, forKey: .macros))?.elements ?? []
        keyboard = try c.decodeIfPresent(KeyboardConfig.self, forKey: .keyboard) ?? KeyboardConfig(combo: "Space", intervalMs: 1000, repeat: .until, times: 50)
        profiles = (try? c.decode(LossyArray<Profile>.self, forKey: .profiles))?.elements ?? []
    }
}

/// Loads and persists `Settings` as JSON in UserDefaults, sealed with a
/// Keychain-held key (see SettingsSeal.swift).
final class SettingsStore {
    /// How settings that could not be verified came to be loaded.
    enum Adoption: Equatable {
        /// Brought over from fiddle's earlier bundle id, whose seal key this
        /// signing identity cannot read.
        case inherited
        /// Found without a valid seal under fiddle's own id (key deleted or
        /// unreadable).
        case unverified
        /// Sealed by a release up to 1.1.2 under the legacy scheme, which any
        /// of those releases (or a swapped login keychain) can produce, so the
        /// seal says nothing about where the settings came from. Only on the
        /// update from such a release: afterwards they are rejected.
        case olderVersion
    }

    private static let key = "fiddle.settings.v1"
    private static let sealKey = key + ".seal"
    private static let trustKey = key + ".trust"
    /// fiddle's bundle id before 1.1.0. Its settings are imported only when
    /// fiddle has never run under the new id (no seal key of any kind).
    static let legacySuite = "edu.umontana.fiddle"

    private let defaults: UserDefaults
    private(set) var settings: Settings
    private(set) var trust: TrustState = .full
    /// True when the saved blob could not be decoded and defaults were used.
    /// The controller surfaces this to the user once, then acknowledges it.
    private(set) var didResetToDefaults = false
    /// True when the saved blob was changed outside fiddle and was discarded.
    /// Surfaced once like `didResetToDefaults`.
    private(set) var didRejectTamperedSettings = false
    /// Set when settings were loaded without a valid seal. Surfaced once.
    private(set) var adoption: Adoption?
    /// True when the seal key exists but the settings it sealed are gone.
    /// fiddle always saves right after creating its key, so something else
    /// removed them; defaults are used, never an older copy.
    private(set) var didFindSettingsMissing = false
    /// The Keychain key could not be read; changes this session are not saved,
    /// so a good sealed blob is never replaced by one the next launch rejects.
    var isSealUnavailable: Bool { sealingKey == nil }
    /// The XCTest host's throwaway store (Debug builds only). Hotkey bindings
    /// live in the real defaults domain, so the controller must not touch them.
    let isScratch: Bool
    private var sealingKey: SymmetricKey?
    private let log = Logger(subsystem: "com.zapps.fiddle", category: "settings")

    convenience init() {
        #if DEBUG
        // As the XCTest host the app must not touch the user's real settings or
        // create the real Keychain key: an installed fiddle would then reject
        // its own settings at the next launch. Compiled out of Release, where
        // anyone who launches fiddle can set this variable.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
           let scratch = UserDefaults(suiteName: "com.zapps.fiddle.testhost") {
            scratch.removePersistentDomain(forName: "com.zapps.fiddle.testhost")
            self.init(defaults: scratch, keys: EphemeralSettingsKey(), isScratch: true)
            return
        }
        #endif
        #if DEBUG
        // Debug builds carry no keychain entitlement (no provisioning profile).
        self.init(defaults: .standard, keys: LoginKeychainSettingsKey(), legacy: UserDefaults(suiteName: Self.legacySuite))
        #else
        self.init(defaults: .standard, keys: DataProtectionSettingsKey(), legacyKeys: LoginKeychainSettingsKey(),
                  legacy: UserDefaults(suiteName: Self.legacySuite))
        #endif
    }

    /// - Parameters:
    ///   - keys: where the current (v2) seal key lives.
    ///   - legacyKeys: the key releases up to 1.1.2 sealed with, read only on
    ///     the update from one, whose settings are adopted and never trusted.
    ///   - legacy: the defaults suite of fiddle's pre-1.1.0 bundle id.
    init(defaults: UserDefaults, keys: SettingsKeyStore, legacyKeys: SettingsKeyStore? = nil,
         legacy: UserDefaults? = nil, isScratch: Bool = false) {
        self.defaults = defaults
        self.isScratch = isScratch
        self.settings = .default
        let own = defaults.data(forKey: Self.key)
        let state = defaults.data(forKey: Self.trustKey) ?? Data()
        let seal = defaults.data(forKey: Self.sealKey)

        switch keys.loadKey() {
        case .found(let key):
            sealingKey = key
            if let own {
                if let seal,
                   SettingsSeal.verify(own, state: state, seal: seal, key: key, scheme: .v2),
                   let stored = try? JSONDecoder().decode(TrustState.self, from: state) {
                    settings = decode(own)
                    trust = stored
                } else {
                    // Also when an older release sealed them. This one has run
                    // here, so they are no update, and any program can run or
                    // imitate an older release.
                    // Defaults hold no planted target, so full trust is safe;
                    // the nil bindings make launch reset the hotkeys too.
                    log.error("settings seal did not verify; discarding the stored blob")
                    didRejectTamperedSettings = true
                    keep(own, as: ".rejected")
                    save()
                }
            } else {
                // Not a first launch, so the old bundle id's copy is not
                // consulted: another process could have planted it there.
                log.error("seal key found but the settings are missing; using defaults")
                didFindSettingsMissing = true
                save()
            }
        case .missing:
            sealingKey = keys.createKey()
            let legacyLookup = legacyKeys?.loadKey()
            if let own {
                var isUpdate = false
                if case .found(let legacyKey)? = legacyLookup, let seal {
                    isUpdate = SettingsSeal.verify(own, state: state, seal: seal, key: legacyKey, scheme: .legacy)
                }
                adopt(own, as: isUpdate ? .olderVersion : .unverified)
            } else if legacyLookup == nil || legacyLookup?.isMissing == true,
                      let inherited = legacy?.data(forKey: Self.key) {
                adopt(inherited, as: .inherited)
            } else if legacyLookup?.isMissing == false {
                // An earlier 1.1.x ran here, yet its settings are gone.
                didFindSettingsMissing = true
            }
            save()
        case .unavailable:
            log.error("settings seal key is unreadable; loading untrusted and not saving")
            if let own { adopt(own, as: .unverified) }
        }
        separateSharedIDs()
    }

    /// Give every macro and profile an id of its own. Releases up to 1.1.4
    /// could save two under one id (delete, New, Undo), and another program can
    /// write them so. The page showed and fiddle played only the first, while
    /// accepting it accepted all, so the others count as unverified.
    private func separateSharedIDs() {
        func separate(_ ids: [String], _ kind: String, _ unverified: inout [String]) -> [String] {
            var seen = Set<String>(), taken = Set(ids), number = 1
            return ids.map { id in
                guard !seen.insert(id).inserted else { return id }
                while !taken.insert(kind + String(number)).inserted { number += 1 }
                let own = kind + String(number)
                unverified.append(own)
                return own
            }
        }
        for (i, id) in separate(settings.macros.map(\.id), "m", &trust.unverifiedMacros).enumerated() { settings.macros[i].id = id }
        for (i, id) in separate(settings.profiles.map(\.id), "p", &trust.unverifiedProfiles).enumerated() { settings.profiles[i].id = id }
    }

    /// Load settings nobody can vouch for. They are kept, so nothing the user
    /// had is lost, but every saved macro, profile and recording needs the
    /// user's confirmation before it runs, no hotkey may start a mode until the
    /// user starts it from fiddle's UI, and the hotkey bindings go back to
    /// their defaults.
    private func adopt(_ data: Data, as how: Adoption) {
        settings = decode(data)
        trust = .none
        flagAllSavedAutomation()
        if !didResetToDefaults { adoption = how }
    }

    private func flagAllSavedAutomation() {
        trust.unverifiedMacros = settings.macros.map(\.id)
        trust.unverifiedMacroSteps = settings.macros.filter { !$0.steps.isEmpty }.map { Self.stepsDigest($0.steps) }
        trust.unverifiedProfiles = settings.profiles.map(\.id)
        trust.unverifiedRecording = !settings.recording.isEmpty
        trust.unverifiedModes = Self.modesWithInputConfigs.map(\.rawValue)
    }

    /// Modes whose stored configuration decides where, how often or which
    /// input fiddle synthesizes. (Wake Lock posts no input; the Click
    /// Recorder's repeat count is harmless once its recording is flagged.)
    static let modesWithInputConfigs: [AutomationMode] = [.clicker, .keyboard, .jiggler, .antiAFK]

    /// A short digest of a macro's steps, to recognize its content under
    /// another id.
    static func stepsDigest(_ steps: [MacroStep]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(steps)) ?? Data()
        return SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The most step digests kept; the oldest go first.
    private static let maxStepDigests = 1000

    private func decode(_ data: Data) -> Settings {
        do {
            return try JSONDecoder().decode(Settings.self, from: data)
        } catch {
            didResetToDefaults = true
            log.error("settings decode failed, falling back to defaults: \(String(describing: error), privacy: .public)")
            keep(data, as: ".backup")
            return .default
        }
    }

    /// Keep settings that are given up beside any given up before, which may be
    /// the user's only copy: 1.1.2 rejects the settings of later releases.
    private func keep(_ data: Data, as name: String) {
        var key = Self.key + name, number = 1
        while let earlier = defaults.data(forKey: key), earlier != data {
            number += 1
            key = Self.key + name + ".\(number)"
        }
        defaults.set(data, forKey: key)
    }

    func acknowledgeReset() { didResetToDefaults = false }
    func acknowledgeRejection() { didRejectTamperedSettings = false }
    func acknowledgeAdoption() { adoption = nil }
    func acknowledgeMissingSettings() { didFindSettingsMissing = false }

    func isUnverifiedMacro(_ id: String) -> Bool { trust.unverifiedMacros.contains(id) }
    func isUnverifiedProfile(_ id: String) -> Bool { trust.unverifiedProfiles.contains(id) }
    var isRecordingUnverified: Bool { trust.unverifiedRecording }

    /// The user confirmed an unverified item after being told what it is.
    func confirmMacro(_ id: String) {
        trust.unverifiedMacros.removeAll { $0 == id }
        if let steps = settings.macros.first(where: { $0.id == id })?.steps {
            let digest = Self.stepsDigest(steps)
            trust.unverifiedMacroSteps.removeAll { $0 == digest }
        }
        save()
    }
    func confirmProfile(_ id: String) { trust.unverifiedProfiles.removeAll { $0 == id }; save() }
    func confirmRecording() { trust.unverifiedRecording = false; save() }

    func isUnverifiedModeConfig(_ mode: AutomationMode) -> Bool { trust.unverifiedModes.contains(mode.rawValue) }
    /// The user saw and accepted these modes' stored configurations.
    func confirmModeConfigs(_ modes: [AutomationMode]) {
        let raw = Set(modes.map(\.rawValue))
        guard trust.unverifiedModes.contains(where: raw.contains) else { return }
        trust.unverifiedModes.removeAll { raw.contains($0) }
        save()
    }

    /// Whether a hotkey may start this mode with its stored configuration.
    func isTrustedForHotkeys(_ mode: AutomationMode) -> Bool {
        trust.modes.contains(mode.rawValue)
    }

    /// The user started this mode from fiddle's UI, so the hotkeys may too.
    func trustForHotkeys(_ mode: AutomationMode) {
        guard !isTrustedForHotkeys(mode) else { return }
        trust.modes.append(mode.rawValue)
        save()
    }

    /// Remember the full set of bindings fiddle just set or confirmed. Callers
    /// pass the values fiddle chose, never a read-back of the unsealed defaults.
    func recordHotkeyBindings(_ bindings: [String: String]) {
        guard trust.bindings != bindings else { return }
        trust.bindings = bindings
        save()
    }

    /// Remember one binding fiddle just set, leaving the others as sealed.
    func recordHotkeyBinding(_ action: String, token: String) {
        var bindings = trust.bindings ?? [:]
        guard bindings[action] != token else { return }
        bindings[action] = token
        trust.bindings = bindings
        save()
    }

    func setClicker(_ config: ClickerConfig) {
        settings.clicker = config
        save()
    }

    func setJiggler(_ config: JigglerConfig) {
        settings.jiggler = config
        save()
    }

    func setWakeLock(_ config: WakeLockConfig) { settings.wakeLock = config; save() }
    func setAntiAFK(_ config: AntiAFKConfig) { settings.antiAFK = config; save() }
    /// A recording made (or cleared) in fiddle replaces any unverified one.
    func setRecording(_ events: [RecordedEvent]) {
        settings.recording = events
        trust.unverifiedRecording = false
        save()
    }
    func setRecorder(_ config: RecorderConfig) { settings.recorder = config; save() }
    /// The unverified flag follows content, not just ids: a flagged id stays
    /// flagged even while absent (delete, then undo), a macro whose steps match
    /// unverified content is flagged (duplicate, save under a new id), and so is
    /// one that holds an unverified recording's imported steps.
    func setMacros(_ macros: [Macro]) {
        settings.macros = macros
        var flagged = trust.unverifiedMacros
        var digests = trust.unverifiedMacroSteps
        // Flagged macros carry their (possibly edited) content into the set.
        for m in macros where flagged.contains(m.id) && !m.steps.isEmpty {
            let d = Self.stepsDigest(m.steps)
            if !digests.contains(d) { digests.append(d) }
        }
        let imported = trust.unverifiedRecording
            ? RecordedSequence.importedMacroSteps(RecordedSequence.displaySteps(settings.recording))
            : []
        for m in macros where !flagged.contains(m.id) && !m.steps.isEmpty {
            if digests.contains(Self.stepsDigest(m.steps)) || Self.holdsImport(m.steps, imported) {
                flagged.append(m.id)
                digests.append(Self.stepsDigest(m.steps))
            }
        }
        trust.unverifiedMacros = flagged
        trust.unverifiedMacroSteps = Array(digests.suffix(Self.maxStepDigests))
        save()
    }

    /// Whether `steps` holds steps imported from a recording: its first eight
    /// imported steps anywhere, or, because the 10,000-step cap can cut an
    /// import short, any leading part of them that ends the macro and
    /// contains a click or move.
    private static func holdsImport(_ steps: [MacroStep], _ imported: [MacroStep]) -> Bool {
        guard !imported.isEmpty else { return false }
        if contains(steps, Array(imported.prefix(8))) { return true }
        // A tail of `steps` that starts where the import starts.
        for start in steps.indices where steps[start] == imported[0] {
            let k = steps.count - start
            guard k <= imported.count else { continue }
            if steps[start...].elementsEqual(imported[..<k]),
               imported[..<k].contains(where: { $0.kind != .wait }) { return true }
        }
        return false
    }

    /// Whether `steps` holds `run` as a contiguous stretch (false for an empty run).
    private static func contains(_ steps: [MacroStep], _ run: [MacroStep]) -> Bool {
        guard !run.isEmpty, steps.count >= run.count else { return false }
        for start in 0...(steps.count - run.count) where steps[start] == run[0] {
            if Array(steps[start..<start + run.count]) == run { return true }
        }
        return false
    }

    func setPref(_ key: String, _ value: PrefValue) {
        switch (key, value) {
        case ("menuBarOnly", .bool(let b)):   settings.prefs.menuBarOnly = b
        case ("soundOnClick", .bool(let b)):  settings.prefs.soundOnClick = b
        case ("skin", .string(let s)):           settings.prefs.skin = s
        case ("device", .string(let s)):         settings.prefs.device = s
        case ("interfaceMode", .string(let s)):  settings.prefs.interfaceMode = s
        case ("lastMode", .string(let s)):       settings.prefs.lastMode = s
        case ("simpleMode", .string(let s)):     settings.prefs.simpleMode = s
        case ("lastMacroId", .string(let s)):    settings.prefs.lastMacroId = s
        default: return
        }
        save()
    }

    func setKeyboard(_ config: KeyboardConfig) { settings.keyboard = config; save() }
    /// Flagged profile ids stay flagged even while absent (delete, then undo).
    /// A profile captured while any input mode's configuration is still
    /// unverified is itself unverified: it carries those settings under an id
    /// no flag refers to, so applying it goes through the same
    /// describe-and-ask prompt the adopted settings would have. A profile the
    /// user already confirmed and has not touched since is not flagged again.
    /// Confirming the modes (a prompt that shows the values) does not confirm
    /// the profile itself: applying it still describes what it would set.
    func setProfiles(_ profiles: [Profile]) {
        let previous = settings.profiles
        settings.profiles = profiles
        let modesUnverified = Self.modesWithInputConfigs.contains { trust.unverifiedModes.contains($0.rawValue) }
        if modesUnverified {
            for p in profiles where !trust.unverifiedProfiles.contains(p.id) {
                // New, or content the user changed since it was confirmed.
                if !previous.contains(p) { trust.unverifiedProfiles.append(p.id) }
            }
        }
        save()
    }

    /// Batch several mutations into a single encode + write, for callers that
    /// change many fields at once (applying a profile re-encodes the whole
    /// blob, recording included, so one save instead of six matters).
    func update(_ mutate: (inout Settings) -> Void) {
        mutate(&settings)
        save()
    }

    private func save() {
        guard let sealingKey else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(settings)
            let state = try encoder.encode(trust)
            defaults.set(data, forKey: Self.key)
            defaults.set(state, forKey: Self.trustKey)
            defaults.set(SettingsSeal.seal(data, state: state, key: sealingKey), forKey: Self.sealKey)
        } catch {
            log.error("settings encode failed: \(String(describing: error), privacy: .public)")
        }
    }
}
