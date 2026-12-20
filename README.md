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

Pair the devices and enable **Auto-join phone hotspot** in Android Settings on a rooted phone. This grants the paired Mac permission to start tethering and receive the secured hotspot’s name and password over the encrypted connection. Both devices start with auto-join off. The Mac stores the password in Keychain. No network picker or initial Wi-Fi connection is needed.

- The Mac’s **Auto-join phone hotspot** checkmark follows Android. Turning it off on the Mac pauses both sides. Turning it off on Android also revokes approval, so enable it on Android again to grant access. Changes made on the phone while disconnected sync on reconnection.
- With Wi-Fi on and idle, the Mac tries to join the phone’s hotspot when available. It leaves an existing connection alone. **Start & Join Hotspot** explicitly switches networks and can use mobile data. This request requires a live BinderClip link, including Bluetooth when offline.

BinderClip removes its saved credentials on disable or unpair. macOS may separately remember networks it has joined. The Mac must be awake.

The paired devices exchange battery level, charging state, network type and hotspot permission over their encrypted link. To detect internet loss, the Mac checks Apple’s captive portal endpoint on status refresh. Blocking that endpoint can cause an offline indication.

The usual encrypted connection resumes through a reachable saved address or Bonjour discovery. If the hotspot blocks discovery and the Mac has a new address, a shared mesh VPN can provide a stable route.
