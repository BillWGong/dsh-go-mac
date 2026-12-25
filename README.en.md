<div align="center">

<img src="docs/images/banner.svg" alt="DSH Go Mac — DeepSeek Harness, native on macOS" width="100%">

<br/>

<p>
  <a href="https://github.com/BillWGong/dsh-go-mac/releases/latest"><img src="https://img.shields.io/github/v/release/BillWGong/dsh-go-mac?style=for-the-badge&label=release&color=35E0C8" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-12%2B%20%C2%B7%20Apple%20Silicon-0B1E2B?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 12+ Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-6AA8FF?style=for-the-badge" alt="AGPL-3.0"></a>
  <a href="https://github.com/ccch1mneyyy/dsh-go"><img src="https://img.shields.io/badge/upstream-1.9.2-5EEAD4?style=for-the-badge&logo=github&logoColor=white" alt="Upstream 1.9.2"></a>
  <a href="https://github.com/BillWGong/dsh-go-mac/stargazers"><img src="https://img.shields.io/github/stars/BillWGong/dsh-go-mac?style=for-the-badge&color=FEBC2E&label=stars" alt="Stars"></a>
</p>

<p><b>Treat the run as the interface.</b><br/>
A desktop agent client designed for macOS: bundled local engine, menu-bar + global-shortcut Quick Task, transparent Mac Control permissions, and one view for local and remote hosts.</p>

<p>
<a href="https://dshgomac.lz-s.cn/download/2.1.1/dsh-go-mac-2.1.1-macos-arm64.dmg?v=dfc42d65"><b>Download DMG (mirror)</b></a> ·
<a href="https://github.com/BillWGong/dsh-go-mac/releases/latest">GitHub Releases fallback</a> ·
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

## v2.4.0 — a desktop agent client for macOS (candidate)

This release fixes macOS credential saving ([#7](https://github.com/BillWGong/dsh-go-mac/issues/7)) and includes the desktop workflow, distribution infrastructure and brand consistency work from 2.1.0 (withdrawn because of that bug; 2.0.1 was an internal build).

| | |
| :--- | :--- |
| **Credential saving fix (#7)** | DeepSeek API key, custom provider keys and other secrets on macOS now use the login keychain (`usesDataProtectionKeychain=false`), fixing `-34018` on ad-hoc signed builds; write failures log the underlying error without any secret value |
| **Menu-bar agent + Quick Task** | The status item shows the live turn, elapsed time, pending approvals and host; Quick Task or global ⌥Space sends a task to the current chat or a new chat. State comes from real runtime sessions; no clipboard/screen access, no approval bypass |
| **Self-hosted mirror + update feed** | `dshgomac.lz-s.cn/download/...` mirror and `/updates/latest.json` manifest; the app asks the mirror first and verifies SHA-256, falling back to GitHub Releases / `update.json` / API / accelerators |
| **Unified desktop safe area** | Terminal, session search, output, media viewers, diff, forum, launch/wallpaper editors, companion log, Bot chat and more all clear the traffic lights; drag, double-click zoom, ⌘, Settings and centered glass sheets |
| **Brand consistency** | Export posters, screenshot/long-image filenames, share-code filenames/metadata and permission prompts use DSH Go Mac / `dsh-go-mac`; upstream credit, AGPL, `dshgo://` and `.dshgo` compatibility stay intact |
| **Insights** | On by default (first-run explains scope; turn off/delete anytime; explicit declines/deletions stay off), label `2.4.0-mac` |
| **First-run & credit** | Download-source notice points to this repository's GitHub Releases; Settings/About separate the port project, maintainer and upstream author; stale Star claim and phone wording cleaned up |
| **Whale Island 3D** | The live WebView scene is not ported to macOS yet; the bundled themed 3D render preview is shown |

**Download**: [self-hosted mirror (recommended)](https://dshgomac.lz-s.cn/download/2.1.1/dsh-go-mac-2.1.1-macos-arm64.dmg?v=dfc42d65) · [GitHub Releases](https://github.com/BillWGong/dsh-go-mac/releases) · checksums in `SHA256SUMS` / `update.json`. Unsigned build: if Gatekeeper blocks first open, right-click → Open or run `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`.

**Known limitations**: true incremental updates (Sparkle 2) require Developer ID signing and notarization; builds are ad-hoc signed with no certificate, so 2.1.1 keeps SHA-256-verified full DMG updates plus the self-hosted manifest. Upstream 2.1.x Agent Hive depends on the newer `agent-host` runtime protocol, which the bundled DSH 0.3.0-rc.1 runtime does not include, so no placeholder entry was added. See [CHANGELOG](docs/changelog.md).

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
| ✅ v2.1.1 | macOS credential saving fix (#7), menu-bar agent + ⌥Space Quick Task, download mirror & update feed, unified safe area, brand consistency, Insights on by default |
| ✅ v2.0.0 | DSH 0.3, official Computer Use, Timeline, Connectors & MCP, execution hosts, visual replies, Slim Mode, new Plugin Market |
| 🚧 Not yet | signing/notarization, Intel builds, native video wallpaper |
| ❌ Out of scope | Intel Macs, Windows |

<details>
<summary><b>FAQ</b></summary>

**How is this related to the official client?** Another client for the same engine. Connecting to the official DSH shares conversations, models and plugins without migrating data.

**Why ~350 MB for the app and another ~1 GB?** The app carries a compressed Node + DSH runtime and the official `DSH Computer Use` helper; the runtime is unpacked only when you first use the bundled engine. Mac control uses the bundled engine and is not loaded in official mode.

**SSH host fails to save?** Remote secrets are stored in a 0600 file (ad-hoc signing has no Keychain entitlement) at `~/Library/Application Support/io.github.billwgong.dshgomac/remote-secrets.json`.

**Where did Delete chat go?** It needs bundled runtime `macos-r8`. Reinstall the runtime from Settings › Local engine (conversations can be kept); official mode does not support deletion.

**Why doesn't a video wallpaper play?** The native video texture is not ported to macOS yet; it shows the first frame. Image and frame wallpapers work.

**“dsh_go is damaged”?** That was the 1.5.0 DMG, fixed in 1.5.1. Download 2.1.1; the disk image contains “DSH Go Mac.app”, which replaces the old install directly.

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
