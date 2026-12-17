# ApkMac

**Run Android apps on your Mac by double-clicking the `.apk` file.**

ApkMac is a small macOS app for Apple silicon Macs. Open an `.apk` and it runs in its own window
next to your other Mac apps. You don't need an emulator, a virtual machine, or Android Studio.

Under the hood it uses **apksim**, an experimental tool from Google that runs the Android
framework natively on macOS. ApkMac sets apksim up for you and gives it a normal Mac interface.

> [!NOTE]
> apksim is experimental, so many apps work and some don't. See [What to expect](#what-to-expect).

## Download

**[⬇ Download ApkMac for Mac (Apple silicon)](https://github.com/kedarkarkee/apkmac/releases/latest/download/ApkMac.zip)**

Or browse every version on the [Releases page](https://github.com/kedarkarkee/apkmac/releases).

### Requirements

- A Mac with an **Apple silicon** chip (M1 or later). Intel Macs aren't supported.
- **macOS 14 Sonoma** or later.
- About **1 GB of free disk space** and an internet connection the first time you use it.

## Install

1. Open the downloaded `ApkMac.zip`. It unzips to **ApkMac.app**.
2. Drag **ApkMac.app** into your **Applications** folder.
3. Open ApkMac. The first time, macOS will warn you because the app isn't from the App Store
   or a registered Apple developer:
   - Click **Done** (or **Cancel**) on the warning.
   - Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next
     to the ApkMac message. Enter your password if asked.
   - Open ApkMac again and click **Open**.

<details>
<summary>macOS says the app "is damaged" or there's no <b>Open Anyway</b> button</summary>

Run this in **Terminal**, then open ApkMac again:

```sh
xattr -dr com.apple.quarantine /Applications/ApkMac.app
```

This removes the "downloaded from the internet" flag that macOS put on the app.
</details>

## First launch

The first time you open ApkMac, it downloads Google's Android tools. This is a one-time
download of about 280 MB, which takes up about 800 MB once installed. The ApkMac window
shows the progress. When the status turns ready, you can open apps.

There's nothing to configure. ApkMac finds the Android tools if you already have them,
and installs them if you don't.

## Running an Android app

Use any of these:

- **Double-click** an `.apk` file in Finder.
- **Drag** an `.apk` onto the ApkMac window or its Dock icon.
- Click **Choose APK…** in the ApkMac window (or press **⌘O**).

The app opens in its own window. Close the window to quit the app.

> [!TIP]
> If double-clicking an `.apk` doesn't open ApkMac, click
> **Make ApkMac the default for .apk files** in the ApkMac window.

### Options

The ApkMac window also has:

- **Device**: the shape of the device to simulate: Phone, Phone-small, Foldable, Tablet, TV,
  Wear (watch), or Auto (car).
- **Show system bars**: show a pretend Android status bar and navigation bar around the app.
- **Stop**: close an app that is running.

## What to expect

apksim is an early, experimental technology, so:

- **Many apps work, but not all of them.** Apps that rely on Google Play services (Google
  sign-in, Maps, in-app purchases, push notifications), or on hardware like the camera,
  GPS or phone calls, may not work fully or at all.
- **Only single `.apk` files are supported.** Split bundles such as `.xapk`, `.apks` or `.aab` won't open.
- **Some apps are too new or built for other chips.** If an app needs a newer Android version
  or contains code for a processor apksim can't run, ApkMac tells you why it couldn't start.
- Each app keeps its own data between launches, just like on a phone.

## Troubleshooting

| What you see | What to do |
|---|---|
| **The app crashed** | The app hit a problem inside apksim. Click **Show Crash Report** for details. Some apps aren't supported yet. |
| **Signature mismatch / "Reset & Launch"** | You installed a different build of an app you'd opened before. **Reset & Launch** deletes that app's saved data and starts it fresh. |
| **Unsupported ABI or minSdk too high** | The app is built for a different processor or needs a newer Android version. It can't run in apksim yet. |
| **Stopped responding** | The app froze. Close it and try again. |
| **Setup failed** | Check your internet connection and click **Retry** in the ApkMac window. |

A full log of every run is saved in `~/Library/Logs/ApkMac/`. In Finder, choose
**Go → Go to Folder…** and paste that path. Include the log if you report a problem.

## Privacy and terms

- ApkMac downloads Google's official
  [Android command-line tools](https://developer.android.com/tools/agents/android-cli). Using them
  means you accept the [Android SDK Terms](https://developer.android.com/studio/terms).
- Google's Android tools send usage statistics to Google by default. ApkMac itself collects nothing.

## Uninstall

1. Drag **ApkMac** from Applications to the Trash.
2. To also free the disk space used by the Android tools, delete these folders. Skip them if
   you use the Android tools for anything else.
   - `~/.android/cli`: the Android tools and apksim runtime
   - `~/.local/bin/android`: the Android command-line tool, if ApkMac installed it
   - `~/Library/Logs/ApkMac`: run logs

---

## For developers

### How it works

On first use, ApkMac does the following without prompting:

1. It looks for an Android CLI that has a working apksim in `~/.local/bin/android`, Homebrew,
   `$ANDROID_HOME`/`$ANDROID_SDK_ROOT`, `~/Library/Android/sdk/cmdline-tools/latest/bin`, and `$PATH`.
   If the CLI it finds is outdated, it updates it once with `android update`.
2. If it finds none, it downloads the official standalone CLI from
   `dl.google.com/android/cli/latest/darwin_arm64/android` into `~/.local/bin/android`. This does
   the same thing as Google's `install.sh`, except that it doesn't edit your shell profiles.
3. It runs `android apksim -- version`, which downloads the apksim runtime pack and reports progress.

apksim is still behind the `ANDROID_CLI_APKSIM=1` flag, which ApkMac sets for you. You can launch
from the command line with `open -a ApkMac path/to/app.apk`.

ApkMac maps apksim's exit codes to messages: 1 means a crash (the reason comes from
`last_crash.txt`), 2 means a launch error (a signature mismatch offers `--fresh`, otherwise it
shows the `droidsim:` error lines), and 3 means an ANR.

### Build from source

```sh
scripts/build.sh            # → build/ApkMac.app (arm64, ad-hoc signed)
scripts/build.sh --install  # → /Applications/ApkMac.app, registered as the .apk handler
scripts/package.sh          # → dist/ApkMac.zip, ready to attach to a GitHub release
```

You need Xcode or Swift 5.9+ and macOS 14+. Release builds are ad-hoc signed, which is why
macOS shows a warning on first launch. To skip that warning, sign the app with a Developer ID
and notarize it.

### Project layout

- `Sources/ApkMac/Toolchain.swift`: finds, installs and checks the Android CLI and apksim
- `Sources/ApkMac/APKRun.swift`: one apksim launch, covering output parsing, logs, window activation and exit codes
- `Sources/ApkMac/AppDelegate.swift`: document opening, panels, alerts, default-handler registration
- `Sources/ApkMac/Views.swift`: SwiftUI main window and launch-progress panel
- `Resources/Info.plist`: declares the `com.android.package-archive` UTI and the `.apk` document type
