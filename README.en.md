<p align="center">
  <img src="app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png" alt="" width="88">
</p>

<h1 align="center">DSH Go Mac</h1>

<p align="center">
  <b>A Mac client for coding with DeepSeek Harness.</b><br>
  Start a task with <kbd>⌥</kbd> <kbd>Space</kbd>, follow it from the menu bar, then review the diff.
</p>

<p align="center">
  <a href="https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg"><img src="docs/images/readme/download.svg" alt="Download the full DSH Go Mac v2.4.0 disk image" width="196"></a>
  <br>
  <sub>v2.4.0 · Apple Silicon · macOS 12+ · 191 MB</sub>
</p>

<p align="center">
  <a href="https://dsh.billw.top/">Website</a> · <a href="https://www.bilibili.com/video/BV1njxJ6WE59/">Demo</a> · <a href="https://github.com/BillWGong/dsh-go-mac/releases/latest">Releases</a> · <a href="README.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/images/readme/workspace.webp" width="100%" alt="DSH Go Mac running a Python progress bar. The terminal output and changes to progress.py are on the left. Timing and tool calls are on the right.">
  <br>
  <sub>A real run. Check the output on the left, inspect each step on the right, and open the diff to review the code.</sub>
</p>

## Get started

[Download the disk image](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg) and drag **DSH Go Mac** into Applications. You can also install it with Homebrew.

```bash
brew install --cask BillWGong/tap/dsh-go-mac
```

**Requires Apple Silicon.** Track Intel support in [issue #10](https://github.com/BillWGong/dsh-go-mac/issues/10). The v2.4.0 build uses an ad hoc signature and has no Apple notarization. You can verify the [SHA-256 checksum](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/SHA256SUMS) before opening it.

On first launch, choose where your tasks will run.

- **New to DSH?** Choose the local engine, let the app unpack it, then configure a model. Node.js is included.
- **Already running DSH on your Mac?** Connect to the official DSH instance to keep using your chats, models and plugins. Leave that instance running.
- **Working on another machine?** Connect over SSH or DSH Remote to run tasks on that host.

You can install the bundled engine offline. The app and engine together take up about 1 GB. Cloud models require an internet connection and a sign-in or API key from your provider.

## Try the task in the screenshot

Open a chat in an empty local project. Press <kbd>⌥</kbd> <kbd>Space</kbd> and paste this into Quick Task.

> Create progress.py in this directory. Use the Python 3 standard library to simulate a download in the terminal. Print one line every half second, from 5% to 100% in 20 lines. Don't download anything. Run the script and check that it prints 20 lines.

To check the deliverable, expand the optional conditions before sending and enter `progress.py` in the file list. You can also add a command such as `test -s progress.py` to check that the file has content.

- **While it runs**, check the menu bar for progress. When the agent needs approval, allow or deny the action from the macOS notification.
- **When you return**, inspect the commands in the trace and review the diff line by line. The file check tells you whether the task created or changed the file. Check the output to see how the script behaved.

<details>
<summary>Watch the app in action</summary>

![Recording of a task in DSH Go Mac, from the initial prompt to tool calls and output](docs/images/demo.gif)

</details>

## Manage work across your Mac

**Mission Control** groups running tasks with those waiting for approval or input. Open **Deliverables** to inspect local files and command exit codes for each task. Check remote files on the host where the task ran.

**Hive** organizes agents into rooms. In a wide window, switch rooms on the left, follow messages and agent activity in the middle, and inspect devices, members and tasks on the right. To connect an external agent through **Agent Hub**, install its CLI on the host that will run it.

**Mac Control** lets an agent interact with apps you authorize. It requires the bundled engine and macOS 14 or later. Screen Recording and Accessibility permissions belong to **DSH Computer Use**. Manage them under Settings → Mac Control. [Permission guide in Chinese](docs/macos/mac-control.md)

## FAQ

<details>
<summary>How do I verify the download?</summary>

Run this in the folder containing the disk image. Compare the result with [SHA256SUMS for v2.4.0](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/SHA256SUMS). If the hashes differ, do not open the file.

```bash
shasum -a 256 dsh-go-mac-2.4.0-macos-arm64.dmg
```

</details>

<details>
<summary>Why does a finished task still say “Running”?</summary>

In v2.4.0, the task status can lag behind the end of a chat turn. Check the command output and files before retrying to avoid running the same task twice. [Follow the fix in PR #11](https://github.com/BillWGong/dsh-go-mac/pull/11)

</details>

<details>
<summary>What does DSH Insights collect?</summary>

Analytics are off by default. Until you opt in, the app creates no analytics installation ID and collects or queues no analytics events. If enabled, Insights receives statistics such as the app version, feature counts and error categories. Chats, files and account details are excluded. You can turn it off and delete your data in Settings → Privacy & Sharing.

This setting applies only to product analytics. Model providers, remote hosts and plugins still process the content you send them.

</details>

<details>
<summary>How do I build from source?</summary>

On an Apple Silicon Mac, install the full Xcode app, Flutter 3.47.7, Node.js, npm and Python 3. The first build needs internet access to fetch runtime dependencies.

```bash
git clone https://github.com/BillWGong/dsh-go-mac.git
cd dsh-go-mac
bash runtime/build-runtime-macos.sh
bash tooling/build-macos.sh --dmg
cd app
flutter analyze --no-fatal-infos
flutter test test/macos
```

[Flutter UI](app/lib/) · [Swift integration](app/macos/Runner/) · [Runtime packaging](runtime/build-runtime-macos.sh) · [Build workflow](.github/workflows/build-macos.yml)

</details>

## Credits and licensing

[BillWGong](https://github.com/BillWGong) maintains DSH Go Mac as an independent macOS client. It builds on [DSH Go by ccch1mneyyy and contributors](https://github.com/ccch1mneyyy/dsh-go) and uses the [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) engine. This project has no affiliation with the upstream team or DeepSeek.

[Changelog](docs/changelog.md) · [Report an issue](https://github.com/BillWGong/dsh-go-mac/issues/new/choose) · [AGPL-3.0](LICENSE) · [Attribution](NOTICE) · [Brand assets](ASSETS.md) · [Third-party licenses](THIRD_PARTY_NOTICES.md)
