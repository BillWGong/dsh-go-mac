<div align="center">

<img src="docs/images/banner.svg" alt="DSH Go Mac — DeepSeek Harness, native on macOS" width="100%">

<br/>

<p>
  <a href="https://github.com/BillWGong/dsh-go-mac/releases/latest"><img src="https://img.shields.io/github/v/release/BillWGong/dsh-go-mac?style=for-the-badge&label=release&color=35E0C8" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-12%2B%20%C2%B7%20Apple%20Silicon-0B1E2B?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 12+ Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-6AA8FF?style=for-the-badge" alt="AGPL-3.0"></a>
  <a href="https://github.com/ccch1mneyyy/dsh-go"><img src="https://img.shields.io/badge/upstream-2.3.3-5EEAD4?style=for-the-badge&logo=github&logoColor=white" alt="Upstream 2.3.3"></a>
  <a href="https://github.com/BillWGong/dsh-go-mac/stargazers"><img src="https://img.shields.io/github/stars/BillWGong/dsh-go-mac?style=for-the-badge&color=FEBC2E&label=stars" alt="Stars"></a>
</p>

<p><b>Treat the run as the interface.</b><br/>
A desktop agent client designed for macOS: bundled local engine, menu-bar + global-shortcut Quick Task, transparent Mac Control permissions, and one view for local and remote hosts.</p>

<p>
<a href="https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg"><b>Download DMG (v2.4.0)</b></a> ·
<a href="https://github.com/BillWGong/dsh-go-mac/releases/latest">GitHub Releases</a> ·
<a href="https://github.com/BillWGong/homebrew-tap">brew install --cask BillWGong/tap/dsh-go-mac</a> ·
<a href="https://www.bilibili.com/video/BV1njxJ6WE59/">Demo</a> ·
<a href="https://dsh.billw.top/">Site</a> ·
<a href="README.md">简体中文</a>
</p>

</div>

> [!NOTE]
> **About upstream:** DSH Go Mac is an independently maintained third-party macOS client built on the ecosystem of [ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go). It is not affiliated with the upstream project or DeepSeek. Upstream credit and the AGPL license are always preserved.
>
> [![Upstream DSH Go](https://img.shields.io/github/stars/ccch1mneyyy/dsh-go?style=for-the-badge&logo=github&label=UPSTREAM%20DSH%20GO)](https://github.com/ccch1mneyyy/dsh-go)

---

## v2.4.0 is now available · we strongly recommend updating

**DSH Go Mac v2.4.0 is now available. We strongly recommend that all users update to v2.4.0.**

This release brings major performance and resource usage improvements, a significantly smaller installer, optimized startup and shutdown, and a range of new desktop features and refinements.

| | |
| :--- | :--- |
| **About 46% smaller** | The full DMG drops from 350.9 MB in v2.1.1 to about 191 MB; the unpacked app from 456.9 MB to about 249 MB. xz-compressed runtime, arm64-only, development files pruned |
| **Performance & resource usage** | Desktop-pet overlay swaps layer contents instead of redrawing every frame; idle app CPU about 0.5% (M1 8 GB, median of 3). Warm launch to window ~0.9–1.3 s, quit ~0.3–1.7 s, engine bridge ready ~4.6 s |
| **Engine upgrade** | Bundled runtime `macos-r9` (DSH `0.3.0-rc.2` + Node.js 24.22.3 + bridge 0.5.0); an older runtime upgrades on launch and keeps its data |
| **Hive for the desktop** | Multi-agent rooms and the hive map; three columns on wide windows (rooms / current room / inspector), two columns with a collapsible inspector on medium widths; room search, unread marks, device switching, members and tasks |
| **Mission Control & Deliverables** | One view of running, waiting-for-approval/input, disconnected, failed, completed and ready-for-review tasks; delivery conditions verified through real files and command exit codes, never on the model's claim |
| **Agent Hub & external agent backends** | Upstream 2.3.3: Agent Hub, ACP / external agent backends, multi-host and sessions, model providers, plugins and MCP |
| **Announcement Center (new)** | Settings › Announcements lists official and past announcements; important ones open a closable dialog once; read-only static data — no scripts, no device information, independent of Insights |
| **2027 New Year moment (new)** | On the first normal launch on 1 January 2027 a ~3 s greeting plays once; click anywhere or press Esc to skip, reduce-motion is respected |
| **Native macOS windows** | Every page uses the real NSWindow traffic-light geometry as its safe area; transparent title bar, window dragging and double-click zoom stay; full screen and phone layout adapt |
| **Desktop details** | Drag and drop of files and folders, clipboard image/file paste, start at login (quiet in the background); Mac Control (DSH Computer Use) and notification approvals remain |
| **Privacy** | DSH Insights is off by default: nothing is collected, queued or sent (and no install id exists) until explicitly turned on; off, withdraw and delete stay available |

**Download**: [GitHub Release v2.4.0 (DMG)](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg) · [release page and checksums](https://github.com/BillWGong/dsh-go-mac/releases/tag/v2.4.0) (`SHA256SUMS`, `update.json`). The in-app updater reads the update manifest first and verifies SHA-256. Unsigned build: if Gatekeeper blocks first open, right-click → Open or run `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`.

**Requirements**: Apple Silicon (arm64), macOS 12+; Mac Control (DSH Computer Use) requires macOS 14+. Only the full offline-runtime DMG is published; there is no Slim installer.

**Known limitations**: true incremental updates (Sparkle 2) require Developer ID signing and notarization; builds are ad-hoc signed with no certificate, so this release keeps SHA-256-verified full DMG updates. External agent backends need the corresponding CLI installed locally. See [CHANGELOG](docs/changelog.md) for the full list.

> Skydive is not developed in this release; please wait for the next version.

---

## v2.1.1 — macOS credential saving fix

Fixes macOS credential saving ([#7](https://github.com/BillWGong/dsh-go-mac/issues/7)) and includes the desktop workflow, distribution infrastructure and brand consistency work from 2.1.0 (withdrawn because of that bug; 2.0.1 was an internal build).

| | |
| :--- | :--- |
| **Credential saving fix (#7)** | DeepSeek API key, custom provider keys and other secrets on macOS now use the login keychain (`usesDataProtectionKeychain=false`), fixing `-34018` on ad-hoc signed builds |
| **Menu-bar agent + Quick Task** | The status item shows the live turn, elapsed time, pending approvals and host; Quick Task or global ⌥Space sends a task to the current chat or a new chat |
| **Self-hosted mirror + update feed** | `dshgomac.lz-s.cn/download/...` mirror and `/updates/latest.json` manifest; SHA-256 verified, with GitHub Releases / `update.json` / API / accelerators as fallbacks |
| **Unified safe area & brand** | Custom top-bar pages clear the traffic lights; exports and permission prompts use DSH Go Mac / `dsh-go-mac` |

---

## v2.0.0 — DSH 0.3 and official Computer Use

The macOS port is caught up with upstream `1.6.1 → 1.9.2`, and the bundled runtime moves to `macos-r8` (DSH `0.3.0-rc.1` + Node.js 24.22.3). The headline is Mac control: it is now DeepSeek's official **Computer Use**, which pairs with **DeepSeek-V4.1-Flash-1214** to see and operate apps on this Mac.

| | |
| :--- | :--- |
| **Computer Use** | Official `DSH Computer Use`: accessibility tree + screenshots, background clicks, typing, scrolling and menus; per-app approval, resettable |
| **New DeepSeek model** | V4.1-Flash-1214 is trained for computer use; long action chains are faster and steadier |
| **Timeline** | Tasks and Activity Stream progress; pause, resume, reprioritise, leave notes |
| **Connectors & MCP** | Add, edit, test, reconnect and sign in entirely in the app |
| **Execution hosts** | Run a conversation here or on a saved SSH computer |
| **Visual replies** | Interactive cards, charts and in-chat HTML mini-apps |
| **Composer & reading** | Full-screen editing, push-to-talk, 8–32 chat font size, yearly heatmap |
| **Slim Mode** | Tuck away Companion Cabin, Tavern, desktop pet, Whale Island and Community |
| **Plugin Market** | DSH Go Market + community catalog with install counts and likes |
| **Companion Porch** | Visits are phone-to-phone; the Mac keeps the local UI and memories |

The full list is in [CHANGELOG](docs/changelog.md). Features macOS does not have (Live Activities, Android phone control, Android Shell, tawcroot, SAF folder sharing, native video wallpaper) are hidden or degraded in the UI.

<p align="center"><img src="docs/images/demo.gif" alt="DSH Go Mac screen recording: thinking, tool calls, run details" width="100%"></p>

<p align="center"><sub>A real recording, no speed-up. One tool-using task, from thinking to run details.</sub></p>

## What it is

A macOS client that connects to your existing DeepSeek Harness, or runs the Node + DSH engine bundled in the app.

It does not replace the engine; it puts **the whole run** in front of you: time, steps, changed files; trajectory, diff, files, progress, context. Tap a change for the diff, tap the trajectory to replay every step.

![Run details](docs/images/run-detail.jpg)

## Three differences

**The run is a first-class citizen.** Chat streams are good at reading, not at seeing. Approvals and questions surface out of the message list instead of hiding 40 messages down.

**Same engine, no migration.** The app detects a running official DSH on first launch; connecting reads the same `~/.dsh`, with conversations, models and plugins intact. You can also switch to the bundled engine, or use SSH / DSH Remote.

![Connecting to the official DSH](docs/images/official-mode.jpg)

**Native, not a wrapper.** Flutter UI + Swift platform layer + native Node. No Electron, no embedded browser. Allow / Deny on a notification is a real system notification; windows, the menu bar, file panels, PDF, speech and the pet are native macOS.

## Three ways to connect

| Mode | For | What it does |
| :--- | :--- | :--- |
| **Local DSH · official** | You already run DeepSeek Harness | Connects to the official DSH on this Mac, sharing conversations, models and plugins without touching its data |
| **Local DSH · bundled** | You want it to just work | Ships Node 24 + DSH; installs a ~1 GB runtime on first use |
| **Remote** | The engine lives elsewhere | SSH / DSH Remote as on the phone; a phone can also SSH into this Mac's bundled engine |

## Install

```bash
# One command (recommended)
brew install --cask BillWGong/tap/dsh-go-mac

# Or the DMG (Apple Silicon / macOS 12+)
open https://github.com/BillWGong/dsh-go-mac/releases/latest
open "/Applications/DSH Go Mac.app"

# If Gatekeeper blocks the unsigned build
xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"
```

## Architecture

```text
DSH Go Mac
├─ app/lib/                  Flutter UI (the upstream one)
│  ├─ macos/                 local engine, official DSH discovery, window modes, phone link
│  └─ …                      chat, tavern, companion room, plugins, sharing
├─ app/macos/                Swift platform layer
│  ├─ MacHost.swift          windows, menu, deep links, MethodChannels
│  ├─ MacNotify.swift        system notifications with in-place Allow / Deny
│  ├─ MacFiles.swift         files, save panels, PDF, folders
│  ├─ MacVoice.swift         SFSpeechRecognizer + AVAudioEngine
│  └─ MacPetOverlay.swift    pet overlay (frame sequences)
├─ runtime/                  build-time: Node + DSH + patch chain + bridge
└─ tooling/                  build, release and verification scripts
```

Each capability is mapped, not translated:

| Capability | Android upstream | macOS |
| :--- | :--- | :--- |
| Local engine | PRoot + Ubuntu + Node | native Node 24 + DSH |
| Notifications | NotificationChannel | UNUserNotificationCenter |
| Files | SAF / ContentResolver | NSOpenPanel / NSSavePanel |
| PDF | PdfRenderer | PDFKit |
| Speech | SpeechRecognizer | SFSpeechRecognizer + AVAudioEngine |
| Pet | overlay window | borderless NSPanel + frame sequences |
| Deep links | Intent filter | NSAppleEventManager / open urls |
| Mac control | accessibility | DSH official Computer Use (macOS 14+, see [notes](docs/macos/mac-control.md)) |

## Status

| | |
| :--- | :--- |
| ✅ Daily driver | local engine, official link, remote, notification approvals, files/PDF/speech, pet, phone link, share cards, in-app updates |
| ✅ v2.4.0 | Performance and size work, engine `macos-r9`, desktop Hive, Mission Control, Deliverables, Agent Hub, Announcement Center, 2027 New Year moment, native window safe area, Insights off by default |
| ✅ v2.1.1 | macOS credential saving fix (#7), menu-bar agent + ⌥Space Quick Task, download mirror & update feed, unified safe area, brand consistency |
| ✅ v2.0.0 | DSH 0.3, official Computer Use, Timeline, Connectors & MCP, execution hosts, visual replies, Slim Mode, new Plugin Market |
| 🚧 Not yet | signing/notarization, Intel builds, native video wallpaper |
| ❌ Out of scope | Intel Macs, Windows |

<details>
<summary><b>FAQ</b></summary>

**How is this related to the official client?** Another client for the same engine. Connecting to the official DSH shares conversations, models and plugins without migrating data.

**Why ~190 MB for the installer and another ~1 GB?** The app carries a compressed (xz) Node + DSH runtime and the official `DSH Computer Use` helper; the runtime is unpacked only when you first use the bundled engine. Mac control uses the bundled engine and is not loaded in official mode.

**SSH host fails to save?** Remote secrets are stored in a 0600 file (ad-hoc signing has no Keychain entitlement) at `~/Library/Application Support/io.github.billwgong.dshgomac/remote-secrets.json`.

**Where did Delete chat go?** It needs bundled runtime `macos-r8`. Reinstall the runtime from Settings › Local engine (conversations can be kept); official mode does not support deletion.

**Why doesn't a video wallpaper play?** The native video texture is not ported to macOS yet; it shows the first frame. Image and frame wallpapers work.

**“dsh_go is damaged”?** That was the 1.5.0 DMG, fixed in 1.5.1. Download the latest v2.4.0; the disk image contains “DSH Go Mac.app”, which replaces the old install directly.

</details>

<details>
<summary><b>Build and test from source</b></summary>

```bash
git clone https://github.com/BillWGong/dsh-go-mac.git
cd dsh-go-mac

bash runtime/build-runtime-macos.sh   # bundled runtime (2–5 minutes)
bash tooling/build-macos.sh --dmg     # .app and DMG

cd app
flutter analyze
flutter test test/macos
flutter test test/chat test/state
```

Requires a full Xcode, Flutter 3.47.x, Apple Silicon and about 8 GB of free disk.

</details>

---

## License and attribution

AGPL-3.0. The UI comes from [ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go) (AGPL-3.0); the engine is [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness); the platform layer is rewritten in Swift. See [NOTICE](NOTICE).

> Unofficial community project, not affiliated with DeepSeek.

<div align="center">

**Most important: star the original project → [ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go)**

[![Star the original](https://img.shields.io/github/stars/ccch1mneyyy/dsh-go?style=for-the-badge&logo=github&label=STAR%20THE%20ORIGINAL)](https://github.com/ccch1mneyyy/dsh-go)

</div>
