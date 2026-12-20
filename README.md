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

### Phone hotspot

Pair the devices and join the phone’s secured hotspot once in macOS Wi-Fi settings. Leave Wi-Fi on. Both options start off.

- **Auto-join phone hotspot** in the Mac’s phone submenu selects one saved network. Enable tethering on the phone yourself. When Wi-Fi is idle the Mac tries after five seconds, then backs off to five minutes. It leaves an existing Wi-Fi connection alone.
- **Let Mac start hotspot** in Android Settings appears with approved root access. This adds **Start & Join Hotspot** on the Mac. Select the saved network on first use. This action can switch networks and use mobile data. The request needs a working BinderClip link, including Bluetooth when offline.

BinderClip stores the selected network name locally until unpairing. If macOS fails to reuse its saved password, enter it once in the hotspot picker. BinderClip stores that optional password in the local Keychain for the selected phone and network and removes it on unpairing. The Mac must be awake. BinderClip respects system sleep and cannot wake a closed laptop remotely.

The paired devices exchange battery level, charging state, network type and hotspot permission over their encrypted link. To detect internet loss, the Mac checks Apple’s captive portal endpoint on status refresh. Blocking that endpoint can cause an offline indication.

The usual encrypted connection resumes through a reachable saved address or Bonjour discovery. If the hotspot blocks discovery and the Mac has a new address, a shared mesh VPN can provide a stable route.
