# Mixer

> **Note:** Mixer is vibe-coded and made for my personal use. It's tailored to
> my own use cases and tested on exactly one machine (macOS 27). Feel free to
> try it or borrow from it.

A small menu bar app for per-app volume on macOS. It also gives volume keys and
the native volume banner to outputs macOS can't control, like speakers plugged
into a monitor. It manages this via software, while tools like BetterDisplay
try sending hardware signals and do nothing upon failure.

<p>
  <img src="docs/menu.jpg" alt="Mixer menu" height="240">
  <img src="docs/classic-hud.jpg" alt="Classic volume HUD" height="240">
</p>

I also added an "old school+liquid glass" style HUD UI here. It works for volume,
display and keyboard brightness, has new animations, but sizes/placements are
taken from the old Apple binary 1 to 1 (almost). It is optional, but I really like it
'cause the latest update they gave to the HUD because of their new OLED Mac is
just horrendous (the app still supports drawing it for unsupported volume
outputs tho).

## Install

With [Homebrew](https://brew.sh):

```sh
brew tap xxanin/tap
brew trust xxanin/tap
brew install --cask xxanin/tap/mixer
```

Or download `Mixer.zip` from
[Releases](https://github.com/xxanin/mixer/releases), unzip it and move
`Mixer.app` to Applications. It isn't notarized, so macOS blocks the first
launch. You can remove the quarantine flag like this:

```sh
xattr -dr com.apple.quarantine /Applications/Mixer.app
```

It needs macOS 14.2 or later. macOS asks for audio access the first time you
change an app's volume, and for Accessibility once Mixer needs the volume keys
(software volume or the classic HUD).

### From source

It needs the Command Line Tools, so make sure you have them:

```sh
xcode-select --install
```

Then just:

```sh
git clone https://github.com/xxanin/mixer
cd mixer
make install
```

`make uninstall` to remove.

## Use

Click the menu bar icon. Every app playing audio gets a slider (up to 150%);
click an icon to mute it. Volumes are remembered per app.

## How it works

- **Per-app volume.** Uses Core Audio process taps (macOS 14.2+). An app at
  100% is left alone, so there's zero overhead. Any other level routes that
  app's audio through a private tap with a gain applied.
- **Software volume.** Some outputs have no volume control, for example
  speakers on a monitor's line-out over DisplayPort, which I had, so the volume
  keys do nothing. When such a device is the default output, Mixer takes the
  volume keys, scales the audio itself and shows a copy of the macOS volume
  banner. On normal outputs it does nothing.
- **Banner.** macOS doesn't let other apps show its volume banner, so Mixer
  redraws it in SwiftUI, with glass values and animations measured from the
  real one. That uses a few private APIs, so a macOS update may and probably
  will break it.
- **Classic HUD.** A menu toggle brings back the old square volume and
  brightness HUD for every output, including display and keyboard brightness
  keys. With BetterDisplay's OSD notification on, DDC monitors show it too.

## License

[GPL-3.0-or-later](LICENSE)
