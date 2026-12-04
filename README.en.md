<div align="center">

<img src="docs/images/banner.svg" alt="DSH Go Mac — DeepSeek Harness, native on macOS" width="100%">

<br/>

<p>
  <a href="https://github.com/BillWGong/dsh-go-mac/releases/latest"><img src="https://img.shields.io/github/v/release/BillWGong/dsh-go-mac?style=for-the-badge&label=release&color=35E0C8" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-12%2B%20%C2%B7%20Apple%20Silicon-0B1E2B?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 12+ Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-6AA8FF?style=for-the-badge" alt="AGPL-3.0"></a>
  <a href="https://github.com/ccch1mneyyy/dsh-go"><img src="https://img.shields.io/badge/upstream-1.6.1-5EEAD4?style=for-the-badge&logo=github&logoColor=white" alt="Upstream 1.6.1"></a>
  <a href="https://github.com/BillWGong/dsh-go-mac/stargazers"><img src="https://img.shields.io/github/stars/BillWGong/dsh-go-mac?style=for-the-badge&color=FEBC2E&label=stars" alt="Stars"></a>
</p>

<p><b>Treat the run as the interface.</b><br/>
A native macOS client for DeepSeek Harness. The same Flutter UI, the platform layer rewritten in Swift, and no Linux for the local engine.</p>

<p>
<a href="https://github.com/BillWGong/dsh-go-mac/releases/latest"><b>Download DMG</b></a> ·
<a href="https://github.com/BillWGong/homebrew-tap">brew install --cask BillWGong/tap/dsh-go-mac</a> ·
<a href="https://www.bilibili.com/video/BV1njxJ6WE59/">Demo</a> ·
<a href="https://dsh.billw.top/">Site</a> ·
<a href="README.md">简体中文</a>
</p>

</div>

> [!IMPORTANT]
> **Star the original project first: [ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go)**
>
> This repo is only a port. Without the original DSH Go, DSH Go Mac would not exist.
>
> [![Star the original](https://img.shields.io/github/stars/ccch1mneyyy/dsh-go?style=for-the-badge&logo=github&label=STAR%20THE%20ORIGINAL)](https://github.com/ccch1mneyyy/dsh-go)

---

## v1.5.1 — caught up with upstream 1.0.16 → 1.6.1

The macOS port folds in every upstream feature from the last month and moves the bundled runtime to `macos-r7` (DSH 0.2.2-rc.1, 229 Android-shared patches).

| | |
| :--- | :--- |
| **Voice calls** | One key in the header, interruptible, live captions, adjustable pause; macOS uses the system recognizer, no model download |
| **Long-press selection** | Cross-screen selection with glass handles; copy, quote, share, read aloud, select all |
| **Remote hosts** | Encrypted chat backup and restore; the host's DSH web app inside the app when supported |
| **Tavern** | Tavern Helper scripts, MVU variables, web chat import, faster large cards, whole-block context trimming |
| **New Info panel** | Time, steps, changed files, tokens/sec, context use, plus workspace PR checks and review |
| **Companion room** | Full mode: she works in her own DSH session, with multiple companions and calls |
| **Sound and haptics** | Distinct rhythm for send, done, approval, question and error; macOS degrades to interface sounds |
| **Whale launch** | About four seconds, tap to skip; a still icon under Reduce Motion |
| **More** | Chat search, AI-made pets, long share images, plugin-market risk notice, one-month card, collapsible tool output |

The full list is in [CHANGELOG](docs/changelog.md). Features macOS does not have (Live Activities, Android phone control, Android Shell, tawcroot, native video wallpaper) are hidden or degraded in the UI.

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
| **Local DSH · bundled** | You want it to just work | Ships Node 24 + DSH; installs a ~750 MB runtime on first use |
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
| Mac control | accessibility | Peekaboo (macOS 15+, see [notes](docs/macos/mac-control.md)) |

## Status

| | |
| :--- | :--- |
| ✅ Daily driver | local engine, official link, remote, notification approvals, files/PDF/speech, pet, phone link, share cards, in-app updates |
| ✅ v1.5.0 | voice calls, long-press selection, remote backup, tavern scripts, Info panel, PR tracking, companion room full mode, sound and haptics, whale launch |
| 🚧 Not yet | signing/notarization, Intel builds, native video wallpaper |
| ❌ Out of scope | Intel Macs, Windows |

<details>
<summary><b>FAQ</b></summary>

**How is this related to the official client?** Another client for the same engine. Connecting to the official DSH shares conversations, models and plugins without migrating data.

**Why ~290 MB for the app and another ~750 MB?** The app carries a compressed Node + DSH runtime and the macOS 15+ Peekaboo helper; the runtime is unpacked only when you first use the bundled engine. Mac control uses the bundled engine and is not installed in official mode.

**SSH host fails to save?** Remote secrets are stored in a 0600 file (ad-hoc signing has no Keychain entitlement) at `~/Library/Application Support/io.github.billwgong.dshgomac/remote-secrets.json`.

**Where did Delete chat go?** It needs bundled runtime `macos-r7`. Reinstall the runtime from Settings › Local engine (conversations can be kept); official mode does not support deletion.

**Why doesn't a video wallpaper play?** The native video texture is not ported to macOS yet; v1.5.0 shows its first frame. Image and frame wallpapers work.

**“dsh_go is damaged”?** That is the 1.5.0 DMG: Peekaboo was added after the app was signed, which invalidates the signature. Download 1.5.1 or newer. From 1.5.1 the disk image contains “DSH Go Mac.app”, which replaces the old install directly.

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
