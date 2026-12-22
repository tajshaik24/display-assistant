<p align="center">
  <img src="docs/icon.png" width="128" alt="Display Assistant icon">
</p>

<h1 align="center">Display Assistant</h1>

<p align="center">Brightness and volume for your external monitor, right from the macOS menu bar.</p>

<p align="center"><a href="https://tajshaik24.github.io/display-assistant/"><b>Website</b></a> · <a href="https://github.com/tajshaik24/display-assistant/releases/latest/download/DisplayAssistant.dmg"><b>Download</b></a></p>

Display Assistant controls monitors macOS can't adjust itself over DDC/CI, and keeps them in step
with your Apple displays:

- **Menu bar panel** — Display and Sound sliders per monitor with the segmented track of the
  macOS volume indicator, a mute button and an **HDR** toggle, plus a **Settings** window.
- **Sync Brightness** — all displays move together, so the monitor follows your MacBook's
  auto-brightness and brightness keys (see [Brightness sync](#brightness-sync)).
- **Time of day** — monitors dim around sunset and brighten around sunrise, at levels learned from
  the brightness you set (see [Time of day](#time-of-day)).
- **Keyboard keys** — brightness (`F1`/`F2`), mute (`F10`) and volume (`F11`/`F12`) act on the
  display under the pointer, with `⌥⇧` for fine steps (see [Keyboard](#keyboard)).
- **Control Center** — Control Center's own Display and Sound sliders work for the monitor, and
  Apple's Sound module can be swapped for one with a slider for each app; plus one-tap levels and a
  mute toggle (see [Control Center](#control-center)).
- **Per-app volume and output** — turn any app up or down on its own, or send it to a different
  output, from the Sound view (see [Sound](#sound)).
- **Shortcuts & Spotlight** — set, get, or turn brightness and volume up and down, mute, and
  switch HDR from a shortcut, from Spotlight, or with an automation when a movie app opens. Each
  action works on every monitor, or on one you pick by name or by where it sits (left, right,
  middle, top or bottom, as arranged in Displays settings).
- **Display names** — click a monitor's name in the menu to rename it, such as "Desk"; the name is
  used in Shortcuts too. Two identical monitors no longer look the same.
- **`displayctl`** — a command-line tool for scripts (brightness, volume, mute, HDR).

Displays macOS controls itself (the built-in display, Studio Display, Pro Display XDR, LG UltraFine)
appear in the panel with a brightness slider, but their keys, volume and system controls stay native.
Displays that can be controlled neither way are never shown or touched.

With HDR on, macOS takes over a DDC monitor's brightness. The app then sets brightness through macOS
(the panel slider and brightness keys keep working) while volume and mute still go over DDC.

In the panel, click the speaker icon at the left of the **Sound** slider to mute, and the **HDR**
button under the **Display** slider to switch HDR. **Settings…** (`⌘,`), **Displays Settings…**, **Check for Updates…** and
**Quit** sit at the bottom, like the system's own menu bar panels.

## Keyboard

Once Accessibility access is granted, the standard media keys control the monitor. On an Apple
keyboard these are the top-row keys (hold `fn` if you have them set to act as F1–F12).

| Key | Apple keyboard | Action |
| --- | --- | --- |
| Brightness down / up | `F1` / `F2` | Dims or brightens the display under the pointer by 1/16 (about 6%) |
| Mute | `F10` | Mutes or unmutes the display's speakers |
| Volume down / up | `F11` / `F12` | Changes the display's volume by 1/16 (about 6%) |
| Fine step | `⌥ Option` + `⇧ Shift` + any key above | Moves by 1/64 (about 1.5%) instead; four fine steps equal one normal step |

- Holding a key repeats the step. An indicator shows the new level in the top-right corner, in the
  same place and style as the macOS volume indicator: one bar per step, so fine steps light part of a bar.
- Brightness keys act on the external display the pointer is on. With the pointer on the built-in
  display, an Apple display or a display without DDC (or off every screen), the key is passed
  through to macOS.
- Volume and mute keys are only taken over while the Mac's sound output is a display
  (HDMI/DisplayPort/USB-C), and act on that display. With speakers, headphones or a Studio Display
  selected, they work as usual.
- `⌥ Option` alone with a brightness key is left to macOS (it opens Displays settings), which is why
  fine steps need both modifiers — the same shortcut macOS uses for its own displays.

## Control Center

Two settings, under **Control Center** in the app's Settings, bring the monitor into Control Center itself:

| Setting | What it does |
| --- | --- |
| **Make the Display and Sound sliders work** | Control Center greys out its Display and Sound sliders for monitors macOS can't adjust. With this on, they work: the app draws working sliders over them, in Apple's style, and follows Control Center as modules expand and collapse. |
| **Replace Sound with Display Assistant's** | Swaps Apple's Sound module for Display Assistant's: the same module, with the volume of whatever you're listening on, and an expanded view with a slider for each app. Control Center restarts for a moment; Apple's module comes back when you quit. |

Both need Accessibility access, and never take focus from the app you're in.

macOS only lets apps add buttons and toggles to Control Center as controls of their own. Add these from
Control Center → Edit Controls → search "Display":

| Control | What it does |
| --- | --- |
| **Display Sliders** | Opens the brightness and volume sliders as a panel where Control Center appears. Click anywhere else or press `esc` to close it. |
| **Display Brightness Level** | Sets a brightness you choose when adding it (for example 30% for evenings, 80% for daytime). Add as many as you like. |
| **Display Volume Level** | The same for the display's speaker volume. |
| **Mute Display** | Toggle that mutes or unmutes the display's speakers. |

## Sound

The Sound view opens from the Sound module in Control Center (with **Replace Sound with Display
Assistant's** on) or from the app's own Sound menu bar item (**Show Sound in the menu bar**). It's Apple's Sound
view, plus an **Apps** section with a slider for each app playing sound:

- Drag an app's slider to turn just that app down; click its icon to mute it.
- Click the round button at the end of an app's row to choose its output: the system's, or any other
  device. The app keeps playing there when you change the system's output, and goes back to it when
  the device reconnects.
- **AirPlay** opens Apple's AirPlay picker, for Apple TVs and AirPlay speakers.

Turning an app down or sending it elsewhere needs the System Audio Recording permission, asked for the
first time. Nothing is recorded: the app's sound is played back at the level and on the output you
chose, which adds a few milliseconds of delay. An app left at full volume on the system's output is
never touched.

## Brightness sync

With two or more displays, the panel shows a **Sync Brightness** button. While it is on, changing
any display's brightness — from the panel, the keyboard, Control Center, Shortcuts, or macOS itself
(auto-brightness, the native keys) — moves the others with it.

- All displays show the same percentage, so they move together in even steps. When sync is
  switched on, or a display connects, the others are brought to the Apple display's brightness.
- Apple displays are read through the private DisplayServices framework, off the main thread, and
  checked every 1.5 s while sync is on; the monitor is only sent a DDC command when its own 0–100
  value actually changes.

## Time of day

**Settings → Brightness → Adjust brightness for time of day** moves each monitor between a day and a
night brightness, fading over 45 minutes around sunrise and sunset.

- The levels are learned: brightness set in the app, with the keys, or from Control Center or Shortcuts
  during the day becomes the day level, and at night the night level. Until both are known, the missing
  one is guessed from the other. Each monitor has its own, and separate ones for HDR.
- A change made during a fade ends it, and holds until the next one.
- Sunrise and sunset are worked out for the main city of the Mac's time zone, so no location access is needed.
- Displays macOS controls itself are left to macOS. While Sync Brightness matches monitors to one of them,
  the time of day is paused.
- Changes made with a monitor's own buttons aren't learned, and last until the next fade or until the
  monitor wakes or reconnects.

## Install

[Download the disk image](https://github.com/tajshaik24/display-assistant/releases/latest/download/DisplayAssistant.dmg)
(also on the [website](https://tajshaik24.github.io/display-assistant/)), open it and drag
**Display Assistant** to Applications. Requires macOS 26 or later on Apple Silicon.

Then, on each Mac (permissions don't carry over between machines):

1. Open the panel from the menu bar and press **Enable** to grant Accessibility access for the keyboard keys.
2. Optional: Control Center → Edit Controls → search for "Display".

Launch at Login switches itself on.

### Updates

Display Assistant updates itself with [app-updater](https://github.com/tajshaik24/app-updater), whose update
window is modeled on [Sparkle](https://sparkle-project.org)'s. Choose **Check for Updates…** in the panel to
check now; the app also checks once a day and shows the update window when a release is out. Each update is
checked against GitHub's checksum and must be signed by the same developer as the installed copy.
**Settings → Updates** turns the daily check and automatic installs on or off.

### Releasing

Bump `MARKETING_VERSION` in `project.yml` (the tag must be `v` plus that version), then:

```bash
./build-app.sh release --notarize --notes notes.md
gh release create vX.Y.Z build/DisplayAssistant.zip build/DisplayAssistant.dmg --notes-file notes.md --title "Display Assistant X.Y.Z"
```

The updater downloads the release asset named `DisplayAssistant.zip` (the website downloads
`DisplayAssistant.dmg`); the release notes are the release body.

**Transition release (the first one built with app-updater).** Copies already installed only know Sparkle, so
the first release without it must also carry what Sparkle reads: attach `build/appcast.xml` and
`build/DisplayAssistant-X.Y.Z.zip` too (`build-app.sh` still writes both, signed with the EdDSA key in the
login keychain, account `display-assistant`). Installed copies then update through Sparkle one last time and
every update after that goes through app-updater. Once the transition release has been out long enough, delete
the appcast block in `build-app.sh` and `SUPublicEDKey` in `project.yml` (both marked *TRANSITION*) and this paragraph.

## Development

Requires Xcode 27, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and macOS 26 or later.

```bash
./build-app.sh --install   # build, install to /Applications and relaunch any running copy
./build-app.sh             # release build only (build/Build/Products/Release/)
./build-app.sh debug       # debug build
```

After the first install, grant Accessibility access and add the controls as described under
[Install](#install).

## Architecture

| Path | Purpose |
| --- | --- |
| `DisplayKit/` | Swift package: DDC/CI over `IOAVService`, native brightness, sync arithmetic, display discovery, `displayctl` |
| `App/` | The menu bar app |
| `Controls/` | Control Center extension (sandboxed; forwards commands to the app) |
| `Shared/` | Command and state definitions used by both |
| `docs/` | The website, served by GitHub Pages from `main` |

## Notes

- DDC works over USB-C, Thunderbolt and DisplayPort. Some docks, adapters and DisplayLink
  devices don't pass it through. DDC/CI must be enabled in the monitor's on-screen menu.
- Built and tested with an LG UltraGear on Apple Silicon.
