# Follow-ups from the code-review remediation pass

Status: living list, last reconciled 2026-08-05 against 1.0.5. Items here are confirmed but deferred by design.

Items intentionally not fixed on the `code-review-fixes` branch: deferred
findings that need a design decision, plus adjacent problems spotted during
surgery but outside the findings being fixed.

## Deferred findings (need an owner decision)

- **m18 — Recorder does not capture drags.** Feature work, not a surgical fix.
  Sketch: add `leftMouseDragged` / `rightMouseDragged` / `otherMouseDragged`
  to the tap mask, coalesce moves (at most one per ~16ms or 4px delta),
  record them as `.move`, and teach the playback poster to emit per-button
  dragged events for moves occurring between a down and its up (it currently
  emits only `.mouseMoved`, the wrong type mid-drag). Interacts with the m1
  10,000-event cap, since drags generate hundreds of events per second; the
  cap policy needs revisiting alongside this.

- **m24 — AntiAFKEngine duplicates JiggleEngine.** Structural refactor.
  Sketch: `AntiAFKEngine.start` maps `AntiAFKConfig` to
  `JigglerConfig(intervalSec:distancePx:mode:.visible, keepAwake:, idleOnly:false)`
  and delegates to an owned `JiggleEngine`, keeping its own assertion reason
  string. Removes the duplicated timer/nudge/direction logic.

- **m25 — ClickEngine/KeyEngine boilerplate duplication.** Structural
  refactor. Sketch: extract a generic repeating-timer engine
  (zero-leeway `DispatchSourceTimer` + run state + main-actor onFinished
  marshal) parameterized by a per-tick closure; merge
  `ClickRunState.recordClick` / `KeyRunState.recordPress` into one
  `RepeatRunState`. Touches the m8/m9 synchronization fixes, so it should be
  done as its own reviewed change.

- **m26 — ClickRecorder/PositionPicker tap boilerplate duplication.**
  Structural refactor of C-callback lifetime code. Sketch: a `ListenOnlyTap`
  helper owning tapCreate / runloop source / timeout re-enable / teardown,
  with an event mask and a Swift callback; the `Unmanaged` refcon pattern
  then lives in exactly one place.

- **m27 — Duplicated JS key-capture logic.** Deliberately deferred: the m3
  fix makes the two capture flows' validation rules intentionally different
  (global hotkeys now require a modifier; the keyboard auto-presser capture
  must keep accepting bare keys). A shared `captureCombo(btn, validate,
  onDone)` helper is still worthwhile but needs that validation parameter
  designed in.

## Partial-fix notes

- **m1 (recording cap):** the cap is in; the second half of the suggested
  fix, moving the recording out of the `fiddle.settings.v1` blob into its
  own storage key or file, is a schema migration and is not done. The cap
  bounds the problem meanwhile.

## Deferred findings from the 2026-07-19 full audit

Confirmed by the audit's adversarial verification but intentionally not
fixed on the audit-remediation branch; each needs either a design decision
or its own reviewed change.

- **PlaybackEngine: replaced worker's compensating mouse-ups can race a new
  run.** When playback is restarted, the old worker's cleanup mouse-ups can
  land after the new run pressed the same button, releasing it early. Needs
  a run-generation token checked before posting compensating events.

- **Keyboard auto-presser can synthesize fiddle's own global hotkeys.** If
  the configured key matches a registered hotkey (for example the Start/Stop
  combo), the first synthesized press stops or toggles fiddle itself. Carbon
  hotkeys cannot filter by event source; needs either a warning in the UI
  when the chosen combo collides with a binding, or suppressing hotkey
  handling while the key engine runs.

- **Macro Player repeat/times are session-only.** `FiddleController` remembers
  them until fiddle quits, but saveConfig never writes them. Persisting them
  means a settings schema addition.

- **Click Sequencer comes back as Macro Player.** Both categories record
  lastMode "macro" and the restore map resolves it to the Macro Player view,
  after a relaunch and after the window has been closed long enough for its
  page to be unloaded. Cosmetic; distinguishing them needs a UI-only pref.

- **The popover's START overwrites what was set in Advanced.** With the window
  in Advanced mode, a START in the popover saves its interval, "until stopped"
  and the cursor as the position, and a new rate there saves the first two.
  The start hotkey then does the same as the popover, which someone who uses
  only the popover needs, but whoever set a spot in Advanced has to set it again.

- **In Advanced mode the start hotkey can differ from START.** Three rare
  cases, all found by a review on 2026-12-23 and all older than that. After the
  jiggler hotkey, the start hotkey starts the jiggler whatever is on screen. A
  macro chosen in the Macro Player is not the one the hotkey plays until it has
  been played once, and the hotkey plays it until stopped. And a device chosen
  while a view without settings is open (Favorites, for example) is not
  noticed: the window later opens on the Auto Presser, but the hotkey clicks.

- **A rate with decimals is saved as a whole number.** After typing 2.5 per
  second in Simple mode, START goes by 2.5 until the page is loaded again and
  shows 3. The start hotkey goes by 3 at once.

- **Two small gaps in Undo.** While a profile or macro is being named, the
  Undo message behind the dialog cannot be clicked and its 6 seconds run on.
  And Record makes a waiting Clear final even if the recording then cannot
  start, for example without Input Monitoring (seen by reading, 2026-12-23).

## Resolved since filing

- **PositionPicker can capture fiddle's own synthesized click as the pick.**
  Fixed on the audit-remediation branch (2026-07-19), commit `3271ccc`: the
  picker tap now checks `SyntheticEvents.userDataTag` like the recorder does.

- **JS `prompt()` never worked in the skin (naming a profile or a macro).**
  Fixed on the fix-naming-and-recorder-clear branch (2026-12-23). A real run
  confirmed that WKWebView answers `prompt()` with null, so saving a profile
  and renaming a macro did nothing. Both now ask in the page (`askName` in
  `app.js`).

- **Clear and then Record within 6 seconds lost the new recording.** Fixed on
  the fix-naming-and-recorder-clear branch (2026-12-23): Record finishes a
  clear that is still waiting on its Undo. Clear is off while recording,
  because pressing it then lost the recording the same way.

- **The light stayed on Running if another mode was opened during a counted
  run.** Fixed on the settings-hardening branch (2026-12-23): when a run ends,
  the light follows what is still running instead of the view on screen. The
  same mistake kept the jiggler hotkey from stopping the jiggler, and the
  check for a revoked Accessibility permission from seeing the run.

- **Keyboard mode pressed Space instead of a key fiddle had no name for.**
  Fixed on the fix-enter-key-and-simple-hotkey branch (2026-12-23): Enter, the
  number pad, forward delete, Home, End, Page Up, Page Down and F13 to F20 are
  in `HotkeyCombo.codeToKey` now, and the page refuses any key that is not.

- **Simple mode's start hotkey did something else than its START.** Fixed on
  the fix-enter-key-and-simple-hotkey branch (2026-12-23). It went by the
  interval, repeat count and position set in Advanced, and could start another
  mode altogether. It starts what Simple mode shows now (`hotkeyRun`). START
  there also overwrote those Advanced settings; now only the rate is saved.
  Simple mode remembers its own tab (`simpleMode`), so Advanced stays on the
  mode it was left on.
