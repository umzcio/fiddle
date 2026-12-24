//
//  FiddleController.swift
//  Fiddle
//
//  The coordinator that sits between the bridge and the engine layer. It owns the
//  engines, permissions, hotkeys, position picker, and settings; it routes inbound
//  Commands and emits outbound Events. This is the one place that knows about both
//  the web side (Events) and the engine side, keeping the engines UI-agnostic.
//

import AppKit

/// Anything that can deliver an Event to the web UI (implemented by the bridge).
@MainActor
protocol EngineEventSink: AnyObject {
    func emit(_ event: Event)
}

@MainActor
final class FiddleController {
    private struct WeakSink { weak var sink: EngineEventSink? }
    private var sinks: [WeakSink] = []

    /// Register a web client to receive Events. Held weakly.
    func addSink(_ sink: EngineEventSink) {
        sinks.removeAll { $0.sink == nil }
        if !sinks.contains(where: { $0.sink === sink }) {
            sinks.append(WeakSink(sink: sink))
        }
    }

    func broadcast(_ event: Event) {
        // Logged here as well, for pages that are not loaded right now.
        switch event {
        case .log(let message, let level): activity.add(message, level: level)
        case .error(let message):          activity.add(message, level: "error")
        default: break
        }
        sinks.removeAll { $0.sink == nil }
        for entry in sinks { entry.sink?.emit(event) }
    }

    /// Broadcast to every sink except the one a command originated from, so
    /// the other surface syncs without re-rendering the form being edited.
    private func broadcast(_ event: Event, excluding excluded: EngineEventSink?) {
        sinks.removeAll { $0.sink == nil }
        for entry in sinks where entry.sink !== excluded { entry.sink?.emit(event) }
    }

    /// Deliver to one sink when known, otherwise to everyone.
    private func send(_ event: Event, to sink: EngineEventSink?) {
        if let sink { sink.emit(event) } else { broadcast(event) }
    }

    /// What clicks, types, moves the cursor or asks the user. Tests replace it:
    /// a real click in a test would land on somebody's screen.
    @MainActor
    struct Parts {
        var permissions = PermissionsManager()
        var hotkeys = HotkeyManager()
        var clickEngine = ClickEngine()
        var jiggleEngine = JiggleEngine()
        var antiAFKEngine = AntiAFKEngine()
        var playbackEngine = PlaybackEngine()
        var keyEngine = KeyEngine()
        /// Shows an alert until it is answered. True for its first button.
        var ask: ((Question) -> Bool)?
    }

    let store: SettingsStore
    private let permissions: PermissionsManager
    private let clickEngine: ClickEngine
    private let jiggleEngine: JiggleEngine
    private let wakeLockEngine = WakeLockEngine()
    private let antiAFKEngine: AntiAFKEngine
    private let clickRecorder = ClickRecorder()
    private let playbackEngine: PlaybackEngine
    private let keyEngine: KeyEngine
    private let hotkeys: HotkeyManager
    private let ask: ((Question) -> Bool)?
    private let picker = PositionPicker()
    private let clickSound = ClickSound()

    private var status: RunStatus = .idle
    private var lastMode: AutomationMode = .clicker
    /// The mode started last. In Simple mode that is not `lastMode`, which is
    /// kept for Advanced.
    private var startedMode: AutomationMode = .clicker
    private var pickPurpose: String?

    // Session state that a page would lose when it is unloaded, replayed by
    // pushInitialState.
    private var activity = ActivityLog()
    /// The Macro Player's selected macro and repeat setting. Not persisted,
    /// see FOLLOWUP.md.
    private var macroPlayer: MacroConfig?

    /// True while the user is recording clicks or picking a position. The page
    /// that asked must stay loaded to receive the result.
    var isCapturing: Bool { clickRecorder.isRecording || picker.isPicking }

    /// One row per automation mode; every mode-enumerating site derives from
    /// this table so a new case cannot ship half-wired.
    private struct ModeDescriptor {
        let label: String                 // modeLabel
        let needsAccessibility: Bool      // start() guard + recheckPermissions
        let permissionMessage: String?    // the guard's error copy
        let pushesInitialConfig: Bool     // pushInitialState (macro: false, FOLLOWUP.md)
    }

    private static func descriptor(for mode: AutomationMode) -> ModeDescriptor {
        switch mode {
        case .clicker:
            return ModeDescriptor(label: "Auto Clicker", needsAccessibility: true,
                                   permissionMessage: "Accessibility permission is required to click.",
                                   pushesInitialConfig: true)
        case .jiggler:
            return ModeDescriptor(label: "Mouse Jiggler", needsAccessibility: true,
                                   permissionMessage: "Accessibility permission is required to move the mouse.",
                                   pushesInitialConfig: true)
        case .wakeLock:
            return ModeDescriptor(label: "Wake Lock", needsAccessibility: false,
                                   permissionMessage: nil,
                                   pushesInitialConfig: true)
        case .antiAFK:
            return ModeDescriptor(label: "Anti-AFK", needsAccessibility: true,
                                   permissionMessage: "Accessibility permission is required to move the mouse.",
                                   pushesInitialConfig: true)
        case .recorder:
            return ModeDescriptor(label: "Recording playback", needsAccessibility: true,
                                   permissionMessage: "Accessibility permission is required to play a recording.",
                                   pushesInitialConfig: true)
        case .macro:
            return ModeDescriptor(label: "Macro", needsAccessibility: true,
                                   permissionMessage: "Accessibility permission is required to play a macro.",
                                   // Session-only, so pushInitialState sends it separately; see FOLLOWUP.md.
                                   pushesInitialConfig: false)
        case .keyboard:
            return ModeDescriptor(label: "Auto Presser", needsAccessibility: true,
                                   permissionMessage: "Accessibility permission is required to press keys.",
                                   pushesInitialConfig: true)
        }
    }

    /// The menu-bar icon observes this for the running state.
    var menuState: MenuState? {
        didSet { menuState?.status = status; menuState?.skin = store.settings.prefs.skin }
    }

    /// Launch-time warnings about settings fiddle could not vouch for. Shown
    /// in a native alert by `presentStartupNotices()` (visible even when the
    /// window is hidden) and in the Activity Log.
    private(set) var startupNotices: [String] = []
    /// The alert stays pending until the user clicks its OK button.
    private var startupNoticesPending = false

    init(store: SettingsStore = SettingsStore(), parts: Parts? = nil) {
        let parts = parts ?? Parts()
        self.store = store
        permissions = parts.permissions
        hotkeys = parts.hotkeys
        clickEngine = parts.clickEngine
        jiggleEngine = parts.jiggleEngine
        antiAFKEngine = parts.antiAFKEngine
        playbackEngine = parts.playbackEngine
        keyEngine = parts.keyEngine
        ask = parts.ask
        self.lastMode = AutomationMode(rawValue: store.settings.prefs.lastMode) ?? .clicker
        // A bounded run has ended. The report can land on the main actor after
        // the next start, of any mode, whose status it must leave alone. The
        // last mode says nothing here: it follows the view the user opens.
        let runEnded: @MainActor () -> Void = { [weak self] in
            guard let self, activeMode == nil else { return }
            setStatus(.idle)
        }
        clickEngine.onFinished = runEnded
        playbackEngine.onFinished = runEnded
        keyEngine.onFinished = runEnded
        picker.onPicked = { [weak self] x, y in self?.handlePicked(x: x, y: y) }
        clickRecorder.exclude = { [weak self] point in self?.pointInsideAppWindow(point) ?? false }
        clickRecorder.onLimitReached = { [weak self] in
            guard let self else { return }
            self.endRecording()
            self.broadcast(.error(message: "Recording stopped: the \(ClickRecorder.maxEvents)-step limit was reached."))
        }
        configureHotkeys()
        collectStartupNotices()
        applyStartupPrefs()
    }

    // MARK: - Notices

    private func collectStartupNotices() {
        var notices: [String] = []
        if store.didResetToDefaults {
            notices.append("Saved settings could not be read and were reset to defaults. The unreadable data is kept under the fiddle.settings.v1.backup defaults key (numbered if there are several).")
        }
        if store.didRejectTamperedSettings {
            notices.append("Saved settings were changed outside this version of fiddle (by another program, or by fiddle 1.1.2 or older), so they were not loaded and defaults are in use. The changed data is kept under the fiddle.settings.v1.rejected defaults key (numbered if there are several).")
        }
        if store.didFindSettingsMissing {
            notices.append("fiddle's saved settings were missing, so defaults are in use.")
        }
        switch store.adoption {
        case .inherited:
            notices.append("Your settings were brought over from the previous version of fiddle. fiddle will show and ask once before running each macro, recording, profile, and mode setting it brought over, and each mode must be started once from the fiddle window before a hotkey can start it.")
        case .unverified:
            notices.append("fiddle could not verify its saved settings, so another program may have changed them. fiddle will show and ask once before running each saved macro, recording, profile, and mode setting, and each mode must be started once from the fiddle window before a hotkey can start it.")
        case .olderVersion:
            notices.append("These settings were saved by an earlier version of fiddle, whose seal another program could reproduce. fiddle will show and ask once before running each saved macro, recording, profile, and mode setting, and each mode must be started once from the fiddle window before a hotkey can start it.")
        case nil: break
        }
        if !hotkeys.resetActions.isEmpty {
            notices.append(Self.hotkeysPutBackMessage(hotkeys.resetActions))
        }
        if store.isSealUnavailable {
            notices.append("fiddle could not read its settings key from the keychain, so changes this session will not be saved.")
        }
        store.acknowledgeReset()
        store.acknowledgeRejection()
        store.acknowledgeMissingSettings()
        store.acknowledgeAdoption()
        hotkeys.acknowledgeResets()
        startupNotices = notices
        for notice in notices { activity.add(notice, level: "error") }
        startupNoticesPending = !notices.isEmpty
    }

    private static func hotkeysPutBackMessage(_ actions: [HotkeyAction]) -> String {
        "Hotkeys changed outside fiddle, or not safe as system-wide hotkeys, were put back: \(actions.map(hotkeyLabel).joined(separator: ", "))."
    }

    /// Show the launch warnings in one native alert, until the user clicks
    /// OK. Called once launch is done (so it appears whether or not the main
    /// window is shown), again whenever fiddle becomes active or a surface
    /// loads, and before any start from the UI, while still unacknowledged.
    func presentStartupNotices() {
        #if DEBUG
        if store.isScratch, ask == nil { return }   // never block the XCTest host on a modal
        #endif
        guard startupNoticesPending, !presentingNotices else { return }
        presentingNotices = true
        defer { presentingNotices = false }
        if alert(Question(title: "fiddle needs your attention", text: startupNotices.joined(separator: "\n\n"))) {
            startupNoticesPending = false
        }
    }
    private var presentingNotices = false

    /// The window or the popover has no page to show. Everything fiddle draws
    /// is in the page, its Quit button included, so this is a native alert.
    func presentPageFailure() {
        #if DEBUG
        if store.isScratch, ask == nil { return }   // never block the XCTest host on a modal
        #endif
        let quit = alert(Question(title: "fiddle could not open its window",
                                  text: "Quitting fiddle and opening it again usually fixes this. Until you quit, anything that is running keeps going and your hotkeys still work.",
                                  confirm: "Quit fiddle"))
        if quit { NSApp.terminate(nil) }
    }

    /// What an alert says. With `confirm`, it has that button plus Cancel;
    /// without, just OK.
    struct Question: Equatable {
        var title: String
        var text: String
        /// The macro or profile it is about. Another program may have chosen
        /// this name, so it is kept apart from `text`, which is all fiddle's.
        var name: String?
        var confirm: String?
    }

    /// Returns whether the user chose the first button.
    @discardableResult
    private func alert(_ question: Question) -> Bool { ask?(question) ?? Self.showAlert(question) }

    private static func showAlert(_ question: Question) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        return nativeAlert(for: question).runModal() == .alertFirstButtonReturn
    }

    static func nativeAlert(for question: Question) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question.title
        alert.informativeText = question.text
        alert.accessoryView = question.name.map(nameLine)
        // An explicit first button, so only a real click on it counts: an
        // alert closed any other way reads as Cancel.
        alert.addButton(withTitle: question.confirm ?? "OK")
        if question.confirm != nil {
            alert.addButton(withTitle: "Cancel")
            // A running auto-presser may be what is pressing Return.
            alert.buttons[0].keyEquivalent = ""
        }
        return alert
    }

    /// A name in an alert: one line as wide as a narrow alert's text, cut off
    /// there. Whatever is in the name, it can neither wrap nor cover the rest.
    static func nameLine(_ name: String) -> NSTextField {
        let line = NSTextField(labelWithString: "Name: \(name)")
        line.lineBreakMode = .byTruncatingTail
        line.clipsToBounds = true
        line.frame = NSRect(x: 0, y: 0, width: 220, height: 16)
        return line
    }

    /// The saved item a start would run, if the user has not confirmed it since
    /// it arrived in settings fiddle could not verify. Once confirmed, the start
    /// goes by `config`, which may be less than it came with.
    private func unverifiedItem(mode: AutomationMode, config: Config) -> (question: Question, config: Config, confirm: () -> Void)? {
        switch (mode, config) {
        case (.macro, .macro(let mc)) where store.isUnverifiedMacro(mc.macroId):
            return (Question(title: "Play unverified macro?",
                             text: "This macro came from settings fiddle could not verify, so another program may have planted or changed it. Check its steps in the Macro Player before playing it.",
                             name: store.settings.macros.first { $0.id == mc.macroId }?.name,
                             confirm: "Play"),
                    config, { [store] in store.confirmMacro(mc.macroId) })
        case (.recorder, _) where store.isRecordingUnverified:
            return (Question(title: "Play unverified recording?",
                             text: "This recording came from settings fiddle could not verify, so another program may have planted or changed it. Check its steps in the Click Recorder before playing it.",
                             confirm: "Play"),
                    config, { [store] in store.confirmRecording() })
        case (_, _) where store.isUnverifiedModeConfig(mode):
            // Some surfaces show only part of a mode's settings, so the alert
            // states every value this start would use, and the rest goes: also
            // from the pages, which would send it again with the next edit.
            let accepted = Self.asDescribed(config)
            return (Question(title: "Start \(Self.modeLabel(mode)) with these settings?",
                             text: "These settings came from settings fiddle could not verify, so another program may have changed them:\n\n\(Self.describe(config))",
                             confirm: "Start"),
                    accepted, { [self] in
                        saveConfig(mode: mode, config: accepted)
                        store.confirmModeConfigs([mode])
                        broadcast(.config(mode: mode, config: accepted))
                    })
        default:
            return nil
        }
    }

    /// Every value of a mode's configuration that has an effect, in plain words.
    static func describe(_ config: Config) -> String {
        func every(_ ms: Int) -> String {
            ms % 1000 == 0 ? "every \(ms / 1000) s" : "every \(ms) ms"
        }
        func runs(_ mode: RepeatMode, _ times: Int) -> String {
            mode == .times ? "\(times) times" : "until stopped"
        }
        switch config {
        case .clicker(let c):
            let place = c.position == .fixed ? "at screen point (\(c.x), \(c.y))" : "wherever the cursor is"
            return "\(c.clickType == .double ? "Double-click" : "Click") the \(c.button.rawValue) mouse button \(every(c.intervalMs)) \(place), \(runs(c.repeat, c.times))."
        case .keyboard(let k):
            return "Press \(k.combo) \(every(k.intervalMs)), \(runs(k.repeat, k.times))."
        case .jiggler(let j):
            return "Move the cursor \(j.distancePx) px every \(j.intervalSec) s (\(j.mode == .zen ? "and back" : "without moving it back"))\(j.idleOnly ? ", only while you are idle" : "")\(j.keepAwake ? ", and keep the display awake" : "")."
        case .antiAFK(let a):
            return "Nudge the cursor \(a.distancePx) px every \(a.intervalSec) s\(a.keepAwake ? ", and keep the display awake" : "")."
        case .wakeLock(let w):
            let kept = (w.keepDisplayAwake ? ["the display"] : []) + (w.keepSystemAwake ? ["the Mac"] : [])
            return "Keep \(kept.isEmpty ? "nothing" : kept.joined(separator: " and ")) awake."
        case .recorder, .macro:
            return ""
        }
    }

    /// `config` with whatever `describe` leaves out, because it has no effect
    /// now, back at its default. Accepting the description accepts only this.
    static func asDescribed(_ config: Config) -> Config {
        switch config {
        case .clicker(let c):  return .clicker(asDescribed(c))
        case .keyboard(let k): return .keyboard(asDescribed(k))
        default:               return config
        }
    }

    static func asDescribed(_ clicker: ClickerConfig) -> ClickerConfig {
        let standard = Settings.default.clicker
        var c = clicker
        if c.position == .current { (c.x, c.y) = (standard.x, standard.y) }
        if c.repeat == .until { c.times = standard.times }
        // Simple mode and the popover go by the rate, so it has to be one that
        // gives the interval. The page works that out before it rounds the rate.
        let rate = Double(c.rate)
        if !(interval(at: rate + 0.5, per: c.rateUnit)...interval(at: rate - 0.5, per: c.rateUnit)).contains(c.intervalMs) {
            (c.rate, c.rateUnit) = (standard.rate, standard.rateUnit)
        }
        return c
    }

    /// The interval in ms that the page gets from a rate.
    private static func interval(at rate: Double, per unit: String) -> Int {
        max(10, Int(((unit == "second" ? 1000 : 60_000) / max(1, rate)).rounded()))
    }

    static func asDescribed(_ keyboard: KeyboardConfig) -> KeyboardConfig {
        var k = keyboard
        if k.repeat == .until { k.times = Settings.default.keyboard.times }
        return k
    }

    /// Apply persisted prefs at launch (login-item state is owned by macOS, so
    /// it is not forced here; the dock/menu-bar policy and sound hook are).
    private func applyStartupPrefs() {
        NSApp.setActivationPolicy(store.settings.prefs.menuBarOnly ? .accessory : .regular)
        updateClickSoundHook()
    }

    private func updateClickSoundHook() {
        if store.settings.prefs.soundOnClick {
            clickEngine.setOnClick { [weak self] in self?.clickSound.play() }
        } else {
            clickEngine.setOnClick(nil)
        }
    }

    // MARK: - Command routing

    func handle(_ command: Command, from sink: EngineEventSink? = nil) {
        switch command {
        case .ready:
            pushInitialState(to: sink)
            DispatchQueue.main.async { [weak self] in self?.presentStartupNotices() }
        case .checkPermissions:               emitPermissions()
        case .openSettings(let pane):         openSettings(pane)
        case .start(let mode, let config):
            // Unread warnings about the settings come before anything they cover.
            if startupNoticesPending {
                presentStartupNotices()
                if startupNoticesPending { broadcast(.status(status)); break }
            }
            // An unverified macro or recording needs the user's say-so, and a
            // start that needed it does not also trust the mode for hotkeys.
            if let item = unverifiedItem(mode: mode, config: config) {
                guard alert(item.question) else {
                    broadcast(.status(status))   // undo any optimistic Running in the UI
                    break
                }
                item.confirm()
                start(mode: mode, config: item.config, fromUI: false)
            } else {
                start(mode: mode, config: config, fromUI: true)
            }
        case .stop:                           stopAll()
        case .updateConfig(let mode, let sent):
            let config = toSave(sent)
            // Persist AND sync the other live surface (main window or menu-bar
            // popover); otherwise its stale form state overwrites this edit on
            // its next start.
            if saveConfig(mode: mode, config: config) {
                broadcast(.config(mode: mode, config: config), excluding: sink)
            }
            // Remembered here and not in start(), so playing a macro from the
            // popover does not change what the Macro Player shows.
            if case .macro(let macro) = config { macroPlayer = macro }
        case .pickPosition(let purpose):      beginPick(purpose: purpose)
        case .setHotkey(let action, let combo): setHotkey(action: action, combo: combo)
        case .resetHotkeys:
            store.recordHotkeyBindings(HotkeyManager.expectedTokens(trusted: nil))
            hotkeys.reconcile(trusted: store.trust.bindings)
            emitHotkeys()
        case .setPref(let key, let value):
            applyPref(key: key, value: value)
            broadcast(prefsEvent(), excluding: sink)
        case .window:
            // Unreachable: Bridge.route intercepts .window before forwarding.
            // Kept as an explicit case so the Command switch stays exhaustive
            // without a default that could swallow future commands.
            break
        case .recordStart:                    beginRecording()
        case .recordStop:                     endRecording()
        case .clearRecording:                 clearRecording()
        case .clearActivity:                  activity.clear()
        case .saveMacros(let macros):         saveMacros(macros)
        case .saveProfiles(let profiles):     saveProfiles(profiles)
        case .applyProfile(let id):           applyProfile(id)
        }
    }

    private func applyPref(key: String, value: PrefValue) {
        store.setPref(key, value)
        switch (key, value) {
        case ("launchAtLogin", .bool(let b)):
            if !LoginItem.setEnabled(b) {
                if b && LoginItem.requiresApproval {
                    broadcast(.error(message: "macOS needs your approval: enable fiddle under Login Items in System Settings."))
                    LoginItem.openSystemSettings()
                } else {
                    broadcast(.error(message: "The login item could not be \(b ? "enabled" : "disabled")."))
                }
                // Correct every surface's toggle, including the sender's.
                broadcast(prefsEvent())
            }
        case ("menuBarOnly", .bool(let b)):   NSApp.setActivationPolicy(b ? .accessory : .regular)
        case ("soundOnClick", _):             updateClickSoundHook()
        case ("skin", .string(let s)):        menuState?.skin = s
        case ("lastMode", .string(let s)):
            // Keep the hotkey toggle aimed at the mode showing in the UI,
            // even before anything has been started this session. Unknown
            // strings keep the current mode.
            lastMode = AutomationMode(rawValue: s) ?? lastMode
        default: break
        }
    }

    // MARK: - Start / stop

    /// Stop every engine without touching the run status. Callers are
    /// responsible for updating status afterwards if needed.
    private func stopEngines() {
        clickEngine.stop(); jiggleEngine.stop(); wakeLockEngine.stop()
        antiAFKEngine.stop(); playbackEngine.stop(); keyEngine.stop()
    }

    /// The mode actually running right now, not the one last shown in the UI
    /// (`lastMode`, which follows the last view opened). Nil when no engine is
    /// running.
    private var activeMode: AutomationMode? {
        if clickEngine.isRunning { return .clicker }
        if jiggleEngine.active { return .jiggler }
        if wakeLockEngine.isActive { return .wakeLock }
        if antiAFKEngine.active { return .antiAFK }
        if keyEngine.isRunning { return .keyboard }
        if playbackEngine.isRunning { return startedMode == .macro ? .macro : .recorder }
        return nil
    }
    /// Update the last-used mode and persist it so both surfaces reopen on it.
    private func setLastMode(_ mode: AutomationMode) {
        lastMode = mode
        if store.settings.prefs.lastMode != mode.rawValue {
            store.setPref("lastMode", .string(mode.rawValue))
        }
    }

    /// Check (and prompt for, if needed) Accessibility for a mode that needs it.
    /// Modes that do not require it (wakeLock) pass through silently.
    private func requireAccessibility(for mode: AutomationMode) -> Bool {
        let descriptor = Self.descriptor(for: mode)
        guard descriptor.needsAccessibility else { return true }
        guard permissions.accessibilityTrusted(promptIfNeeded: true) else {
            emitPermissions()
            broadcast(.error(message: descriptor.permissionMessage!))
            return false
        }
        return true
    }

    /// Record that a mode's run has begun: last-used mode, outside Simple mode,
    /// plus running status.
    /// A run started from fiddle's own UI is the user choosing that mode and
    /// its configuration on screen, so the hotkeys may start it from now on.
    private func began(_ mode: AutomationMode, fromUI: Bool) {
        if fromUI { store.trustForHotkeys(mode) }
        startedMode = mode
        if !inSimpleMode { setLastMode(mode) }
        setStatus(.running)
    }

    private func start(mode: AutomationMode, config: Config, fromUI: Bool = false) {
        // Never run engines while the recorder tap is armed: even with
        // synthesized events tagged and filtered, a recording session mixing
        // live engine output makes no sense. End and persist it first.
        if clickRecorder.isRecording { endRecording() }
        saveConfig(mode: mode, config: toSave(config))
        stopEngines()
        // Everything is stopped now; say so before the guards below can bail.
        // Without this, an early return (permission denied, empty recording,
        // missing macro) leaves the LED and toggleStartStop stuck on Running
        // with nothing running.
        setStatus(.idle)
        switch mode {
        case .clicker:
            // Posting synthetic clicks requires Accessibility.
            guard requireAccessibility(for: .clicker) else { return }
            guard case .clicker(let clickerConfig) = config else { return }
            if clickerConfig.position == .fixed,
               !Self.pointsWithinDisplays([CGPoint(x: clickerConfig.x, y: clickerConfig.y)]) {
                broadcast(.error(message: "The saved fixed position is outside the connected displays. Pick it again."))
                return
            }
            clickEngine.start(config: clickerConfig)
            began(.clicker, fromUI: fromUI)
        case .jiggler:
            // Nudges are posted as real mouseMoved events, which macOS silently
            // discards without Accessibility; without this guard the LED shows
            // Running while the cursor never moves.
            guard requireAccessibility(for: .jiggler) else { return }
            guard case .jiggler(let jigglerConfig) = config else { return }
            jiggleEngine.start(config: jigglerConfig)
            began(.jiggler, fromUI: fromUI)
        case .wakeLock:
            guard requireAccessibility(for: .wakeLock) else { return }
            guard case .wakeLock(let wl) = config else { return }
            // Both toggles off would show Running while holding no assertion.
            guard wl.keepDisplayAwake || wl.keepSystemAwake else {
                broadcast(.error(message: "Turn on at least one wake option first."))
                return
            }
            wakeLockEngine.start(config: wl)
            began(.wakeLock, fromUI: fromUI)
        case .antiAFK:
            guard requireAccessibility(for: .antiAFK) else { return }
            guard case .antiAFK(let a) = config else { return }
            antiAFKEngine.start(config: a)
            began(.antiAFK, fromUI: fromUI)
        case .recorder:
            // Playback synthesizes clicks, so it needs Accessibility too.
            guard requireAccessibility(for: .recorder) else { return }
            guard case .recorder(let recorderConfig) = config else { return }
            let events = store.settings.recording
            guard !events.isEmpty else {
                broadcast(.error(message: "Record some clicks before playing."))
                return
            }
            guard Self.pointsWithinDisplays(events.map { CGPoint(x: $0.x, y: $0.y) }) else {
                broadcast(.error(message: "This recording was made on a different display arrangement. Record it again."))
                return
            }
            playbackEngine.start(events: events, config: recorderConfig)
            began(.recorder, fromUI: fromUI)
        case .macro:
            guard requireAccessibility(for: .macro) else { return }
            guard case .macro(let macroConfig) = config else { return }
            guard let macro = store.settings.macros.first(where: { $0.id == macroConfig.macroId }) else {
                broadcast(.error(message: "That macro was not found."))
                return
            }
            let events = MacroCompiler.compile(macro.steps)
            guard !events.isEmpty else {
                broadcast(.error(message: "That macro has no steps to play."))
                return
            }
            guard Self.pointsWithinDisplays(events.map { CGPoint(x: $0.x, y: $0.y) }) else {
                broadcast(.error(message: "That macro clicks outside the connected displays."))
                return
            }
            playbackEngine.start(events: events, config: RecorderConfig(repeat: macroConfig.repeat, times: macroConfig.times))
            // Remember which macro ran so the Start/Stop hotkey and menu-bar
            // toggle can replay it; config(for: .macro) reads this back.
            if store.settings.prefs.lastMacroId != macroConfig.macroId {
                store.setPref("lastMacroId", .string(macroConfig.macroId))
            }
            began(.macro, fromUI: fromUI)
        case .keyboard:
            guard requireAccessibility(for: .keyboard) else { return }
            guard case .keyboard(let kb) = config else { return }
            guard let shortcut = HotkeyCombo.parse(kb.combo) else {
                broadcast(.error(message: "Pick a key to press first."))
                return
            }
            keyEngine.start(keyCode: CGKeyCode(shortcut.carbonKeyCode),
                            flags: KeyboardSynthesis.flags(from: shortcut.modifiers),
                            intervalMs: kb.intervalMs, repeat: kb.repeat, times: kb.times)
            began(.keyboard, fromUI: fromUI)
        }
    }

    private func stopAll() {
        // The recorder's tap is not an "engine", but stop and panic must halt
        // it too; otherwise the system-wide tap keeps capturing after a panic.
        if clickRecorder.isRecording { endRecording() }
        stopEngines()
        setStatus(.idle)
    }

    /// Start `hotkeyRun`, or stop if already running. Used by the
    /// Start/Stop hotkey, which nobody watches, so it only starts a mode the
    /// user has started from fiddle's UI (see TrustState).
    func toggleStartStop() {
        let run = hotkeyRun
        if status == .running {
            stopAll()
        } else if hotkeyMayStart(run.mode) {
            start(mode: run.mode, config: run.config)
        }
    }

    /// What the Start/Stop hotkey starts: the last mode, as it is set. In Simple
    /// mode, what START sends there: clicks at the cursor by the rate, until
    /// stopped, or the jiggler.
    var hotkeyRun: (mode: AutomationMode, config: Config) {
        guard inSimpleMode else { return (lastMode, config(for: lastMode)) }
        guard store.settings.prefs.simpleMode != AutomationMode.jiggler.rawValue else { return (.jiggler, config(for: .jiggler)) }
        var clicker = store.settings.clicker
        clicker.intervalMs = Self.interval(at: Double(clicker.rate), per: clicker.rateUnit)
        (clicker.repeat, clicker.position) = (.until, .current)
        return (.clicker, .clicker(clicker))
    }

    /// Whether a hotkey may start this mode; if not, say why. Settings adopted
    /// without a valid seal can hold a planted macro, recording, or config,
    /// and nothing the user saw on screen chose it.
    private func hotkeyMayStart(_ mode: AutomationMode) -> Bool {
        guard store.isTrustedForHotkeys(mode) else {
            NSSound.beep()
            broadcast(.error(message: "Start \(Self.modeLabel(mode)) once from the fiddle window before using a hotkey to start it."))
            return false
        }
        guard unverifiedItem(mode: mode, config: config(for: mode)) == nil else {
            NSSound.beep()
            broadcast(.error(message: "Play this from the fiddle window first: it came from settings fiddle could not verify."))
            return false
        }
        return true
    }

    private func setStatus(_ newStatus: RunStatus) {
        if newStatus == .running && status != .running {
            logActivity("Started \(Self.modeLabel(startedMode))")
        } else if newStatus == .idle && status == .running {
            logActivity("Stopped")
        }
        status = newStatus
        menuState?.status = newStatus
        broadcast(.status(newStatus))
    }

    // MARK: - Hotkeys

    private func configureHotkeys() {
        #if DEBUG
        // The XCTest host's store is a throwaway, but its hotkeys are those of
        // the installed app, so it leaves them alone.
        if store.isScratch, hotkeys.areReal { return }
        #endif
        // A press is acted on only while every stored binding still matches
        // the sealed copy; panic always stops everything regardless.
        hotkeys.onStartStop = { [weak self] in if self?.reconcileHotkeys() == true { self?.hotkeyStartStop() } }
        hotkeys.onToggleJiggler = { [weak self] in if self?.reconcileHotkeys() == true { self?.hotkeyToggleJiggler() } }
        hotkeys.onPickPosition = { [weak self] in if self?.reconcileHotkeys() == true { self?.beginPick() } }
        hotkeys.onPanic = { [weak self] in self?.panic(); self?.reconcileHotkeys() }
        let trusted = store.trust.bindings
        hotkeys.register(trusted: trusted)
        store.recordHotkeyBindings(HotkeyManager.expectedTokens(trusted: trusted))
        hotkeys.observeStoredBindings { [weak self] in self?.reconcileHotkeys() }
    }

    /// Put back any stored binding that no longer matches the sealed copy and
    /// tell the user. Returns true when nothing had to be put back.
    @discardableResult
    private func reconcileHotkeys() -> Bool {
        let changed = hotkeys.reconcile(trusted: store.trust.bindings)
        guard !changed.isEmpty else { return true }
        emitHotkeys()
        broadcast(.error(message: Self.hotkeysPutBackMessage(changed)))
        tellHotkeysWerePutBack(changed)
        return false
    }

    /// Put back since the user was last told.
    private var untoldHotkeys: [HotkeyAction] = []

    /// One alert for everything put back so far, from the run loop, so that it
    /// waits for any other alert to close. Until then fiddle keeps putting
    /// back whatever is changed.
    private func tellHotkeysWerePutBack(_ actions: [HotkeyAction]) {
        let isWaiting = !untoldHotkeys.isEmpty
        untoldHotkeys += actions.filter { !untoldHotkeys.contains($0) }
        guard !isWaiting else { return }
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let message = Self.hotkeysPutBackMessage(self.untoldHotkeys)
                self.untoldHotkeys = []
                self.alert(Question(title: "Hotkeys were changed", text: message))
            }
        }
    }

    private func setHotkey(action: HotkeyAction, combo: String) {
        guard let shortcut = HotkeyCombo.parse(combo) else {
            broadcast(.error(message: "That key combination is not supported."))
            emitHotkeys()   // revert the keycap to the real binding
            return
        }
        guard HotkeyCombo.isAcceptableGlobalHotkey(shortcut) else {
            broadcast(.error(message: "Add Command, Control, or Option (or use a function key); otherwise the key would stop working in every app."))
            emitHotkeys()
            return
        }
        // Refuse a combo already bound to another action. The package fires
        // every matching handler on one press, and a later rebind of either
        // action unregisters the shared Carbon hotkey out from under the
        // other; worst case the panic key dies until relaunch.
        let allActions: [HotkeyAction] = [.startStop, .toggleJiggler, .pickPosition, .panic]
        if let taken = allActions.first(where: { $0 != action && hotkeys.shortcut(for: $0) == shortcut }) {
            broadcast(.error(message: "That key is already bound to \(Self.hotkeyLabel(taken))."))
            emitHotkeys()
            return
        }
        // Undo any outside change to the other bindings first, so only the one
        // the user chose here is sealed, and seal it before it is stored.
        reconcileHotkeys()
        if let token = HotkeyCombo.string(from: shortcut) {
            store.recordHotkeyBinding(action.rawValue, token: token)
        }
        hotkeys.reconcile(trusted: store.trust.bindings)
        emitHotkeys()
    }

    private static func hotkeyLabel(_ action: HotkeyAction) -> String {
        switch action {
        case .startStop:     return "Start / Stop"
        case .toggleJiggler: return "Toggle Jiggler"
        case .pickPosition:  return "Pick Position"
        case .panic:         return "Panic"
        }
    }

    /// Push the current bindings so the web keycaps reflect persisted state.
    private func emitHotkeys(to sink: EngineEventSink? = nil) {
        send(.hotkeys(bindings: hotkeys.currentTokens()), to: sink)
    }

    private func hotkeyStartStop() {
        toggleStartStop()
    }

    private func hotkeyToggleJiggler() {
        if activeMode == .jiggler {
            stopAll()
        } else if hotkeyMayStart(.jiggler) {
            start(mode: .jiggler, config: config(for: .jiggler))
        }
    }

    private func panic() {
        stopAll()
        logActivity("Panic: all automation halted", level: "warn")
        picker.cancel()
    }

    // MARK: - Position picker

    private func beginPick(purpose: String? = nil) {
        guard permissions.accessibilityTrusted(promptIfNeeded: true) else {
            emitPermissions()
            return
        }
        pickPurpose = purpose
        picker.begin()
        // Tap creation can fail (permission granted mid-session takes effect
        // at relaunch); the form is already waiting for positionPicked, so
        // never leave it hanging silently.
        guard picker.isPicking else {
            pickPurpose = nil
            broadcast(.error(message: "Position picking could not start. If you just changed permissions, quit and relaunch fiddle."))
            return
        }
    }

    private func handlePicked(x: Int, y: Int) {
        if pickPurpose != "step" {
            var clicker = store.settings.clicker
            clicker.x = x
            clicker.y = y
            clicker.position = .fixed
            store.setClicker(clicker)
        }
        broadcast(.positionPicked(x: x, y: y, purpose: pickPurpose))
        pickPurpose = nil
        logActivity("Position picked (\(x), \(y))")
    }

    // MARK: - Permissions

    private func emitPermissions(to sink: EngineEventSink? = nil) {
        send(.permissions(
            accessibility: permissions.accessibilityTrusted(),
            inputMonitoring: permissions.inputMonitoringGranted()
        ), to: sink)
    }

    /// Re-poll permission state and update the UI. Called when the app regains
    /// focus, since the user may have just toggled access in System Settings.
    func recheckPermissions() {
        emitPermissions()
        // Engines that post events silently no-op once Accessibility is
        // revoked: the timer keeps firing and the LED shows Running while
        // nothing happens. Stop honestly instead.
        if let activeMode, Self.descriptor(for: activeMode).needsAccessibility, !permissions.accessibilityTrusted() {
            stopAll()
            broadcast(.error(message: "Accessibility permission was revoked, so automation was stopped."))
        }
    }

    private func openSettings(_ pane: SettingsPane) {
        switch pane {
        case .accessibility:   permissions.openAccessibilitySettings()
        case .inputMonitoring: permissions.openInputMonitoringSettings()
        }
    }

    // MARK: - Settings

    /// Push the full saved state. Scoped to the surface whose `ready` asked for
    /// it; one surface booting must not re-render (and re-fit) the other.
    private func pushInitialState(to sink: EngineEventSink? = nil) {
        // .macro is not saved (see FOLLOWUP.md); its session value follows below.
        // Enum declaration order (clicker, jiggler, wakeLock, antiAFK, recorder,
        // macro, keyboard) with macro filtered out yields the same send order
        // as the six explicit calls this replaced.
        for mode in AutomationMode.allCases where Self.descriptor(for: mode).pushesInitialConfig {
            send(.config(mode: mode, config: config(for: mode)), to: sink)
        }
        if let macroPlayer { send(.config(mode: .macro, config: .macro(macroPlayer)), to: sink) }
        emitPermissions(to: sink)
        send(prefsEvent(), to: sink)
        emitHotkeys(to: sink)
        emitRecording(to: sink)
        emitMacros(to: sink)
        emitProfiles(to: sink)
        // A page can load while an engine is already running (it is created when
        // its surface opens; hotkeys work without one). Without this it shows
        // Idle and its flame would restart instead of stop.
        send(.status(status), to: sink)
        send(.activity(list: activity.entries), to: sink)
    }

    private var inSimpleMode: Bool { store.settings.prefs.interfaceMode == "simple" }

    /// What to save of a config from a page. All that Simple mode shows of the
    /// clicker is its rate, so the interval, repeat count and position stay as
    /// they were set in Advanced.
    private func toSave(_ config: Config) -> Config {
        guard inSimpleMode, case .clicker(let shown) = config else { return config }
        var clicker = store.settings.clicker
        (clicker.rate, clicker.rateUnit) = (shown.rate, shown.rateUnit)
        return .clicker(clicker)
    }

    /// Persist a config edit. Returns false when the (mode, config) shapes do
    /// not match and nothing was saved.
    @discardableResult
    private func saveConfig(mode: AutomationMode, config: Config) -> Bool {
        switch (mode, config) {
        case (.clicker, .clicker(let clickerConfig)): store.setClicker(clickerConfig)
        case (.jiggler, .jiggler(let jigglerConfig)): store.setJiggler(jigglerConfig)
        case (.wakeLock, .wakeLock(let wl)): store.setWakeLock(wl)
        case (.antiAFK, .antiAFK(let a)):    store.setAntiAFK(a)
        case (.recorder, .recorder(let rc)): store.setRecorder(rc)
        case (.keyboard, .keyboard(let kb)): store.setKeyboard(kb)
        case (.macro, _):
            // Macro repeat/times are deliberately session-only; persisting them is
            // a deferred settings-schema decision. See FOLLOWUP.md.
            return false
        default: return false   // (mode, config) shape mismatch
        }
        return true
    }

    /// The current prefs as a single Event, the same shape every prefs push
    /// uses (initial state, profile apply, live pref edits).
    private func prefsEvent() -> Event {
        let p = store.settings.prefs
        return .prefs(launchAtLogin: LoginItem.isEnabled, menuBarOnly: p.menuBarOnly, soundOnClick: p.soundOnClick, skin: p.skin, device: p.device, interfaceMode: p.interfaceMode, lastMode: p.lastMode, simpleMode: p.simpleMode)
    }

    private func config(for mode: AutomationMode) -> Config {
        switch mode {
        case .clicker:  return .clicker(store.settings.clicker)
        case .jiggler:  return .jiggler(store.settings.jiggler)
        case .wakeLock: return .wakeLock(store.settings.wakeLock)
        case .antiAFK:  return .antiAFK(store.settings.antiAFK)
        case .recorder: return .recorder(store.settings.recorder)
        case .macro:    return .macro(MacroConfig(macroId: store.settings.prefs.lastMacroId, repeat: .until, times: 1))
        case .keyboard: return .keyboard(store.settings.keyboard)
        }
    }

    /// Force-stop everything, e.g. on app termination.
    func shutdown() {
        stopEngines()
        clickRecorder.stop()
        picker.cancel()
    }

    // MARK: - Recorder

    private func beginRecording() {
        guard permissions.inputMonitoringGranted() else {
            permissions.requestInputMonitoring()
            emitPermissions()
            broadcast(.error(message: "Input Monitoring permission is required to record. Grant it in System Settings, then relaunch."))
            return
        }
        // Stopping a running engine here must go through stopAll so the run
        // status follows; a bare engine stop leaves the LED stuck on Running.
        if status == .running {
            stopAll()
        } else {
            playbackEngine.stop()
        }
        clickRecorder.start()
        // Tap creation can fail even with the permission reported granted
        // (granting Input Monitoring mid-session takes effect at relaunch).
        // Never tell the UI a recording is active when no tap exists.
        guard clickRecorder.isRecording else {
            broadcast(.error(message: "Recording could not start. If you just granted Input Monitoring, quit and relaunch fiddle."))
            emitRecording()
            return
        }
        broadcast(.recording(active: true, steps: RecordedSequence.displaySteps(store.settings.recording)))
    }

    private func endRecording() {
        // A recordStop that arrives while nothing is recording must not touch
        // the saved recording; the recorder's buffer could otherwise resurrect
        // a recording the user already cleared.
        guard clickRecorder.isRecording else {
            emitRecording()
            return
        }
        let events = clickRecorder.stop()
        store.setRecording(events)
        logActivity("Recording saved (\(events.count) steps)")
        emitRecording()
    }

    private func clearRecording() {
        clickRecorder.stop()
        store.setRecording([])
        emitRecording()
    }

    private func emitRecording(to sink: EngineEventSink? = nil) {
        send(.recording(active: false, steps: RecordedSequence.displaySteps(store.settings.recording)), to: sink)
    }

    // MARK: - Macros

    /// Total step budget across the whole macro library, matching
    /// `ClickRecorder.maxEvents`. The recording that seeds a macro is capped at
    /// the same size, so a macro library should not be able to exceed it either.
    static let maxMacroSteps = 10_000

    /// Truncate a macro library to a total step budget, dropping later steps
    /// first. Macros are kept in order; earlier macros keep all their steps
    /// until the budget is exhausted, the macro that crosses the budget is cut
    /// to whatever remains, and every macro after that keeps its (possibly
    /// zero) remaining budget. Macros themselves are never dropped, only steps.
    static func capped(_ macros: [Macro], budget: Int = FiddleController.maxMacroSteps) -> (macros: [Macro], truncated: Bool) {
        var remaining = budget
        var truncated = false
        var out: [Macro] = []
        out.reserveCapacity(macros.count)
        for macro in macros {
            if macro.steps.count <= remaining {
                out.append(macro)
                remaining -= macro.steps.count
            } else {
                var cut = macro
                cut.steps = Array(macro.steps.prefix(max(0, remaining)))
                out.append(cut)
                remaining = 0
                truncated = true
            }
        }
        return (out, truncated)
    }

    private func saveMacros(_ macros: [Macro]) {
        let (capped, truncated) = Self.capped(macros)
        store.setMacros(capped)
        emitMacros()
        if truncated {
            broadcast(.error(message: "Macros are limited to 10,000 steps in total. The extra steps were not saved."))
        }
    }

    private func emitMacros(to sink: EngineEventSink? = nil) {
        send(.macros(list: store.settings.macros), to: sink)
    }

    // MARK: - Profiles

    private func saveProfiles(_ profiles: [Profile]) {
        store.setProfiles(profiles)
        emitProfiles()
    }

    private func emitProfiles(to sink: EngineEventSink? = nil) {
        send(.profiles(list: store.settings.profiles), to: sink)
    }

    private func applyProfile(_ id: String) {
        guard var p = store.settings.profiles.first(where: { $0.id == id }) else {
            broadcast(.error(message: "That profile was not found."))
            return
        }
        if startupNoticesPending {
            presentStartupNotices()
            if startupNoticesPending { return }
        }
        if store.isUnverifiedProfile(id) {
            let configs = [Config.clicker(p.clicker), .keyboard(p.keyboard), .jiggler(p.jiggler), .antiAFK(p.antiAFK), .wakeLock(p.wakeLock)]
            let device = Self.modeLabel(p.device == "keyboard" ? .keyboard : .clicker)
            let values = (configs.map(Self.describe) + ["Switch to the \(device)."]).map { "\u{2022} " + $0 }.joined(separator: "\n")
            guard alert(Question(title: "Apply unverified profile?",
                                 text: "This profile came from settings fiddle could not verify, so another program may have planted or changed it. Applying it sets:\n\n\(values)",
                                 name: p.name, confirm: "Apply")) else { return }
            p.clicker = Self.asDescribed(p.clicker)
            p.keyboard = Self.asDescribed(p.keyboard)
            store.update { settings in settings.profiles = settings.profiles.map { $0.id == id ? p : $0 } }
            store.confirmProfile(id)
            emitProfiles()
        }
        store.update { settings in
            settings.clicker = p.clicker
            settings.jiggler = p.jiggler
            settings.wakeLock = p.wakeLock
            settings.antiAFK = p.antiAFK
            settings.keyboard = p.keyboard
            settings.prefs.device = p.device
        }
        // The start hotkey follows the window, where the device decides between
        // these two modes. A run in progress stays the last mode.
        if status != .running, lastMode == .clicker || lastMode == .keyboard {
            setLastMode(p.device == "keyboard" ? .keyboard : .clicker)
        }
        // Re-push so the UI reflects the applied profile.
        broadcast(.config(mode: .clicker, config: .clicker(p.clicker)))
        broadcast(.config(mode: .jiggler, config: .jiggler(p.jiggler)))
        broadcast(.config(mode: .wakeLock, config: .wakeLock(p.wakeLock)))
        broadcast(.config(mode: .antiAFK, config: .antiAFK(p.antiAFK)))
        broadcast(.config(mode: .keyboard, config: .keyboard(p.keyboard)))
        broadcast(prefsEvent())
        // A running engine snapshotted its config at start() and never sees the
        // store update above. Restart the running mode so the run actually uses
        // the profile the user just applied. Recorder and macro runs do not take
        // profile values, so they keep running untouched. The restart goes
        // through unverifiedItem like any other start, so settings the user has
        // not confirmed still get their prompt even inside a profile apply.
        if status == .running, let mode = activeMode, ![.recorder, .macro].contains(mode) {
            if let item = unverifiedItem(mode: mode, config: config(for: mode)) {
                guard alert(item.question) else { return }
                item.confirm()
            }
            start(mode: mode, config: config(for: mode))
        }
        // Only values the user actually saw and accepted count as reviewed. The
        // prompt above, the unverified-profile alert, or an earlier start covers
        // what this apply set; anything still unverified stays flagged.
        logActivity("Applied profile \(p.name)")
    }

    // MARK: - Activity

    private func logActivity(_ message: String, level: String = "info") {
        broadcast(.log(message: message, level: level))
    }

    static func modeLabel(_ mode: AutomationMode) -> String {
        descriptor(for: mode).label
    }

    /// Whether every Quartz-global point lands on a connected display. Posting
    /// an off-screen point gets pinned to a display edge by the WindowServer
    /// and clicks whatever UI lives there, so stale multi-display recordings
    /// and fixed positions are refused instead.
    private static func pointsWithinDisplays(_ points: [CGPoint]) -> Bool {
        guard let primary = NSScreen.screens.first else { return false }
        let maxY = primary.frame.maxY
        // AppKit frames are bottom-left global; flip to Quartz top-left. The
        // 1pt outset tolerates cursor coordinates rounded onto the edge.
        let quartzFrames = NSScreen.screens.map { screen in
            CGRect(x: screen.frame.minX, y: maxY - screen.frame.maxY,
                   width: screen.frame.width, height: screen.frame.height)
                .insetBy(dx: -1, dy: -1)
        }
        return points.allSatisfy { point in quartzFrames.contains { $0.contains(point) } }
    }

    /// Is the Quartz point over one of fiddle's own windows, z-order aware?
    /// Used to drop the user's own Record/Stop clicks from the recording.
    /// Pure frame containment would also exclude clicks on OTHER apps'
    /// windows stacked in front of fiddle's, silently losing recorded steps,
    /// so the topmost on-screen window at the point decides.
    private func pointInsideAppWindow(_ point: CGPoint) -> Bool {
        // Cheap pre-check: if the point is not inside any of our own windows'
        // frames, no z-order can make it ours; skip the whole-desktop window
        // query (which scales with every window in the session, per recorded
        // event). Points inside our frames still need the real z-order answer
        // below, because another app's window may be stacked in front of ours.
        let maxY = NSScreen.screens.first?.frame.maxY ?? 0
        let insideOurFrame = NSApp.windows.contains { w in
            guard w.isVisible else { return false }
            let f = w.frame
            return CGRect(x: f.minX, y: maxY - f.maxY, width: f.width, height: f.height).contains(point)
        }
        if !insideOurFrame { return false }

        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let myPid = pid_t(ProcessInfo.processInfo.processIdentifier)
        for info in list {   // front-to-back order; bounds are Quartz global
            guard
                let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDict),
                (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                bounds.contains(point)
            else { continue }
            return (info[kCGWindowOwnerPID as String] as? pid_t) == myPid
        }
        return false
    }
}
