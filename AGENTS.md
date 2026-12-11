# Mixer

Per-app volume menu bar app for macOS 14.2+. Swift + AppKit + SwiftUI, SwiftPM, no dependencies, builds with the
Command Line Tools alone (no Xcode).

## How it works

- **Per-app volume** uses Core Audio process taps (macOS 14.2+). An app at 100% gets no tap (zero overhead). Any
  other level gets a private tap (`mutedWhenTapped`) feeding a private aggregate device with a gain IOProc. Gains
  persist in UserDefaults, keyed by the outermost `.app` path.
- `CATapDescription.deviceUID` does NOT scope a global tap to a device; exclude apps playing elsewhere via
  `kAudioProcessPropertyDevices` (output scope).
- **Software volume** is for outputs without a volume control, e.g. speakers on a monitor's line-out over
  DisplayPort. It's only active while such a device is the default output: an event tap takes the volume keys
  (needs Accessibility; HID level, so other apps' session taps can't swallow them first), a system-wide tap with a
  cubic taper runs only below 100%, and a hand-drawn copy of the macOS 27 volume banner shows. On outputs with
  their own volume nothing is installed.
- **The banner** copies ControlCenter's SwiftUI view (window 367×151, glass 307×66 at 30/10). macOS 27's private
  OSDManager HUD API needs a private entitlement, so it can't be used. `.glassEffect(.clear, in: Capsule())` gives
  the same SDF glass. VolumeHUD swaps in copies of its `glassBackground` filter and `CASDFKeyFillHighlightEffect`
  with values read from ControlCenter, and forces that highlight layer's opacity to 1 on every update. Apply after
  `layoutSubtreeIfNeeded`/`displayIfNeeded`, because SwiftUI rewrites the filter on every update.
  - Glyph: 26 pt regular, left edge pinned (offset 16), slash 1 pt lower.
  - Track: `.tertiary` inside the glass (+0.11 vibrancy), 214/16 cells each ceding its leading 1 pt, fill
    square-ended at pixel-rounded width.
  - Motion: one progress on SwiftUI's default spring drives glass materialization, highlight alpha, content opacity
    and `scaleEffect(0.9…1, anchor: .top)`. Hide starts 1 s after the last show. The fill springs to a new level
    (`.spring(duration: 0.15, bounce: 0)`). The glyph does `.bounce.up.byLayer` when the level newly reaches max or
    0/mute.
- **Classic HUD** (menu toggle, UserDefaults `classicHUD`) is the pre-Tahoe 200×200 layout with the banner's glass
  and motion. It takes volume keys on every output, brightness keys for displays that pass
  `DisplayServicesCanChangeBrightness`, and keyboard backlight keys via CoreBrightness `KeyboardBrightnessClient`.
  Geometry was measured from the real OSDUIHelper: r18 continuous, frame.minY+140, track 161×8 at (20,172), cells
  9×6 pitch 10, quarters.
- **BetterDisplay**: for DDC monitors, Mixer shows the classic brightness HUD from BetterDisplay's distributed
  notification `com.betterdisplay.BetterDisplay.osd` (object JSON `{controlTarget, displayID, value, maxValue}`).
  BetterDisplay's own OSD should be off (`osdShowBasic=0`, `osdIntegrationNotification=1`, read at its launch).
  BetterDisplay can also draw its own banner clone; check the window owner before measuring "native" UI.

## Running it

```sh
make app        # build/Mixer.app
make run        # build and launch
make dist       # build/Mixer.zip for a release
.build/release/Mixer --selftest                         # plays a quiet tone, routes it through a tap
.build/release/Mixer --hud 0.8125 1 muted               # banner preview: 0.5 s after launch, then every 0.8 s
.build/release/Mixer --hud classic 0.5 muted b0.5 k0.5 k0
```

`--selftest` creates audio taps and `--hud` draws on screen; ask before running them. Compare HUD stills only
once settled; a still right after appear or near the hide is mid-spring.

## Code style

- **Avoid comments; write code that does not need them.** A comment is allowed only where the logic is very hard
  to follow otherwise (measured HUD values, private APIs, Core Audio quirks), and then it says why in one or two
  short lines. No restating comments, file headers, `// MARK:` dividers, commented-out code or TODOs.
- **Clear over clever.** No nested ternaries, no assignments inside expressions, no tuples read by position, no
  inline magic numbers, no cryptic short names outside tiny loops or closures.
- **No bloat.** No generic helpers, wrappers, options or "for later" code.
- **Refactors keep behaviour, pixels and timing identical.** If a cleanup would change what the user sees, flag it.
- **Simple version first.** No extras that were not asked for.

## Git

- One short line, conventional prefix, lower case, imperative: `feat: ...`, `fix: ...`, `refactor: ...`,
  `docs: ...`, `chore: ...`. No body, no `Co-Authored-By` or other trailers.
- Commit only when asked. Never commit `.build/` or `build/`.
