# SlaxxTV 1.2

Watch free-to-air internet TV channels from all over the world.
Windows · Linux · macOS · Android

*Written by IT-Dummkopfen with the help of an AI.*

<img src="assets/icon/icon.png" width="128" alt="SlaxxTV icon">

## Download

Ready-to-run builds are on the [Releases page](https://github.com/IT-DUMMKOPFEN/SurfTV/releases):

| System | File |
|---|---|
| Windows | `SlaxxTV-windows-x64.zip` – unzip, start `slaxxtv.exe` |
| macOS Apple Silicon | `SlaxxTV-macOS-Silicon.zip` – not signed: right-click › Open the first time |
| macOS Intel | `SlaxxTV-macOS-intel.zip` – not signed: right-click › Open the first time |
| Linux | `SlaxxTV-linux-x64.tar.gz` – needs libmpv (`sudo apt install libmpv2`) |
| Android | `SlaxxTV-android.apk` (all devices) or the smaller `SlaxxTV-android-arm32.apk` (older phones, TV boxes, Android 10), `-arm64.apk`, `-x86_64.apk` – allow installing from unknown sources |

Every push to `main` is built by GitHub Actions (see the *Actions* tab).

## Features

### Two interfaces – switch with **F1** (or the switch in the settings / on the remote)

**TV like** – feels like a modern smart TV:
- Top bar: Update (channel list update / test), Discover (countries → channels), Live TV, My Channels (favorites), Categories (Movies, Series, Docu, News, Music → countries → channels), volume – % +, fullscreen, name search (magnifier), settings (gear)
- Live TV: channel name, flag, **Watch Live** (picture fills the window) and **+ Favorite**, the running stream next to it; below: My Channels and the categories as swipeable rows
- Channel tiles with logo (if available), name and flag – swipe with mouse or finger
- Arrow left: channel list, arrow right: remote control
- The last selection is always shown in the middle again
- Settings, English help and info page
- **Program guide** for the channels in My Channels (now / next on Live TV, tiles, remote display; full guide on the My Channels page or with **G**). Source: [epgshare01](https://epgshare01.online/epgshare01/) – not every channel has guide data
- **+ button** on channel tiles in Discover and Categories adds a channel to My Channels; the running picture is shown small at the top right (Discover, My Channels, Categories)
- **Quality button** next to the fullscreen button: pick the quality of the running stream (remembered per channel); buttons hide after a few seconds in fullscreen / Watch Live
- **Stall detection** (settings, off by default): restarts a stream whose picture stands still
- **Pluto TV:** played in compatibility mode with a clean restart after each ad / logo break (no stutter afterwards)
- **Buffering:** a few seconds are loaded ahead ("Buffering" in the picture) for smoother playback; on/off and 3/5/10 s in the settings
- **Sort My Channels** with drag & drop (mouse or finger)
- **Export / Import** of My Channels and the keys 0–9 as a JSON file

**Classic** – the original layout:

- All channels sorted by country, with flag and country name (left)
- TV picture in the middle, always a 16:9 screen. 4:3 channels are shown centered with black bars, like on a real TV
- Remote control on the right:
  - LCD display with channel name, country flag and VPN hint
  - CH ▲▼ zapping, VOL +/–, volume slider, mute
  - Keys 0–9: **tap** = recall channel, **hold** = store the current channel
  - Day / night mode, fullscreen, **Update** (channel search)
- Channel search: downloads the public lists and tests every stream, like the channel search on a TV. It shows a live counter with channel name and country. **Stop** keeps the channels found so far.
- VPN hint: channels marked *geo-blocked* in the lists, or that answered "access denied" during the search
- VPN filter: **All / No VPN / VPN only**
- **Check My Channels**: once a day after the start (switchable in the settings) or with **Check** on the My Channels page – favorites that do not answer are reported and can be removed or marked as problem (orange **!**)
- **No screensaver while watching**: the screen stays on while a channel plays (Windows, macOS, Android; Linux via screensaver/session manager D-Bus and screensaver reset)
- **Hardware decoding** (settings, off by default): video decoded by the graphics chip
- **Countries** (settings): click the flags of the countries shown in Discover and Categories – none selected = all
- Categories: **Movies, Series, Docu, News, Music** – all countries with their channels of that kind
- **Update** reads in the complete newest channel lists (all channels); **Test** then keeps only the working ones
- **Test my channels** (Quick or Intensive): streams that do not answer are removed from the list. Runs in the background – TV keeps playing
- **Update** keeps the current stream running
- Ships with a channel list that was tested by GitHub Actions, so channels are there on the first start
- Search by channel or country
- Resizable window, fullscreen with button (bottom right), **F**, **F11** or double-click; leave with **Esc**

### Keyboard

| Key | Action |
|---|---|
| Esc | Leave fullscreen |
| F / F11 / double-click | Fullscreen on/off |
| ↑ / ↓, PgUp / PgDn | Next / previous channel |
| + / – | Volume |
| M | Mute |
| 0–9 | Stored channel |

## Channel sources

- iptv-org – https://github.com/iptv-org/iptv (JSON API, includes the "Geo-blocked" label)
- Free-TV – https://github.com/Free-TV/IPTV
- Famelack (ex tv.garden) – https://github.com/famelack/famelack-channels
- FreetuxTV database – https://database.freetuxtv.net (WebTV, status "Working")
- FAST lists via https://www.apsattv.com – LG Channels (30 countries), Samsung TV Plus (PH, TH, SG, NZ), Xumo, TCL+, Vizio, Tablo, Local Now, Distro TV, Vidaa

YouTube, Twitch and Dailymotion entries cannot be played and are left out.
**--own--** holds your own stream addresses and is always on top of the list.

**Compatibility mode:** streams that play in a browser but not in the player (e.g. `tcp: ffurl_read returned ...`) are switched automatically to a built-in local proxy that loads the stream with the app's own network stack (cookies on redirects, browser-like requests, HLS playlists rewritten). Such channels are remembered. The channel test checks HLS streams down to the first video segment in the same way.

The channel list is saved in the app support folder (`channels.json`).
Settings and the keys 0–9 are saved with shared_preferences.

## Build

You need the Flutter SDK (3.27 or newer).

```bash
cd surftv
python3 tool/setup_platforms.py     # once: creates the platform folders + patches them
flutter pub get
flutter run                          # or: flutter run -d windows / macos / linux / <android device>
```

Release builds:

```bash
flutter build windows
flutter build macos
flutter build linux
flutter build apk
```

### Linux

The player uses libmpv:

```bash
sudo apt install libmpv-dev mpv      # Debian / Ubuntu
```

### Notes

- Android needs plain-HTTP streams allowed. The setup script sets `usesCleartextTraffic` and the internet permission.
- macOS needs the network client and network server entitlements (the server one for the local compatibility proxy). The setup script adds them.
- Flags are loaded from flagcdn.com, because Windows cannot show flag emojis.

## Project structure

```
lib/
  main.dart                 app, layout, keyboard
  app_state.dart            channels, player, volume, keys 0-9, theme, fullscreen
  channel_scanner.dart      download lists + test streams (channel search)
  models.dart               Channel, ChannelDb
  storage.dart              save/load channel list
  widgets/
    channel_list.dart       left: countries + channels
    tv_screen.dart          middle: 16:9 TV picture, OSD, fullscreen button
    remote_control.dart     right: remote control
    scan_dialog.dart        channel search window
    flag.dart               flag image + VPN badge
tool/setup_platforms.py     platform setup
```
