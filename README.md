<div align="center">
  <img src="desktop/macos/Resources/AppIcon.png" alt="PrivateRadioWidget Icon" width="96" />
  <h1>Private Radio Widget</h1>
  <p><strong>Native macOS Liquid Glass floating lyrics widget for Apple Music — with optional AI song insights and native Sony WH-1000XM4 Bluetooth control.</strong></p>

  <p>
    <a href="https://github.com/vermouthlly/macos-lyrics-widget/releases/latest">
      <img src="https://img.shields.io/github/v/release/vermouthlly/macos-lyrics-widget?display_name=tag&style=flat-square&color=ff2d55" alt="Latest Release" />
    </a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B%20(Liquid%20Glass%20on%2026%2B)-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
    <img src="https://img.shields.io/badge/Go-1.22%2B-00ADD8?style=flat-square&logo=go&logoColor=white" alt="Go 1.22+" />
    <a href="LICENSE">
      <img src="https://img.shields.io/github/license/vermouthlly/macos-lyrics-widget?style=flat-square" alt="MIT License" />
    </a>
  </p>

  <p>
    <strong>English</strong> · <a href="README_CN.md">简体中文</a>
  </p>

  <p>
    <a href="https://github.com/vermouthlly/macos-lyrics-widget/releases/latest"><strong>⬇️ Download Latest Release (macOS Apple Silicon)</strong></a>
  </p>
</div>

> **Works out of the box:** No API key or Sony headphones required. Install and launch to use it immediately as a sleek, native Apple Music floating lyrics & playback widget. AI song commentary and WH-1000XM4 Bluetooth controls are built-in extras that activate whenever you want them.

---

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/full-player.png" alt="Full Mode: Apple Music controls, synced lyrics, and AI song portrait" width="360" />
      <br />
      <sub><b>Full Widget</b>: Apple Music card + real-time synced lyrics + AI song portrait (Vocals / Lyrics / Origin)</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/headphones-xm4.png" alt="Sony WH-1000XM4 native macOS Bluetooth control panel" width="360" />
      <br />
      <sub><b>Sony WH-1000XM4 Panel</b>: Native macOS battery, ANC, Ambient Sound, and interaction controls</sub>
    </td>
  </tr>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/screenshots/lyrics-only.png" alt="Compact lyrics-only mini bar" width="420" />
      <br />
      <sub><b>Lyrics-Only Mini Bar</b>: Collapse into a slim floating ticker while keeping quick playback controls on top</sub>
    </td>
  </tr>
</table>

---

## Highlights

### 1. Native macOS Floating Player & Real-Time Synced Lyrics
- **Liquid Glass floating surface**: Borderless, unobtrusive window docked to the top-right by default, freely draggable, resizable from all four corners, and collapsible into a compact lyrics bar with one click. Automatically enables native Liquid Glass materials on macOS 26+.
- **Seamless Apple Music sync**: Subscribes to `com.apple.Music.playerInfo` distributed notifications paired with anti-tearing AppleScript polling for smooth Crossfade / AutoMix transitions.
- **Dual-source LRC engine & manual override**: Automatically fetches synced lyrics from **LRCLIB** and **NetEase Cloud Music** with local caching. Includes a built-in fuzzy search sheet to bind alternative lyrics and menu bar offset fine-tuning.

### 2. Native Sony WH-1000XM4 Control on macOS (No Mobile App Needed)
- Talks directly to paired **Sony WH-1000XM4** headphones over macOS `IOBluetooth` RFCOMM — no phone app, no third-party drivers:
  - Live headphone icon and battery percentage in the macOS menu bar;
  - One-click menu bar toggles for **Active Noise Cancellation (ANC)** and **Touch Sensor Control**;
  - Full control panel for **Ambient Sound level (0–20)**, **Focus on Voice**, **Speak-to-Chat** (toggle + timeout), **Pause When Removed**, and **Auto Power Off**.

### 3. Structured AI Song Portrait (Optional, Powered by Kimi)
- Automatically generates a concise, three-part breakdown on track change via Moonshot's `/v1/responses` API (default `kimi-k3.1-pro-highspeed`) with controlled web search and strict JSON Schema:
  - **Vocals**: timbre, phrasing, dynamics, register shifts, and emotional delivery.
  - **Lyrics**: narrative perspective, core relationship, and emotional arc.
  - **Origin**: verifies whether the track is an anime/drama OP, ED, theme, or insert song.
- Cached locally per track so revisited songs load instantly; gracefully falls back when no API key is configured.

### 4. Local Music Library Profiling (Optional)
- Import an exported Apple Music XML library (see [input/music-library.example.xml](input/music-library.example.xml)) to build a local structured track and taste snapshot.

---

## Quick Install (Recommended)

1. Download **`PrivateRadioWidget-v0.1.0-macos-arm64.zip`** from [**GitHub Releases**](https://github.com/vermouthlly/macos-lyrics-widget/releases/latest).
2. Unzip and drag **`PrivateRadioWidget.app`** into `/Applications`.
3. Because this open-source build is ad-hoc signed (not Apple-notarized), clear the macOS quarantine attribute once before the first launch:
   ```bash
   xattr -cr /Applications/PrivateRadioWidget.app
   ```
4. Launch **PrivateRadioWidget** from Applications and grant **Automation** permission for Apple Music (and **Bluetooth** permission if you use Sony WH-1000XM4).

---

## Optional: Enable AI Song Portrait (Moonshot / Kimi API Key)

The app works completely without an API key. To enable AI song insights, configure your Moonshot API key locally (environment variables take precedence over the config file; **no secrets are stored in this repository**):

**Option A: Local config file (recommended for double-clicking `.app`)**

```bash
mkdir -p ~/.config/private-radio
chmod 700 ~/.config/private-radio
cat > ~/.config/private-radio/env <<'EOF'
MOONSHOT_API_KEY=your_moonshot_api_key
EOF
chmod 600 ~/.config/private-radio/env
```

**Option B: Shell environment variables**

```bash
export MOONSHOT_API_KEY='your_moonshot_api_key'
export MOONSHOT_BASE_URL='https://api.moonshot.cn/v1'      # optional
export MOONSHOT_MODEL='kimi-k3.1-pro-highspeed'            # optional
export MOONSHOT_WEB_SEARCH='1'                             # optional, set 0 to disable web search
```

---

## Build from Source

### Requirements
- **macOS 13.0+** (macOS 26+ for native Liquid Glass surface)
- **Go 1.22+**
- **Swift 6.0+ / Xcode Command Line Tools**
- **Apple Music**

### Development Run

Automatically builds and launches the floating widget along with its supervised Go services (`:8080` and `:8787`):

```bash
./script/build_and_run.sh
```

Service logs are written to `~/Library/Logs/PrivateRadioWidget/`.

### Package Standalone `.app`

Bundle the Swift client and both Go binaries (`private-radio-core`, `private-radio-agent`) into a self-contained `dist/PrivateRadioWidget.app`:

```bash
# Build a clean release bundle without personal cache files
./script/package_app.sh --release --version 0.1.0

# Build, install to /Applications/PrivateRadioWidget.app, and run health checks
./script/package_app.sh --install --verify
```

---

## Architecture & Privacy

The app pairs a **native SwiftUI / AppKit shell** with **two lightweight local Go services**, automatically spawned, supervised, and cleaned up on exit:

```text
desktop/macos/   SwiftUI + AppKit floating widget, menu bar item, XM4 Bluetooth controller, ServiceSupervisor
cmd/core/        Local Core service (127.0.0.1:8080): context resolution, AI song portrait & cache
cmd/agent/       Local Agent service (127.0.0.1:8787): Apple Music control, lyrics search/cache, XML library import
internal/core/   Core logic & Moonshot Responses/Chat adapter
internal/agent/  AppleScript playback control, LRCLIB/NetEase lyrics engine, XML library parser
script/          Dev runner (build_and_run.sh) and standalone .app packager (package_app.sh)
```

- **Loopback-only networking**: Both services bind exclusively to `127.0.0.1` and never expose LAN ports.
- **Strict Origin guard**: Requests from non-loopback web origins are rejected with `403 Forbidden`, with bounded JSON bodies and header timeouts.
- **Local-first data**: Lyrics cache, API keys, and optional XML exports stay entirely on your machine.

<details>
<summary>Local HTTP API quick reference</summary>

```bash
# Get current Apple Music state
curl http://127.0.0.1:8787/v1/local/player/state

# Playback controls
curl -X POST http://127.0.0.1:8787/v1/local/player/previous
curl -X POST http://127.0.0.1:8787/v1/local/player/playpause
curl -X POST http://127.0.0.1:8787/v1/local/player/next

# Fetch / fuzzy-search synced lyrics
curl "http://127.0.0.1:8787/v1/local/lyrics?title=晴天&artist=周杰伦"
curl "http://127.0.0.1:8787/v1/local/lyrics/search?title=晴天&artist=周杰伦&limit=8"

# Import exported Apple Music XML (placed at input/music-library.xml)
curl -X POST http://127.0.0.1:8787/v1/local/import-library
curl "http://127.0.0.1:8787/v1/local/library-tracks?limit=8"
```

</details>

---

## Testing

```bash
# Go backend tests
CGO_ENABLED=0 go test -v ./...

# macOS Swift unit tests
swift test --package-path desktop/macos
```

## License

Released under the [MIT License](LICENSE).
