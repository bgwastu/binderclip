# BinderClip

Sync your clipboard and share files between Android and Mac over your local network or mesh VPN. Bluetooth also supports text and links.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/binderclip-preview-dark.png">
  <img src="assets/binderclip-preview-light.png" alt="BinderClip on a Mac and its paired Android phone" width="720">
</picture>

## Install

Requires an Apple Silicon Mac with macOS 13 or later and a phone with Android 12 or later. Download the Mac DMG and Android APK from the [latest release](https://github.com/bgwastu/binderclip/releases/latest).

1. Open the DMG and drag BinderClip into Applications. If macOS blocks the first launch, use **Open Anyway** in **System Settings → Privacy & Security**.
2. Install the APK and open BinderClip on Android. Allow notifications when prompted.
3. Choose **Add Device** from the Mac menu bar icon. Tap **Scan QR to Pair** on Android and scan the code.

Automatic Android-to-Mac clipboard sync requires root or [Shizuku](https://shizuku.rikka.app/). The Android setup screen guides you through Shizuku. Receiving clipboard items and sharing files work without it.

## Use

- Incoming clipboard items replace your clipboard by default. Turn off **Automatically replace clipboard** to copy them manually.
- Share files from either device and check their status in **Transfers**. Files received on Mac go to `~/Downloads/BinderClip`.
- Check for updates in BinderClip. On Android, you can also track this repository with [Obtainium](https://obtainium.imranr.dev/).

Based on [ClipRelay](https://github.com/geekflyer/cliprelay). AI-assisted and human-validated.

### Automatically join a phone hotspot

This Mac option is off by default. Pair the Android phone first. Join its password-protected hotspot once from macOS Wi-Fi settings so macOS can remember it. In the BinderClip menu, open the phone’s submenu, choose **Auto-join phone hotspot**, select the saved network and click **Enable**. Choose the checked item again to disable it. Selecting a different phone replaces the previous choice.

Leave Wi-Fi on. When that phone is disconnected and Wi-Fi is unassociated, BinderClip waits five seconds and asks macOS to join the saved network. Failed attempts back off to five minutes. The phone must already be broadcasting. The Mac may use mobile data, including for other apps. BinderClip stores the network name in local preferences and leaves credentials with macOS. Unpairing clears the selection.

The usual encrypted connection resumes through a reachable saved address or Bonjour discovery. If the hotspot blocks discovery and the Mac has a new address, a shared mesh VPN can provide a stable route.
