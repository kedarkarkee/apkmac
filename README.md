# ApkMac

A native Apple-silicon macOS app that runs `.apk` files directly, using Google's
**apksim** (a.k.a. droidsim): the Android 17 framework running on a Mac build of ART, one app per
window, with no emulator or VM. It is shipped (experimentally) inside the
[Android CLI](https://developer.android.com/tools/agents/android-cli).

## Use

- Double-click any `.apk` in Finder, drag it onto the Dock icon or the main window, or run
  `open -a ApkMac path/to/app.apk`.
- Open ApkMac itself to pick the device profile (phone, tablet, foldable, tv, wear, …),
  toggle fake system bars, see setup status, and stop running apps.
- ApkMac stays out of the Dock while an APK runs and quits when the Android window closes.

## Zero-setup toolchain

On first use ApkMac runs this with no prompts:

1. It looks for an Android CLI that has working apksim: `~/.local/bin/android`, Homebrew,
   `$ANDROID_HOME`/`$ANDROID_SDK_ROOT`, `~/Library/Android/sdk/cmdline-tools/latest/bin`, and `$PATH`.
   An outdated CLI is self-updated once with `android update`.
2. If none is found, it downloads the official standalone CLI from
   `dl.google.com/android/cli/latest/darwin_arm64/android` into `~/.local/bin/android`. This mirrors
   Google's `install.sh`, but doesn't edit your shell profiles.
3. It runs `android apksim -- version`, which downloads the apksim runtime pack (~280 MB,
   ~800 MB unpacked under `~/.android/cli`) and shows progress.

apksim is still behind the `ANDROID_CLI_APKSIM=1` flag, which ApkMac sets for you. Using it means
accepting the [Android SDK Terms](https://developer.android.com/studio/terms). The Android CLI collects
usage metrics by default (see its `--no-metrics` flag).

## Errors

| apksim exit | ApkMac shows |
|---|---|
| 1 (crash) | The exception reason from apksim's `last_crash.txt`, plus a "Show Crash Report" button |
| 2 + signature mismatch | Offers **Reset & Launch** (`--fresh`, which wipes that app's apksim data) |
| 2 (other) | The `droidsim:` error lines, e.g. unsupported ABI or minSdk too high |
| 3 (ANR) | "Stopped responding" |

Full output for every run is in `~/Library/Logs/ApkMac/`.

## Build

```sh
scripts/build.sh            # → build/ApkMac.app (arm64, ad-hoc signed)
scripts/build.sh --install  # → /Applications/ApkMac.app, registered as the .apk handler
```

Requires Xcode / Swift 5.9+ and macOS 14+. To give the app to other people, sign it with a
Developer ID and notarize it instead of using the ad-hoc signature.

## Layout

- `Sources/ApkMac/Toolchain.swift`: finds, installs and verifies the Android CLI and apksim
- `Sources/ApkMac/APKRun.swift`: one apksim launch: output parsing, logs, window activation, exit codes
- `Sources/ApkMac/AppDelegate.swift`: document opening, panels, alerts, default-handler registration
- `Sources/ApkMac/Views.swift`: SwiftUI main window and launch-progress panel
- `Resources/Info.plist`: declares the `com.android.package-archive` UTI and the `.apk` document type
