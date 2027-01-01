<p align="center">
  <img src="app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png" alt="" width="88">
</p>

<h1 align="center">DSH Go Mac</h1>

<p align="center">
  <b>DeepSeek Harness on your Mac, doing the work with you.</b><br>
  Press <kbd>⌥</kbd> <kbd>Space</kbd> to start a task, follow it from the menu bar, and come back to review the changes.
</p>

<p align="center">
  <a href="https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg"><img src="docs/images/readme/download.svg" alt="Download DSH Go Mac v2.4.0 full installer" width="196"></a>
  <br>
  <sub>v2.4.0 · Apple Silicon · macOS 12+ · 191 MB</sub>
</p>

<p align="center">
  <a href="https://dsh.billw.top/">Website</a>　·　<a href="https://www.bilibili.com/video/BV1njxJ6WE59/">Demo</a>　·　<a href="https://github.com/BillWGong/dsh-go-mac/releases/latest">Releases &amp; checksums</a>　·　<a href="README.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/images/readme/workspace.webp" width="100%" alt="DSH Go Mac running a Python progress-bar script. On the left the terminal output and the diff of progress.py; on the right the duration and tool calls.">
  <br>
  <sub>One real task. Results on the left, every step on the right; open “Changes” to see the file diff.</sub>
</p>

## Why DSH Go Mac

Upstream DSH Go also ships a macOS app. DSH Go Mac is an independently maintained Mac client that focuses on finishing a task from the desktop:

- **Quick Task**: <kbd>⌥</kbd> <kbd>Space</kbd> opens it; the task runs on this Mac or a remote host, the window can close, and progress stays in the menu bar.
- **Mission Control and Deliverables Center**: waiting for approval, waiting for input, running, disconnected, failed, completed and ready-for-review tasks in one place. Delivery conditions are checked against real files and command exit codes, never the model's claim.
- **Native notification approvals**: approve or deny tool calls straight from the system notification.
- **Hive for the desktop**: three columns on wide windows, two columns with a collapsible inspector on medium widths; rooms, members, tasks and devices side by side.
- **DSH Insights is off by default**: nothing is collected, queued or sent, and no install id exists, until it is explicitly turned on.
- **Independent update and build pipeline**: the DMG's SHA-256 is verified, builds are per architecture, and low-memory Macs are tuned for.

Feature parity and differences are recorded in [docs/macos/README.md](docs/macos/README.md) (Chinese).

## Download and platform support

| Installer | Architecture | Notes | Status |
| :--- | :--- | :--- | :--- |
| [dsh-go-mac-2.4.0-macos-arm64.dmg](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg) | arm64 | Full installer with the offline runtime | Released |
| [Homebrew Cask](https://github.com/BillWGong/homebrew-tap) | arm64 | `brew install --cask BillWGong/tap/dsh-go-mac` | Released |
| Intel (x64) installer | x64 | Since v2.4.1 the build accepts `--arch x64`; test build status in [Issue #10](https://github.com/BillWGong/dsh-go-mac/issues/10) | In testing |
| Slim installer (runtime downloaded on demand) | arm64 / x64 | `--slim` builds work; not published as a release asset yet | Planned |

Requirements: Apple Silicon (arm64) and macOS 12+; Mac Control (DSH Computer Use) needs macOS 14+. v2.4.0 is ad-hoc signed and not notarized by Apple. If Gatekeeper blocks the first open, right-click → Open, or run:

```bash
xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"
```

## Getting started

Download the installer and drag **DSH Go Mac** into Applications. On first launch, choose where tasks run.

- **New to DSH**: pick “This Mac” to unpack the bundled engine, then configure a model. No separate Node.js install is needed.
- **Official DSH already on this Mac**: connect to it and keep its conversations, models and plugins. Keep the official DSH running while using it.
- **The project lives on another machine**: connect over SSH or DSH Remote and tasks run on that host.

The bundled engine installs offline and takes about 1 GB together with the app. Cloud models still need a network connection and the provider's login or API key.

## Try the task from the screenshot

Open an empty local project, press <kbd>⌥</kbd> <kbd>Space</kbd> in the current session and paste this into Quick Task:

> Create progress.py in the current directory and simulate a download progress bar in Python 3. Print one line every half second, from 5% to 100%, 20 lines in total. Use only the standard library and do not download anything. Run the script afterwards and confirm it prints 20 lines.

To let the Deliverables Center check the file, expand “Add delivery conditions” before sending and enter `progress.py`. You can add your own verification command too, for example `test -s progress.py` to check the file is not empty.

- **While a task runs**, follow it from the menu bar. Approval requests can be allowed or denied directly from the system notification.
- **When you come back**, open “Trajectory” for the commands the agent ran and “Changes” to review code line by line. File checks only confirm the task created or updated a file; behaviour still depends on what the run printed.

<details>
<summary>Watch the app in action</summary>

![Screen recording of DSH Go Mac: from a prompt to tool calls and results](docs/images/demo.gif)

</details>

## Native macOS integration

| Capability | Notes |
| :--- | :--- |
| Native windows and menus | AppKit window, transparent title bar, traffic-light safe area, native menus, ⌘, settings, quit confirmation |
| Menu bar agent | Task progress lives in the menu bar; tasks keep running with the window closed; start at login (macOS 13+, quiet in the background) |
| Global shortcut | <kbd>⌥</kbd> <kbd>Space</kbd> Quick Task |
| Notification approvals | Allow or deny tool calls from the system notification without switching back |
| Files and clipboard | Drag and drop files/folders, paste images and files from the clipboard, Finder integration, PDF preview |
| Voice and desktop pet | System speech, pet overlay (rendered by swapping layers) |
| Performance modes | Minimal performance mode and automatic mode driven by memory pressure, thermal state and window state |
| Updates | Built-in DMG updater that re-verifies SHA-256 before opening the disk image |

## Agent Hub and Hive

**Agent Hub** connects external agent backends (ACP, external CLIs). Install the matching CLI on the host that runs the task; the app only discovers and connects.

**Hive** organises several agents by room. On wide windows the room list is on the left, messages and collaboration in the middle and devices, members and tasks on the right. Room search, unread marks, device switching and multi-agent behaviour follow upstream.

## Mission Control and Deliverables Center

**Mission Control** gathers tasks that are waiting for approval, waiting for input, running, disconnected, failed, completed or ready for review, and stays consistent with the chat screen:

- A dropped connection only marks a task “disconnected”, never completed; after reconnecting it resumes or settles according to the Host's real state.
- User cancellation and failure are recorded separately. After an app restart, tasks that had not finished show as “disconnected” instead of staying “running” forever.
- Turning DSH Insights off has no effect on the task lifecycle.

The **Deliverables Center** checks the delivery conditions when a task ends: files expected to be created or updated, and build or test commands that must pass. Files only count when they really changed inside the task window, commands only count exit code 0, and tasks on remote hosts are explicitly marked unverified.

## Local and remote workflows

- **Local**: bundled DSH runtime (Node.js + DSH + bridge), or connect directly to an official DSH already installed on the Mac.
- **SSH**: built-in SSH client to a remote host with the same sessions, approvals and terminal.
- **DSH Remote**: relay / WebRTC tunnel with session backup and reconciliation.
- Multi-host switching, device management, session search and safe deletion share the upstream implementation.

## Performance and low-memory Macs

- “Minimal performance mode” and an automatic mode that picks effect levels from physical memory, thermal state and memory pressure; manual choices always win.
- Measured on the same M1 8 GB Mac for v2.4.0 (from the v2.4.0 changelog): warm launch to the window about 0.9–1.3 s, normal quit about 0.3–1.7 s with no leftover processes, engine bridge ready in about 4.6 s; idle app CPU about 0.5%, idle engine CPU 0%.
- The full installer is about 191 MB, the unpacked app about 249 MB and the bundled runtime about 713 MB unpacked; Slim builds download the runtime on demand.

Results differ across machines and OS versions; the project does not publish unmeasured performance numbers.

## Installation

### Installer

1. Download the DMG for your architecture and check its SHA-256 (next section).
2. Open the DMG and drag **DSH Go Mac** into Applications.
3. On first launch, choose the bundled engine, the official DSH or a remote host.

### Homebrew

```bash
brew install --cask BillWGong/tap/dsh-go-mac
```

### Verify the download

Compare `shasum -a 256` with [SHA256SUMS](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/SHA256SUMS) on the same release; do not open the file if they differ:

```bash
shasum -a 256 dsh-go-mac-2.4.0-macos-arm64.dmg
```

### Build from source

You need full Xcode, Flutter 3.47.7, Node.js, npm and Python 3. The first build downloads runtime dependencies.

```bash
git clone https://github.com/BillWGong/dsh-go-mac.git
cd dsh-go-mac
bash runtime/build-runtime-macos.sh              # host arch; or ARCH=x64
bash tooling/build-macos.sh --dmg                # or --arch x64 / --slim
cd app
flutter analyze --no-fatal-infos
flutter test test/macos
```

## Architecture compatibility

| Environment | Support | Notes |
| :--- | :--- | :--- |
| Apple Silicon native (arm64) | Supported | Default release architecture |
| Apple Silicon under Rosetta 2 (x64 process) | Works, one notice per version | Native is faster and uses less power; the notice offers to quit and reopen |
| Intel Mac (x64 native) | In testing since 2.4.1 | Needs the x64 installer (x64 runtime + x64 app); an installer with only an arm64 runtime is refused before launch with a link to the releases page |
| Unknown / other | Not guessed | Treated as unknown; mismatched binaries are never started |

Before installing or starting a runtime, the app compares the runtime manifest's `abi` with the current process architecture and refuses a mismatch with a clear message. The diagnostics show hardware architecture, app/process architecture, runtime architecture and translation state.

## Privacy and DSH Insights

- Off by default: nothing is collected, queued or sent, and no install id exists, until it is turned on in Settings → Privacy & Sharing.
- When on, only whitelisted aggregates are sent: version, OS major version, process and hardware architecture, feature usage counts, task done/failed/cancelled counts, update stages and error categories (no raw error text).
- Never collected: chat content, prompts, file paths or names, commands, keys, host names. No device fingerprinting; small samples are suppressed.
- You can turn it off, withdraw consent, and view or delete stored data at any time; turning it off leaves every core feature working.

More in [docs/macos/README.md](docs/macos/README.md) (Chinese).

## Relationship with upstream

DSH Go Mac is a third-party macOS client maintained independently by [BillWGong](https://github.com/BillWGong):

- Based on [DSH Go by ccch1mneyyy and contributors](https://github.com/ccch1mneyyy/dsh-go) (AGPL-3.0), sharing the Flutter UI, protocol packages and runtime patch chain.
- Uses the [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) engine.
- Not affiliated with the upstream team or DeepSeek. The macOS platform layer, Quick Task, Mission Control, Deliverables Center, Insights and update pipeline are maintained by this project.

## Roadmap

- **v2.4.1 (RC, in testing)**: task lifecycle settlement across disconnects and reconnects, Insights coverage and metric definitions, update source cleanup, parameterized Intel x64 builds and runtime architecture checks.
- **Intel (x64)**: build pipeline is parameterized; not declared supported until a test build is verified.
- **Skydive for Mac**: beta, off by default, no cloud features today.
- **Upstream sync**: file-by-file merges that keep Mac-only capabilities and branding.

## Contributing

- Read [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md) before sending a change.
- Minimal checks: `git diff --check`, `cd app && flutter analyze --no-fatal-infos`, the relevant `flutter test` files, and `python3 -m unittest discover -s tooling -p 'test_*.py'` (Python 3.10+) for runtime or tooling changes.
- For bugs, include the macOS version, chip architecture, app version and reproduction steps. Never paste API keys or private chat content into an issue.

## Maintainer recruitment

The project is maintained by one person; help is welcome with:

- macOS native work (Swift / AppKit) and Flutter desktop polish;
- Intel (x64) real-hardware verification and performance testing;
- documentation, user guides and Chinese/English proofreading;
- issue triage and reproduction.

Say hello in an issue or discussion and mention what you would like to work on.

## License and acknowledgements

- Released under [AGPL-3.0](LICENSE) (`sdk/` and `examples/` are MIT).
- Upstream DSH Go, DeepSeek Harness and their dependencies are credited in [NOTICE](NOTICE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Thanks to [ccch1mneyyy](https://github.com/ccch1mneyyy) and the DSH Go contributors, and to [DeepSeek](https://github.com/deepseek-ai) and the DeepSeek Harness team.

[Changelog](docs/changelog.md) · [Report an issue](https://github.com/BillWGong/dsh-go-mac/issues/new/choose) · [Security](SECURITY.md) · [Brand assets](ASSETS.md)
