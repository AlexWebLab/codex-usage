# Codex Usage

See how much Codex allowance you have left from your Mac's menu bar. The app shows the allowance windows available to your account, for example `5h 75% · 7d 42%`. Click the menu bar item for progress bars, reset times, and connection status.

Codex Usage is a free, independent AlexWebLab project. [Project website](https://codex-usage.alexweblab.com) · [MIT license](LICENSE)

## Install

You need an Apple silicon Mac running macOS 14 or later, the separately installed Codex CLI, and a ChatGPT account with Codex access. [Install the Codex CLI](https://learn.chatgpt.com/docs/cli)

1. Download `Codex-Usage-macOS-arm64.zip` from GitHub. The release page lists its SHA-256 checksum. [Download for Mac](https://github.com/AlexWebLab/codex-usage/releases/latest/download/Codex-Usage-macOS-arm64.zip) · [Latest release](https://github.com/AlexWebLab/codex-usage/releases/latest)
2. Unzip the download, drag **Codex Usage** into **Applications**, and open it from Finder.
3. The app uses ad-hoc signing and is distributed without Apple notarization. If macOS blocks the first launch, verify that the ZIP came from the release above. After trying to open it, go to **System Settings → Privacy & Security**, click **Open Anyway**, then confirm. If that option is unavailable or you'd prefer to inspect the app first, use the source build below. [Apple's guide to opening downloaded apps](https://support.apple.com/en-us/102445)
4. Click the gauge in your menu bar. The app uses your existing Codex ChatGPT login or shows **Sign in with ChatGPT** when needed.

To verify the ZIP, compare the following command's output with the SHA-256 on the release page. Run it from the folder containing the download.

```sh
shasum -a 256 Codex-Usage-macOS-arm64.zip
```

## Build from source

Use Apple Command Line Tools or Xcode with a macOS SDK and Swift 6.2 or later. The toolchain has its own macOS requirements. For example, Xcode 26 with Swift 6.2 requires macOS Sequoia 15.6 or later. The finished app targets macOS 14 or later. [Apple's Xcode requirements](https://developer.apple.com/xcode/system-requirements/)

```sh
git clone --branch v0.1.0 https://github.com/AlexWebLab/codex-usage.git
cd codex-usage
swift --version
./scripts/test.sh
./scripts/build-app.sh
open "dist/Codex Usage.app"
```

The build produces an ad-hoc-signed `dist/Codex Usage.app` and `dist/Codex Usage.zip`. Move the app to **Applications** before enabling launch at login. Quit any running copy before replacing it with a new build.

## Use the menu bar app

- **See what's left.** The menu bar shows each usage window Codex reports. Some accounts have one window. The popover shows percentages, countdowns, exact reset times when available, the reported plan, and when the last successful check ran.
- **Refresh usage.** The app checks at startup, every minute while awake, when you open the popover, after wake, and at the reported reset time. Click refresh or press ⌘R for a check now. If the connection drops, the last successful values stay visible with a stale marker while the app retries.
- **Get low-allowance alerts.** Turn on notifications in Settings and allow them in macOS. The app alerts when a window crosses 20%, 10%, or 5% remaining. A jump across several thresholds sends one alert for that window. Enabling alerts or restarting sets a baseline from the next reading.
- **Launch at login.** After moving the app to Applications, enable **Launch at login** in Settings. If registration needs attention, use **Open Login Items**.
- **Choose a Codex executable.** The app discovers Homebrew, npm, and NVM installs automatically. Under **Settings → Advanced**, choose a different executable, restore automatic discovery, or reconnect.

The app reads account and allowance information through the installed Codex CLI's App Server. Usage checks do not start a model turn. Codex manages credentials, and signing in from the menu bar updates the shared CLI account. The app has no backend and stores preferences locally without keeping a usage history. [Codex App Server protocol](https://learn.chatgpt.com/docs/app-server#auth-endpoints)

## Check allowance from a terminal or agent

Run the bundled executable with `--diagnose` after installing the app in Applications.

```sh
"/Applications/Codex Usage.app/Contents/MacOS/CodexUsage" --diagnose
```

The command prints the remaining percentage and reset countdown for each reported window. It leaves out your email and credentials and closes its CLI subprocess before exiting. To test a custom executable, append `--codex-path /absolute/path/to/codex`. A locally built app can run the same command from `dist/Codex Usage.app/Contents/MacOS/CodexUsage`.

An agent can run this check at a checkpoint and pause if any reported window is at or below a cutoff you choose. Treat a nonzero exit or `No usage windows reported.` as unknown allowance. The command reports usage and leaves the decision to the agent.

## Development

- `CodexUsageCore` handles executable discovery, the Codex App Server connection, allowance models, and alert thresholds. `CodexUsage` provides application state, the SwiftUI menu bar, notifications, and login items.
- `./scripts/test.sh` runs the Swift tests. Transport and state tests use fixture subprocesses and sample accounts.
- `./scripts/check-popover.sh` captures the native menu bar item and popover with sample data under `.build/`. Pass `.build/settings-probe.json --probe-settings` to capture Settings. Pass `.build/single-window.json --probe-single-window` to check the one-window layout.
- `pnpm --dir site install` installs the landing page dependencies. Use `pnpm --dir site dev` to preview the site or `pnpm --dir site build` to create the static output.
