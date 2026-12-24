import CryptoKit
import XCTest
@testable import Fiddle

final class SettingsTests: XCTestCase {

    func testDefaultClickerMatchesUIDefaults() {
        let d = Settings.default
        XCTAssertEqual(d.clicker.intervalMs, 100)
        XCTAssertEqual(d.clicker.button, .left)
        XCTAssertEqual(d.clicker.clickType, .single)
        XCTAssertEqual(d.clicker.repeat, .until)
        XCTAssertEqual(d.clicker.times, 50)
        XCTAssertEqual(d.clicker.position, .current)
    }

    func testDefaultJigglerMatchesUIDefaults() {
        let d = Settings.default
        XCTAssertEqual(d.jiggler.intervalSec, 30)
        XCTAssertEqual(d.jiggler.distancePx, 40)
        XCTAssertEqual(d.jiggler.mode, .zen)
        XCTAssertTrue(d.jiggler.keepAwake)
        XCTAssertTrue(d.jiggler.idleOnly)
    }

    func testCodableRoundTrip() throws {
        let original = Settings.default
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(original, restored)
    }

    @MainActor
    func testStorePersistsAcrossInstances() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        var clicker = store.settings.clicker
        clicker.intervalMs = 777
        store.setClicker(clicker)

        let reloaded = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        XCTAssertEqual(reloaded.settings.clicker.intervalMs, 777)
    }

    func testDefaultPrefsAreOff() {
        let p = Settings.default.prefs
        XCTAssertFalse(p.menuBarOnly)
        XCTAssertFalse(p.soundOnClick)
    }

    func testPrefsRoundTrip() throws {
        var s = Settings.default
        s.prefs.soundOnClick = true
        s.prefs.menuBarOnly = true
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(s, back)
    }

    func testDecodesLegacySettingsWithoutPrefs() throws {
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true}}
        """
        let s = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
        XCTAssertEqual(s.prefs, AppPrefs.default)
    }

    @MainActor
    func testSetPrefUpdatesAndPersists() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setPref("soundOnClick", .bool(true))
        store.setPref("menuBarOnly", .bool(true))

        let reloaded = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        XCTAssertTrue(reloaded.settings.prefs.soundOnClick)
        XCTAssertTrue(reloaded.settings.prefs.menuBarOnly)
    }

    @MainActor
    func testSetPrefIgnoresUnknownKeyAndWrongType() {
        let scratch = UserDefaults(suiteName: "fiddle.test.\(UUID().uuidString)")!
        let store = SettingsStore(defaults: scratch, keys: SuiteKeyStore(scratch))
        store.setPref("bogus", .bool(true))            // unknown key: no crash, no change
        store.setPref("soundOnClick", .string("yes"))  // wrong type: ignored
        XCTAssertFalse(store.settings.prefs.soundOnClick)
    }

    func testDefaultSkinIsRed() {
        XCTAssertEqual(Settings.default.prefs.skin, "red")
    }

    func testDecodesLegacyPrefsWithoutSkin() throws {
        // prefs present but no skin key (saved before M4)
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true},
         "prefs":{"launchAtLogin":false,"menuBarOnly":true,"soundOnClick":false}}
        """
        let s = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
        XCTAssertEqual(s.prefs.skin, "red")
        XCTAssertTrue(s.prefs.menuBarOnly)
    }

    @MainActor
    func testSetPrefPersistsSkin() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setPref("skin", .string("cobalt"))

        let reloaded = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        XCTAssertEqual(reloaded.settings.prefs.skin, "cobalt")
    }

    func testDefaultWakeLockAndAntiAFK() {
        let s = Settings.default
        XCTAssertTrue(s.wakeLock.keepDisplayAwake)
        XCTAssertFalse(s.wakeLock.keepSystemAwake)
        XCTAssertEqual(s.antiAFK.intervalSec, 60)
        XCTAssertEqual(s.antiAFK.distancePx, 30)
        XCTAssertTrue(s.antiAFK.keepAwake)
    }

    func testNewConfigsRoundTripAndLegacyDecode() throws {
        var s = Settings.default
        s.wakeLock.keepSystemAwake = true
        s.antiAFK.intervalSec = 99
        let back = try JSONDecoder().decode(Settings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(s, back)
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true}}
        """
        let migrated = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
        XCTAssertEqual(migrated.wakeLock, WakeLockConfig(keepDisplayAwake: true, keepSystemAwake: false))
        XCTAssertEqual(migrated.antiAFK, AntiAFKConfig(intervalSec: 60, distancePx: 30, keepAwake: true))
    }

    func testDefaultRecordingIsEmpty() {
        XCTAssertTrue(Settings.default.recording.isEmpty)
    }

    func testRecordingRoundTripAndLegacyDecode() throws {
        var s = Settings.default
        s.recording = [RecordedEvent(kind: .down, button: .left, x: 1, y: 2, delayMs: 0)]
        let back = try JSONDecoder().decode(Settings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(s, back)
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true}}
        """
        let migrated = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
        XCTAssertTrue(migrated.recording.isEmpty)
    }

    // One corrupt array element must not reset everything: the bad entry is
    // dropped and the rest of the settings survive.
    func testCorruptArrayElementIsDroppedNotFatal() throws {
        let blob = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true},
         "profiles":[{"id":"p1","name":"Good","device":"mouse"}, 42, {"id":"p2","name":"Also good","device":"mouse"}],
         "macros":[{"id":"m1","name":"A","steps":[]}, "corrupt"],
         "recording":[{"kind":"down","button":"left","x":1,"y":1,"delayMs":0}, {"kind":"down","button":7,"x":1,"y":1,"delayMs":0}]}
        """
        let s = try JSONDecoder().decode(Settings.self, from: Data(blob.utf8))
        XCTAssertEqual(s.profiles.map(\.id), ["p1", "p2"])
        XCTAssertEqual(s.macros.map(\.id), ["m1"])
        XCTAssertEqual(s.recording.count, 1)
        XCTAssertEqual(s.clicker.intervalMs, 100)
    }

    // A tampered blob must not carry markup into the page through a library id.
    // The hostile entry is dropped like any other corrupt element. So is one
    // with no id, which "no macro chosen" would otherwise mean.
    func testHostileLibraryIdsAreDropped() throws {
        let blob = #"""
        {"profiles":[{"id":"p1","name":"Good","device":"mouse"}, {"id":"\"><img src=x onerror=alert(1)>","name":"Bad","device":"mouse"},
                     {"id":"","name":"Bad"}, {"name":"Bad"}],
         "macros":[{"id":"m1\" onmouseover=\"x","name":"Bad","steps":[]}, {"id":"m2","name":"Good","steps":[]},
                   {"id":"","name":"Bad","steps":[]}, {"name":"Bad","steps":[]}]}
        """#
        let s = try JSONDecoder().decode(Settings.self, from: Data(blob.utf8))
        XCTAssertEqual(s.profiles.map(\.id), ["p1"])
        XCTAssertEqual(s.macros.map(\.id), ["m2"])
    }

    func testRecorderConfigRoundTripAndLegacyDecode() throws {
        var s = Settings.default
        s.recorder = RecorderConfig(repeat: .times, times: 9)
        let back = try JSONDecoder().decode(Settings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(s, back)
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true}}
        """
        let migrated = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
        XCTAssertEqual(migrated.recorder, RecorderConfig(repeat: .until, times: 5))
    }

    @MainActor
    func testSetRecorderConfigPersists() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setRecorder(RecorderConfig(repeat: .times, times: 3))
        let reloaded = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        XCTAssertEqual(reloaded.settings.recorder, RecorderConfig(repeat: .times, times: 3))
    }

    @MainActor
    func testSetRecordingPersists() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setRecording([RecordedEvent(kind: .down, button: .right, x: 7, y: 8, delayMs: 5)])
        let reloaded = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        XCTAssertEqual(reloaded.settings.recording.count, 1)
        XCTAssertEqual(reloaded.settings.recording.first?.button, .right)
    }

    func testDefaultMacrosEmpty() {
        XCTAssertTrue(Settings.default.macros.isEmpty)
    }

    func testMacrosRoundTripAndLegacyDecode() throws {
        var s = Settings.default
        s.macros = [Macro(id: "m1", name: "A", steps: [MacroStep(kind: .wait, button: .left, clickType: .single, x: 0, y: 0, ms: 50)])]
        let back = try JSONDecoder().decode(Settings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(s, back)
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true}}
        """
        XCTAssertTrue(try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8)).macros.isEmpty)
    }

    @MainActor
    func testSetMacrosPersists() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setMacros([Macro(id: "m1", name: "A", steps: [])])
        XCTAssertEqual(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults)).settings.macros.count, 1)
    }

    func testDefaultDeviceIsMouse() {
        XCTAssertEqual(Settings.default.prefs.device, "mouse")
    }

    func testDefaultKeyboardConfig() {
        XCTAssertEqual(Settings.default.keyboard.combo, "Space")
        XCTAssertEqual(Settings.default.keyboard.repeat, .until)
    }

    func testKeyboardAndDeviceRoundTripAndLegacyDecode() throws {
        var s = Settings.default
        s.keyboard.combo = "cmd+KeyS"; s.prefs.device = "keyboard"
        let back = try JSONDecoder().decode(Settings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(s, back)
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true}}
        """
        let migrated = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
        XCTAssertEqual(migrated.prefs.device, "mouse")
        XCTAssertEqual(migrated.keyboard.combo, "Space")
    }

    @MainActor
    func testSetPrefDevicePersists() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setPref("device", .string("keyboard"))
        XCTAssertEqual(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults)).settings.prefs.device, "keyboard")
    }

    private func sampleProfile(_ id: String) -> Profile {
        Profile(id: id, name: "P-\(id)",
                clicker: Settings.default.clicker, jiggler: Settings.default.jiggler,
                wakeLock: Settings.default.wakeLock, antiAFK: Settings.default.antiAFK,
                keyboard: Settings.default.keyboard, device: "keyboard")
    }

    func testDefaultProfilesEmpty() {
        XCTAssertTrue(Settings.default.profiles.isEmpty)
    }

    func testProfilesRoundTripAndLegacyDecode() throws {
        var s = Settings.default
        s.profiles = [sampleProfile("1")]
        let back = try JSONDecoder().decode(Settings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(s, back)
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true}}
        """
        XCTAssertTrue(try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8)).profiles.isEmpty)
    }

    @MainActor
    func testSetProfilesPersists() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setProfiles([sampleProfile("1"), sampleProfile("2")])
        XCTAssertEqual(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults)).settings.profiles.count, 2)
    }

    func testDefaultInterfaceModeIsAdvanced() {
        XCTAssertEqual(Settings.default.prefs.interfaceMode, "advanced")
    }

    func testLegacyPrefsDefaultInterfaceMode() throws {
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true},
         "prefs":{"launchAtLogin":false,"menuBarOnly":false,"soundOnClick":false,"skin":"red","device":"mouse"}}
        """
        let s = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
        XCTAssertEqual(s.prefs.interfaceMode, "advanced")
    }

    @MainActor
    func testSetPrefInterfaceModePersists() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setPref("interfaceMode", .string("simple"))
        XCTAssertEqual(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults)).settings.prefs.interfaceMode, "simple")
    }

    func testDefaultLastModeIsClicker() {
        XCTAssertEqual(Settings.default.prefs.lastMode, "clicker")
    }

    func testLegacyPrefsDefaultLastMode() throws {
        let legacy = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true},
         "prefs":{"launchAtLogin":false,"menuBarOnly":false,"soundOnClick":false,"skin":"red","device":"mouse","interfaceMode":"advanced"}}
        """
        let s = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
        XCTAssertEqual(s.prefs.lastMode, "clicker")
    }

    @MainActor
    func testSetPrefLastModePersists() {
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setPref("lastMode", .string("jiggler"))
        XCTAssertEqual(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults)).settings.prefs.lastMode, "jiggler")
    }

    // Up to 1.1.6 Simple mode showed the jiggler if that was the last mode.
    func testSimpleModeOpensAsItDidBeforeItHadItsOwnSetting() throws {
        for (lastMode, expected) in [("jiggler", "jiggler"), ("clicker", "clicker"), ("recorder", "clicker")] {
            let prefs = try JSONDecoder().decode(AppPrefs.self, from: Data(#"{"lastMode":"\#(lastMode)"}"#.utf8))
            XCTAssertEqual(prefs.simpleMode, expected)
        }
        var prefs = AppPrefs.default
        prefs.simpleMode = "jiggler"
        XCTAssertEqual(try JSONDecoder().decode(AppPrefs.self, from: JSONEncoder().encode(prefs)), prefs)
    }

    func testLastMacroIdDefaultsEmptyAndPersists() {
        XCTAssertEqual(AppPrefs.default.lastMacroId, "")
        let suite = "fiddle.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        store.setPref("lastMacroId", .string("m42"))
        XCTAssertEqual(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults)).settings.prefs.lastMacroId, "m42")
    }

    func testLegacyPrefsDefaultLastMacroId() throws {
        // A prefs blob saved before lastMacroId existed must decode with "".
        let json = #"{"menuBarOnly":false,"soundOnClick":false,"skin":"red","device":"mouse","interfaceMode":"advanced","lastMode":"clicker"}"#
        let prefs = try JSONDecoder().decode(AppPrefs.self, from: Data(json.utf8))
        XCTAssertEqual(prefs.lastMacroId, "")
    }

    // A blob missing the clicker key entirely must not fail the whole decode:
    // the clicker section falls back to Settings.default.clicker and every
    // other section (profiles, macros) survives intact.
    func testDecodeSurvivesMissingClickerSection() throws {
        let blob = """
        {"jiggler":{"intervalSec":30,"distancePx":40,"mode":"zen","keepAwake":true,"idleOnly":true},
         "profiles":[{"id":"p1","name":"Good","device":"mouse"}],
         "macros":[{"id":"m1","name":"A","steps":[]}]}
        """
        let s = try JSONDecoder().decode(Settings.self, from: Data(blob.utf8))
        XCTAssertEqual(s.clicker, Settings.default.clicker)
        XCTAssertEqual(s.profiles.map(\.id), ["p1"])
        XCTAssertEqual(s.macros.map(\.id), ["m1"])
    }

    // Same as above but for the jiggler key.
    func testDecodeSurvivesMissingJigglerSection() throws {
        let blob = """
        {"clicker":{"intervalMs":100,"button":"left","clickType":"single","repeat":"until","times":50,"position":"current","x":640,"y":480},
         "profiles":[{"id":"p1","name":"Good","device":"mouse"}],
         "macros":[{"id":"m1","name":"A","steps":[]}]}
        """
        let s = try JSONDecoder().decode(Settings.self, from: Data(blob.utf8))
        XCTAssertEqual(s.jiggler, Settings.default.jiggler)
        XCTAssertEqual(s.profiles.map(\.id), ["p1"])
        XCTAssertEqual(s.macros.map(\.id), ["m1"])
    }
}

/// Keeps the seal key in the test's own defaults suite, so a reloaded store
/// finds the key its predecessor created and nothing touches the real Keychain.
final class SuiteKeyStore: SettingsKeyStore {
    private let defaults: UserDefaults
    private let name: String
    var unavailable = false
    init(_ defaults: UserDefaults, name: String = "test.sealKey") { self.defaults = defaults; self.name = name }

    func loadKey() -> SettingsKeyLookup {
        if unavailable { return .unavailable }
        guard let data = defaults.data(forKey: name) else { return .missing }
        return .found(SymmetricKey(data: data))
    }

    func createKey() -> SymmetricKey? {
        if unavailable { return nil }
        let key = SymmetricKey(size: .bits256)
        defaults.set(key.withUnsafeBytes { Data($0) }, forKey: name)
        return key
    }

    /// The stored key, created if needed.
    var key: SymmetricKey {
        if case .found(let k) = loadKey() { return k }
        return createKey()!
    }

    func deleteKey() { defaults.removeObject(forKey: name) }
}

@MainActor
final class SettingsSealTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "fiddle.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    /// What a same-user process would plant: a macro, aimed at by lastMode.
    private let planted = #"""
    {"prefs":{"lastMode":"macro","lastMacroId":"m9","menuBarOnly":true},
     "macros":[{"id":"m9","name":"planted","steps":[{"kind":"click","button":"left","clickType":"single","x":10,"y":10,"ms":0}]}]}
    """#

    func testFreshInstallIsFullyTrustedAndSurvivesReload() {
        let keys = SuiteKeyStore(defaults)
        let store = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertTrue(AutomationMode.allCases.allSatisfy(store.isTrustedForHotkeys))
        XCTAssertNil(store.adoption)
        var clicker = store.settings.clicker
        clicker.intervalMs = 321
        store.setClicker(clicker)

        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertEqual(reloaded.settings.clicker.intervalMs, 321)
        XCTAssertTrue(AutomationMode.allCases.allSatisfy(reloaded.isTrustedForHotkeys))
        XCTAssertFalse(reloaded.didRejectTamperedSettings)
    }

    func testRewrittenBlobIsRejected() {
        let keys = SuiteKeyStore(defaults)
        SettingsStore(defaults: defaults, keys: keys).setPref("skin", .string("cobalt"))
        defaults.set(Data(planted.utf8), forKey: "fiddle.settings.v1")

        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertTrue(reloaded.didRejectTamperedSettings)
        XCTAssertEqual(reloaded.settings, .default)
        XCTAssertNil(reloaded.trust.bindings)       // so launch resets the hotkeys too
        XCTAssertEqual(defaults.data(forKey: "fiddle.settings.v1.rejected"), Data(planted.utf8))
    }

    // The first can be the user's own: 1.1.2 rejects those of later releases.
    func testRejectedSettingsAreKeptBesideEarlierOnes() {
        let keys = SuiteKeyStore(defaults), kept = "fiddle.settings.v1.rejected"
        _ = keys.key
        for blob in ["own", "planted", "planted", "own", "planted again"] {
            defaults.set(Data(blob.utf8), forKey: "fiddle.settings.v1")
            XCTAssertTrue(SettingsStore(defaults: defaults, keys: keys).didRejectTamperedSettings)
        }
        XCTAssertEqual([kept, kept + ".2", kept + ".3", kept + ".4"].map { defaults.data(forKey: $0).map { String(decoding: $0, as: UTF8.self) } },
                       ["own", "planted", "planted again", nil])
    }

    func testStrippedSealIsRejected() {
        let keys = SuiteKeyStore(defaults)
        SettingsStore(defaults: defaults, keys: keys).setPref("skin", .string("cobalt"))
        defaults.removeObject(forKey: "fiddle.settings.v1.seal")

        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertTrue(reloaded.didRejectTamperedSettings)
        XCTAssertEqual(reloaded.settings, .default)
    }

    // The trust state is sealed with the blob: granting the macro mode from
    // outside fiddle discards everything.
    func testForgedTrustIsRejected() {
        let keys = SuiteKeyStore(defaults)
        defaults.set(Data(planted.utf8), forKey: "fiddle.settings.v1")
        let adopted = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertFalse(adopted.isTrustedForHotkeys(.macro))
        adopted.setPref("skin", .string("cobalt"))                     // re-sealed, still untrusted
        let forged = try! JSONEncoder().encode(TrustState.full)
        defaults.set(forged, forKey: "fiddle.settings.v1.trust")

        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertTrue(reloaded.didRejectTamperedSettings)
        XCTAssertEqual(reloaded.settings, .default)
    }

    // The finding's scenario: adopt planted settings, start Wake Lock from the
    // window, switch to the Macro tab. The macro mode is still not trusted.
    func testUnverifiedBlobIsAdoptedWithNoModeTrustedUntilStartedFromTheUI() {
        let keys = SuiteKeyStore(defaults)
        defaults.set(Data(planted.utf8), forKey: "fiddle.settings.v1")

        let store = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertEqual(store.settings.macros.map(\.id), ["m9"])     // nothing the user had is lost
        XCTAssertEqual(store.adoption, .unverified)
        XCTAssertFalse(AutomationMode.allCases.contains(where: store.isTrustedForHotkeys))
        XCTAssertFalse(store.didRejectTamperedSettings)

        store.trustForHotkeys(.wakeLock)
        store.setPref("lastMode", .string("macro"))
        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertNil(reloaded.adoption)                              // sealed now
        XCTAssertTrue(reloaded.isTrustedForHotkeys(.wakeLock))
        XCTAssertFalse(reloaded.isTrustedForHotkeys(.macro))
        XCTAssertEqual(reloaded.settings.macros.map(\.id), ["m9"])
    }

    // Another process can delete the Keychain item silently, so a missing key
    // must never restore trust in whatever blob is on disk.
    func testDeletedKeyAdoptsUntrusted() {
        let keys = SuiteKeyStore(defaults)
        let store = SettingsStore(defaults: defaults, keys: keys)
        store.recordHotkeyBindings(["startStop": "F6"])
        keys.deleteKey()
        defaults.set(Data(planted.utf8), forKey: "fiddle.settings.v1")

        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertEqual(reloaded.adoption, .unverified)
        XCTAssertFalse(reloaded.isTrustedForHotkeys(.macro))
        XCTAssertNil(reloaded.trust.bindings)
    }

    func testUnavailableKeyLoadsUntrustedAndLeavesStoredBlobAlone() {
        let keys = SuiteKeyStore(defaults)
        SettingsStore(defaults: defaults, keys: keys).setPref("skin", .string("cobalt"))
        let sealed = defaults.data(forKey: "fiddle.settings.v1")
        keys.unavailable = true

        let store = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertEqual(store.settings.prefs.skin, "cobalt")
        XCTAssertFalse(store.isTrustedForHotkeys(.clicker))
        XCTAssertTrue(store.isSealUnavailable)
        store.setPref("skin", .string("emerald"))
        XCTAssertEqual(defaults.data(forKey: "fiddle.settings.v1"), sealed)
    }

    func testHotkeyBindingsAreSealedWithTheSettings() {
        let keys = SuiteKeyStore(defaults)
        SettingsStore(defaults: defaults, keys: keys).recordHotkeyBindings(["startStop": "ctrl+KeyJ"])
        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertEqual(reloaded.trust.bindings, ["startStop": "ctrl+KeyJ"])
        XCTAssertFalse(reloaded.didRejectTamperedSettings)
    }

    // Settings from the earlier bundle id come over once, untrusted, then
    // live sealed under the new id.
    func testInheritsLegacySettingsUntrusted() {
        let legacySuite = "fiddle.test.legacy.\(UUID().uuidString)"
        let legacy = UserDefaults(suiteName: legacySuite)!
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        legacy.set(Data(planted.utf8), forKey: "fiddle.settings.v1")
        let keys = SuiteKeyStore(defaults)

        let store = SettingsStore(defaults: defaults, keys: keys, legacy: legacy)
        XCTAssertEqual(store.adoption, .inherited)
        XCTAssertEqual(store.settings.macros.map(\.id), ["m9"])
        XCTAssertFalse(store.isTrustedForHotkeys(.macro))

        legacy.set(Data(#"{"prefs":{"skin":"cobalt"}}"#.utf8), forKey: "fiddle.settings.v1")
        let reloaded = SettingsStore(defaults: defaults, keys: keys, legacy: legacy)
        XCTAssertNil(reloaded.adoption)                              // own sealed copy wins
        XCTAssertEqual(reloaded.settings.macros.map(\.id), ["m9"])
        XCTAssertEqual(reloaded.settings.prefs.skin, "red")
    }

    /// A planted blob carrying every kind of saved automation.
    private let plantedEverything = #"""
    {"macros":[{"id":"m9","name":"planted","steps":[]}],
     "profiles":[{"id":"p9","name":"planted","device":"mouse"}],
     "recording":[{"kind":"down","button":"left","x":1,"y":1,"delayMs":0}]}
    """#

    func testAdoptedAutomationNeedsConfirmationUntilConfirmed() {
        let keys = SuiteKeyStore(defaults)
        defaults.set(Data(plantedEverything.utf8), forKey: "fiddle.settings.v1")

        let store = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertTrue(store.isUnverifiedMacro("m9"))
        XCTAssertTrue(store.isUnverifiedProfile("p9"))
        XCTAssertTrue(store.isRecordingUnverified)

        store.confirmMacro("m9")
        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertFalse(reloaded.isUnverifiedMacro("m9"))           // confirmation is sealed
        XCTAssertTrue(reloaded.isUnverifiedProfile("p9"))
        XCTAssertTrue(reloaded.isRecordingUnverified)
    }

    // A recording made or cleared in fiddle replaces the unverified one.
    // (Deleting a macro or profile does not clear its flag; see
    // testDeleteThenUndoKeepsTheFlag.)
    func testNewRecordingClearsTheRecordingFlag() {
        let keys = SuiteKeyStore(defaults)
        defaults.set(Data(plantedEverything.utf8), forKey: "fiddle.settings.v1")
        let store = SettingsStore(defaults: defaults, keys: keys)

        store.setRecording([])
        XCTAssertFalse(store.isRecordingUnverified)
    }

    func testOwnSettingsAreNotFlagged() {
        let keys = SuiteKeyStore(defaults)
        let store = SettingsStore(defaults: defaults, keys: keys)
        store.setMacros([Macro(id: "mine", name: "mine", steps: [])])
        XCTAssertFalse(SettingsStore(defaults: defaults, keys: keys).isUnverifiedMacro("mine"))
    }

    // Once fiddle has run under its own id, a copy under the old id is never
    // imported again: another process could have put it there.
    func testLegacyCopyIsIgnoredOnceTheKeyExists() {
        let legacySuite = "fiddle.test.legacy.\(UUID().uuidString)"
        let legacy = UserDefaults(suiteName: legacySuite)!
        defer { legacy.removePersistentDomain(forName: legacySuite) }
        let keys = SuiteKeyStore(defaults)
        SettingsStore(defaults: defaults, keys: keys, legacy: legacy).setPref("skin", .string("cobalt"))

        defaults.removeObject(forKey: "fiddle.settings.v1")
        legacy.set(Data(planted.utf8), forKey: "fiddle.settings.v1")
        let reloaded = SettingsStore(defaults: defaults, keys: keys, legacy: legacy)
        XCTAssertNil(reloaded.adoption)
        XCTAssertTrue(reloaded.didFindSettingsMissing)
        XCTAssertEqual(reloaded.settings, .default)
    }

    // Rebinding one hotkey seals only that binding, never a read-back of the
    // others from the unsealed defaults.
    func testRecordingOneBindingKeepsTheOthersAsSealed() {
        let keys = SuiteKeyStore(defaults)
        let store = SettingsStore(defaults: defaults, keys: keys)
        store.recordHotkeyBindings(["startStop": "F6", "panic": "cmd+Escape"])
        store.recordHotkeyBinding("startStop", token: "ctrl+KeyJ")
        XCTAssertEqual(SettingsStore(defaults: defaults, keys: keys).trust.bindings,
                       ["startStop": "ctrl+KeyJ", "panic": "cmd+Escape"])
    }

    // A trust state sealed by 1.1.0 has no unverified-item fields.
    func testDecodesTrustStateFrom110() throws {
        let old = #"{"bindings":{"startStop":"F6"},"modes":["clicker"]}"#
        let state = try JSONDecoder().decode(TrustState.self, from: Data(old.utf8))
        XCTAssertEqual(state.modes, ["clicker"])
        XCTAssertEqual(state.bindings, ["startStop": "F6"])
        XCTAssertTrue(state.unverifiedMacros.isEmpty)
        XCTAssertFalse(state.unverifiedRecording)
    }

    // MARK: Flags follow content (find_011LmmijLhZ3kfELE8rTkKPu)

    private let click11 = MacroStep(kind: .click, button: .left, clickType: .single, x: 1, y: 1, ms: 0)

    /// A planted macro with steps, a profile, and a recording of one click.
    private let plantedWithSteps = #"""
    {"macros":[{"id":"m9","name":"planted","steps":[{"kind":"click","button":"left","clickType":"single","x":10,"y":10,"ms":0}]}],
     "profiles":[{"id":"p9","name":"planted","device":"mouse"}],
     "recording":[{"kind":"down","button":"left","x":1,"y":1,"delayMs":0},{"kind":"up","button":"left","x":1,"y":1,"delayMs":5}]}
    """#

    private func adoptedStore() -> SettingsStore {
        defaults.set(Data(plantedWithSteps.utf8), forKey: "fiddle.settings.v1")
        return SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
    }

    // find_01NW44joLxd2G41TSTVEn2G8: a profile captured from settings nobody
    // vouches for must itself be unverified, or applying it counts as review
    // the user never gave.
    func testProfileCapturedFromUnverifiedModesIsFlagged() {
        let store = adoptedStore()
        let captured = Profile(id: "p1", name: "captured",
                               clicker: store.settings.clicker,
                               jiggler: store.settings.jiggler,
                               wakeLock: store.settings.wakeLock,
                               antiAFK: store.settings.antiAFK,
                               keyboard: store.settings.keyboard,
                               device: "mouse")
        XCTAssertTrue(store.isUnverifiedModeConfig(.clicker))
        store.setProfiles([captured])
        XCTAssertTrue(store.isUnverifiedProfile("p1"))
        XCTAssertTrue(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults)).isUnverifiedProfile("p1"))
    }

    // A profile saved while every mode is already confirmed counts as
    // user-authored, like the settings it snapshots.
    func testProfileCapturedAfterConfirmationIsNotFlagged() {
        let store = adoptedStore()
        store.confirmModeConfigs([.clicker, .keyboard, .jiggler, .antiAFK])
        let captured = Profile(id: "p1", name: "captured",
                               clicker: store.settings.clicker,
                               jiggler: store.settings.jiggler,
                               wakeLock: store.settings.wakeLock,
                               antiAFK: store.settings.antiAFK,
                               keyboard: store.settings.keyboard,
                               device: "mouse")
        store.setProfiles([captured])
        XCTAssertFalse(store.isUnverifiedProfile("p1"))
    }

    // Saving the same confirmed profiles again (delete, then undo) must not
    // flag them again: the flag follows content that changed, not the write.
    func testResavingUnchangedProfilesDoesNotFlagThem() {
        let store = adoptedStore()
        let captured = Profile(id: "p1", name: "captured",
                               clicker: store.settings.clicker,
                               jiggler: store.settings.jiggler,
                               wakeLock: store.settings.wakeLock,
                               antiAFK: store.settings.antiAFK,
                               keyboard: store.settings.keyboard,
                               device: "mouse")
        store.setProfiles([captured])
        store.confirmProfile("p1")
        store.setProfiles([captured])
        XCTAssertFalse(store.isUnverifiedProfile("p1"))
    }

    // Releases up to 1.1.4 could save two items under one id (delete, New,
    // Undo). Confirming either would confirm both, and always the first runs.
    func testItemsThatShareAnIdAreToldApart() {
        let keys = SuiteKeyStore(defaults)
        defaults.set(Data(#"""
        {"macros":[{"id":"m1","name":"a"},{"id":"m1","name":"b"},{"id":"m2","name":"c"},{"id":"m1","name":"d"}],
         "profiles":[{"id":"p1","name":"a"},{"id":"p1","name":"b"}]}
        """#.utf8), forKey: "fiddle.settings.v1")
        let store = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertEqual(store.settings.macros.map { $0.id + $0.name }, ["m1a", "m3b", "m2c", "m4d"])
        XCTAssertEqual(store.settings.profiles.map { $0.id + $0.name }, ["p1a", "p2b"])
        store.confirmMacro("m1")
        store.confirmProfile("p1")
        XCTAssertTrue(["m3", "m2", "m4"].allSatisfy(store.isUnverifiedMacro))
        XCTAssertTrue(store.isUnverifiedProfile("p2"))
        XCTAssertEqual(SettingsStore(defaults: defaults, keys: keys).settings, store.settings)
    }

    // As 1.1.5 saved them, sealed. The user was only ever shown the first of
    // two, so accepting that one says nothing about the other.
    func testSealedItemsThatSharedAnIdAreAcceptedOneByOne() {
        for accepted in [false, true] {
            defaults.removePersistentDomain(forName: suite)
            let store = adoptedStore()
            store.setMacros([store.settings.macros[0], Macro(id: "m9", name: "other", steps: [click11])])
            store.setProfiles([store.settings.profiles[0], .forTesting(id: "p9", name: "other")])
            if accepted { store.confirmMacro("m9"); store.confirmProfile("p9") }
            let reloaded = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
            XCTAssertNil(reloaded.adoption)
            XCTAssertEqual(reloaded.settings.macros.map(\.id), ["m9", "m1"])
            XCTAssertEqual(reloaded.settings.profiles.map(\.id), ["p9", "p1"])
            XCTAssertEqual(["m9", "m1"].map(reloaded.isUnverifiedMacro), [!accepted, true])
            XCTAssertEqual(["p9", "p1"].map(reloaded.isUnverifiedProfile), [!accepted, true])
        }
    }

    func testDeleteThenUndoKeepsTheFlag() {
        let store = adoptedStore()
        let macro = store.settings.macros[0], profile = store.settings.profiles[0]
        store.setMacros([]); store.setMacros([macro])
        store.setProfiles([]); store.setProfiles([profile])
        XCTAssertTrue(store.isUnverifiedMacro("m9"))
        XCTAssertTrue(store.isUnverifiedProfile("p9"))
    }

    func testDuplicateOfAFlaggedMacroIsFlagged() {
        let store = adoptedStore()
        var copy = store.settings.macros[0]; copy.id = "m10"; copy.name = "planted copy"
        store.setMacros(store.settings.macros + [copy])
        XCTAssertTrue(store.isUnverifiedMacro("m10"))
        XCTAssertTrue(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults)).isUnverifiedMacro("m10"))
    }

    func testDuplicateOfAnEditedFlaggedMacroIsFlagged() {
        let store = adoptedStore()
        var edited = store.settings.macros[0]; edited.steps.append(click11)
        store.setMacros([edited])
        var copy = edited; copy.id = "m10"
        store.setMacros([edited, copy])
        XCTAssertTrue(store.isUnverifiedMacro("m10"))
    }

    func testImportingAnUnverifiedRecordingFlagsTheMacro() {
        let store = adoptedStore()
        let imported = RecordedSequence.importedMacroSteps(RecordedSequence.displaySteps(store.settings.recording))
        XCTAssertFalse(imported.isEmpty)
        let mine = Macro(id: "mine", name: "mine", steps: [MacroStep(kind: .wait, button: .left, clickType: .single, x: 0, y: 0, ms: 50)] + imported)
        store.setMacros(store.settings.macros + [mine])
        XCTAssertTrue(store.isUnverifiedMacro("mine"))
    }

    func testMacrosBuiltFromScratchAreNotFlagged() {
        let store = adoptedStore()
        let mine = Macro(id: "mine", name: "mine", steps: [MacroStep(kind: .click, button: .left, clickType: .single, x: 400, y: 300, ms: 0)])
        store.setMacros(store.settings.macros + [mine])
        XCTAssertFalse(store.isUnverifiedMacro("mine"))
    }

    // MARK: Legacy-scheme seals (releases up to 1.1.2, or a swapped login keychain)

    /// Seal the stored blob the way releases up to 1.1.2 did: unlabelled
    /// scheme, login keychain key, whatever trust state shape that release had.
    private func sealAsOlderRelease(_ state: [String: Any], with legacyKeys: SuiteKeyStore) {
        let data = defaults.data(forKey: "fiddle.settings.v1")!
        let stateData = try! JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
        defaults.set(stateData, forKey: "fiddle.settings.v1.trust")
        defaults.set(SettingsSeal.seal(data, state: stateData, key: legacyKeys.key, scheme: .legacy), forKey: "fiddle.settings.v1.seal")
    }

    private func assertAdoptedAsOlder(_ store: SettingsStore, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(store.adoption, .olderVersion, file: file, line: line)
        XCTAssertFalse(store.didRejectTamperedSettings, file: file, line: line)
        XCTAssertTrue(store.isUnverifiedMacro("m9"), file: file, line: line)
        XCTAssertTrue(store.isUnverifiedProfile("p9"), file: file, line: line)
        XCTAssertTrue(store.isRecordingUnverified, file: file, line: line)
        XCTAssertTrue(store.isUnverifiedModeConfig(.clicker), file: file, line: line)
        XCTAssertNil(store.trust.bindings, file: file, line: line)
        XCTAssertFalse(AutomationMode.allCases.contains(where: store.isTrustedForHotkeys), file: file, line: line)
    }

    // The update from 1.1.0, or from 1.1.1 or 1.1.2, whose state has every
    // tracking field with nothing flagged. The scheme, not the shape, decides.
    func testStateSealedByAnOlderReleaseIsAdoptedOnTheUpdate() {
        let states: [[String: Any]] = [
            ["modes": ["clicker"], "bindings": ["startStop": "ctrl+KeyJ"]],
            ["modes": AutomationMode.allCases.map(\.rawValue), "bindings": ["startStop": "F6"],
             "unverifiedMacros": [], "unverifiedProfiles": [], "unverifiedRecording": false, "unverifiedMacroSteps": []],
        ]
        for state in states {
            defaults.removePersistentDomain(forName: suite)
            let legacy = SuiteKeyStore(defaults, name: "test.legacyKey")
            defaults.set(Data(plantedWithSteps.utf8), forKey: "fiddle.settings.v1")
            sealAsOlderRelease(state, with: legacy)

            let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults), legacyKeys: legacy)
            assertAdoptedAsOlder(store)
            let reloaded = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults), legacyKeys: legacy)
            XCTAssertNil(reloaded.adoption)                        // resealed under v2
            XCTAssertFalse(reloaded.didRejectTamperedSettings)
            XCTAssertTrue(reloaded.isUnverifiedMacro("m9"))
        }
    }

    // Once 1.1.3 or later has run here, its key exists and every save carries a
    // v2 seal. An older one can then only come from outside: another program, or
    // an old release run in between, which any program could have done.
    func testAnOlderSealIsRejectedOnceThisReleaseHasRun() {
        let legacy = SuiteKeyStore(defaults, name: "test.legacyKey")
        let current = SuiteKeyStore(defaults)
        SettingsStore(defaults: defaults, keys: current, legacyKeys: legacy).setPref("skin", .string("cobalt"))
        defaults.set(Data(plantedWithSteps.utf8), forKey: "fiddle.settings.v1")
        sealAsOlderRelease(["modes": AutomationMode.allCases.map(\.rawValue), "bindings": ["startStop": "F6"],
                            "unverifiedMacros": [], "unverifiedProfiles": [], "unverifiedRecording": false,
                            "unverifiedMacroSteps": []], with: legacy)

        let store = SettingsStore(defaults: defaults, keys: current, legacyKeys: legacy)
        XCTAssertTrue(store.didRejectTamperedSettings)
        XCTAssertNil(store.adoption)
        XCTAssertEqual(store.settings, .default)
        XCTAssertNil(store.trust.bindings)
        XCTAssertEqual(defaults.data(forKey: "fiddle.settings.v1.rejected"), Data(plantedWithSteps.utf8), "kept, not lost")
    }

    // A state sealed under any key fiddle did not generate (a second key, or
    // the legacy key with the v2 label) is never treated as fiddle's own.
    func testV2SealUnderAnotherKeyIsRejected() {
        let legacy = SuiteKeyStore(defaults, name: "test.legacyKey")
        let other = SuiteKeyStore(defaults, name: "test.otherKey")
        SettingsStore(defaults: defaults, keys: other).setMacros([Macro(id: "m9", name: "x", steps: [click11])])
        _ = SuiteKeyStore(defaults).key

        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults), legacyKeys: legacy)
        XCTAssertTrue(store.didRejectTamperedSettings)
        XCTAssertEqual(store.settings, .default)

        // Signed v2 with the legacy key: neither check passes.
        let data = defaults.data(forKey: "fiddle.settings.v1.rejected")!
        defaults.set(data, forKey: "fiddle.settings.v1")
        let state = try! JSONEncoder().encode(TrustState.full)
        defaults.set(state, forKey: "fiddle.settings.v1.trust")
        defaults.set(SettingsSeal.seal(data, state: state, key: legacy.key, scheme: .v2), forKey: "fiddle.settings.v1.seal")
        XCTAssertTrue(SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults), legacyKeys: legacy).didRejectTamperedSettings)
    }

    // An earlier 1.1.x ran here (its key exists) but its settings are gone:
    // the old bundle id's copy is not imported.
    func testMissingSettingsAfterAnOlderReleaseAreNotReimported() {
        let legacySuite = "fiddle.test.legacy.\(UUID().uuidString)"
        let legacyDomain = UserDefaults(suiteName: legacySuite)!
        defer { legacyDomain.removePersistentDomain(forName: legacySuite) }
        legacyDomain.set(Data(planted.utf8), forKey: "fiddle.settings.v1")
        let legacy = SuiteKeyStore(defaults, name: "test.legacyKey")
        _ = legacy.key

        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults), legacyKeys: legacy, legacy: legacyDomain)
        XCTAssertNil(store.adoption)
        XCTAssertTrue(store.didFindSettingsMissing)
        XCTAssertEqual(store.settings, .default)
    }

    // MARK: Mode settings from adopted settings (find_01V41VJL5dfBcaWEBXeFx5en)

    func testAdoptionFlagsInputModeSettingsUntilConfirmed() {
        let store = adoptedStore()
        XCTAssertTrue(store.isUnverifiedModeConfig(.clicker))
        XCTAssertTrue(store.isUnverifiedModeConfig(.keyboard))
        XCTAssertFalse(store.isUnverifiedModeConfig(.wakeLock))
        store.confirmModeConfigs([.clicker])
        let reloaded = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        XCTAssertFalse(reloaded.isUnverifiedModeConfig(.clicker))
        XCTAssertTrue(reloaded.isUnverifiedModeConfig(.keyboard))
    }

    func testOwnModeSettingsAreNotFlagged() {
        let store = SettingsStore(defaults: defaults, keys: SuiteKeyStore(defaults))
        XCTAssertFalse(store.isUnverifiedModeConfig(.clicker))
    }

    func testDescribeStatesEveryClickerValue() {
        let text = FiddleControllerDescribe.clicker
        XCTAssertTrue(text.contains("(640, 480)"))
        XCTAssertTrue(text.contains("right"))
        XCTAssertTrue(text.contains("every 250 ms"))
    }

    // MARK: Step bounds and truncated imports (find_01RwvzQy4vN2wu4mKNHi8dPw)

    func testStepNumbersAreClampedOnDecode() throws {
        let step = try JSONDecoder().decode(MacroStep.self, from: Data(#"{"kind":"wait","ms":100000000000000000,"x":-9000000000}"#.utf8))
        XCTAssertEqual(step.ms, 86_400_000)
        XCTAssertEqual(step.x, -1_000_000)
        let event = try JSONDecoder().decode(RecordedEvent.self, from: Data(#"{"kind":"down","delayMs":9007199254740993,"y":9007199254740993}"#.utf8))
        XCTAssertEqual(event.delayMs, 86_400_000)
        XCTAssertEqual(event.y, 1_000_000)
    }

    func testImportCutShortByTheStepCapIsStillFlagged() {
        let store = adoptedStore()
        let imported = RecordedSequence.importedMacroSteps(RecordedSequence.displaySteps(store.settings.recording))
        let head = Array(imported.prefix(while: { $0.kind == .wait })) + [imported.first { $0.kind != .wait }!]
        let mine = Macro(id: "mine", name: "mine", steps: [MacroStep(kind: .click, button: .left, clickType: .single, x: 400, y: 300, ms: 0)] + head)
        store.setMacros(store.settings.macros + [mine])
        XCTAssertTrue(store.isUnverifiedMacro("mine"))
    }

    func testStateSealedByThisVersionLoadsWithoutFlags() {
        let keys = SuiteKeyStore(defaults)
        let store = SettingsStore(defaults: defaults, keys: keys)
        store.setMacros([Macro(id: "mine", name: "mine", steps: [click11])])
        let reloaded = SettingsStore(defaults: defaults, keys: keys)
        XCTAssertNil(reloaded.adoption)
        XCTAssertFalse(reloaded.isUnverifiedMacro("mine"))
    }

}

/// A fixed clicker configuration rendered by the controller's describer.
@MainActor
enum FiddleControllerDescribe {
    static let clicker = FiddleController.describe(.clicker(ClickerConfig(intervalMs: 250, button: .right, clickType: .single, repeat: .until, times: 1, position: .fixed, x: 640, y: 480)))
}
