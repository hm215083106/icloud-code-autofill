# Changelog

All notable changes to this project. Dates are the day the change went live on the author's
machine, not the day a pull request was opened.

## v6 — 2026-11 (current)

* **IME-safe injection.** The foreground UI thread's keyboard layout is switched to `en-US` right
  before typing and restored immediately after. Without this, a Chinese IME eats the digits,
  produces full-width characters, or duplicates them. The switch is polled (usually applied in
  8–30 ms) instead of a fixed sleep.
* **Cheap idle gate.** The loop first asks Win32 whether the Apple helper owns a visible window
  (microseconds). UI Automation — the expensive part — only runs while a dialog is actually on
  screen. Idle cost dropped from noticeable CPU to ~0 %.
* **Popup focus check.** Injection requires the foreground element to be one of Apple's `PIN`
  inputs or the small Chromium popup (`Chrome_WidgetWin_1`, width < 1000 px). A full browser
  window is rejected.
* **Pre-type re-check.** The six fields are read once more microseconds before `SendInput`; if
  anything appeared in between, the injection is cancelled.
* **Bounded retries.** 4 s cooldown, max 3 attempts per code.
* **Self-healing process.** 1-minute run limit, 24-hour lifetime cap, 300 MB working-set guard,
  single-instance mutex, rotating log.

## v3–v5 — 2026-09 / 2026-10

* Read the code through UI Automation (`AutomationId = 1001`) instead of screen capture — Apple
  marks the dialog `WDA_MONITOR`, so capture and OCR are useless, but the accessibility tree is
  not.
* Fall back to walking up from the focused element when the popup is not in the foreground tree.
* Verify all six `PIN` inputs exist and are empty before typing.
* 15 ms polling instead of 1000 ms so a code is filled within one poll of the dialog appearing.
* Added the watchdog (`src/iCloudCodeWatch.cs`): a 10 KB windowless binary that starts the filler
  only while the dialog is up and ends it 15 s after the dialog closes, so nothing stays resident.

## v1–v2 — 2026-09

* First working version: poll for `iCloudPasswordsExtensionHelper`, read the dialog text, type
  the digits, log the result. Ran from a logon task with a 5-minute repeating trigger.

*As of 2026-12-15 this is in daily use on one Windows 11 26200 / MECHREVO laptop, Edge + Chrome,
  with a Chinese IME active — the logs referenced in the README come from that machine.*