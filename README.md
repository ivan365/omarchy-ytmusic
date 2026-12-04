# omarchy-ytmusic

A lightweight, standalone YouTube Music bar widget and popup player for the [Omarchy](https://omarchy.org/) shell (Quickshell + Hyprland).

Click the bar widget to open a compact theme-aware popup (styled like Omarchy's calendar panel) — no open browser tab or heavy Electron window required. Works on both `x86_64` and `aarch64` (Asahi Linux / Arch Linux ARM).

## Features

- **Account Library & Liked Music** — automatically pulls your playlists and *Liked Music* using your existing browser session cookies (Zen Browser, Chromium, Brave, Chrome, Firefox, Vivaldi, Edge, or a local `cookies.txt`).
- **YouTube Music Search + Auto-Radio** — search songs directly inside the popup; playing a search result automatically populates Up Next / Radio tracks into your queue.
- **Full Playback Controls** — Play/Pause, Previous/Next, Shuffle, Repeat (`off` / `all` / `one`), seek slider, volume & mute, album cover art, and queue management.
- **Native Omarchy Look & Feel** — follows your active Omarchy theme colors, fonts, animations, and language (English & Russian included).
- **Zero Extra Python Dependencies** — powered by `mpv`, `yt-dlp`, and Python's standard library.

## Requirements

- Omarchy with shell plugins (`omarchy plugin --help`)
- `mpv`
- `yt-dlp`
- `python3`

Install missing packages on Arch / Omarchy:

```bash
sudo pacman -S --needed mpv yt-dlp python
```

## Installation

```bash
omarchy plugin add https://github.com/ivan365/omarchy-ytmusic.git --enable
```

To update later:

```bash
omarchy plugin update io.github.ivan365.ytmusic
```

To remove:

```bash
omarchy plugin remove io.github.ivan365.ytmusic
```

## Controls

### Bar Widget
- **Left click**: open / close popup player
- **Middle click**: Play / Pause
- **Right click**: next track

### Popup Keyboard Shortcuts
- `Space`: Play / Pause
- `n` / `p`: next / previous track
- `/`: focus search bar
- `Esc`: close popup

### Optional Hyprland Keybinding
Add to `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + SHIFT + M", "YouTube Music", "omarchy-shell io.github.ivan365.ytmusic toggle")
```

Available IPC actions: `open`, `close`, `toggle`, `playPause`, `next`, `prev`.

## Account Sign-In

The plugin automatically reads YouTube Music cookies from your installed browser (checking Zen Browser, Chromium, Brave, Chrome, Firefox, Vivaldi, and Edge in order). Just make sure you are signed in at [music.youtube.com](https://music.youtube.com) and click the refresh button in the **Library** tab.

Alternatively, you can export Netscape-format cookies to:

```text
~/.config/omarchy/plugins/io.github.ivan365.ytmusic/cookies.txt
```

## License

MIT
