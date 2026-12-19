# BinderClip

Copy text, links and images between Android and Mac over your local network or mesh VPN. Bluetooth fallback carries text and links.

## Install

Requires an Apple Silicon Mac with macOS 13 or later and a phone with Android 12 or later. Download the Mac DMG and Android APK from the [latest release](https://github.com/bgwastu/binderclip/releases/latest).

1. Open the DMG and drag BinderClip into Applications. If macOS blocks the first launch, use **Open Anyway** in **System Settings → Privacy & Security**.
2. Install the APK and open BinderClip on Android. Enable notifications in Settings to receive actionable browser links.
3. Choose **Add Device** from the Mac menu bar icon. Tap **Scan QR to Pair** on Android and scan the code.

Automatic Android-to-Mac clipboard sync requires root or [Shizuku](https://shizuku.rikka.app/). The Android setup screen guides you through Shizuku. Receiving clipboard items and explicitly sharing text work without either.

## Use

- The Android Dashboard shows the paired Mac and connection route. Use **Send current clipboard** for a manual copy or **Open Mac tab** to request the active page after enabling browser tab access on the Mac.
- Open Android Settings to manage the paired Mac, capture, Bluetooth fallback and automatic startup. Tap the Mac name to rename or unpair it.
- Incoming copies apply automatically by default. If you previously chose manual copying, the app keeps that choice and shows an action when a copy is waiting.
- Share text from Android’s share sheet or Mac Services without replacing the other clipboard. Regular files, Finder mounts and transfer history are no longer supported. Existing downloads stay in place.
- On the Mac, open a phone’s submenu to rename or unpair it. Removing the last phone rotates the pairing key.
- Find updates and diagnostics in **About**. On Android, you can also track this repository with [Obtainium](https://obtainium.imranr.dev/).

Based on [ClipRelay](https://github.com/geekflyer/cliprelay). AI-assisted and human-validated.

### Automatically join a phone hotspot

This Mac option is off by default. Pair the Android phone first. Join its password-protected hotspot once from macOS Wi-Fi settings so macOS can remember it. In the BinderClip menu, open the phone’s submenu, choose **Auto-join phone hotspot**, select the saved network and click **Enable**. Choose the checked item again to disable it. Selecting a different phone replaces the previous choice.

Leave Wi-Fi on. When that phone is disconnected and Wi-Fi is unassociated, BinderClip waits five seconds and asks macOS to join the saved network. Failed attempts back off to five minutes. The phone must already be broadcasting. The Mac may use mobile data, including for other apps. BinderClip stores the network name in local preferences and leaves credentials with macOS. Unpairing clears the selection.

The usual encrypted connection resumes through a reachable saved address or Bonjour discovery. If the hotspot blocks discovery and the Mac has a new address, a shared mesh VPN can provide a stable route.
