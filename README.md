# BinderClip

Copy text, links and images between Android and Mac over your local network or mesh VPN. Bluetooth fallback carries text and links.

## Install

Requires an Apple Silicon Mac with macOS 13 or later and a phone with Android 12 or later. Download the Mac DMG and Android APK from the [latest release](https://github.com/bgwastu/binderclip/releases/latest).

1. Open the DMG and drag BinderClip into Applications. If macOS blocks the first launch, use **Open Anyway** in **System Settings → Privacy & Security**.
2. Install the APK and open BinderClip on Android. Enable notifications in Settings to receive actionable browser links.
3. Choose **Add Device** from the Mac menu bar icon. Tap **Scan QR to Pair** on Android and scan the code.

Automatic Android-to-Mac clipboard sync requires root or [Shizuku](https://shizuku.rikka.app/). The Android setup screen guides you through Shizuku. Receiving clipboard items and explicitly sharing text work without either.

## Use

- The BinderClip home screen shows the paired Mac and connection route. Use **Send current clipboard** for a manual copy or **Open Mac tab** to request the active page after enabling browser tab access on the Mac.
- Open Android Settings to manage the paired Mac, capture, Bluetooth fallback and automatic startup. Tap the Mac name to rename or unpair it.
- Incoming copies apply automatically by default. If you previously chose manual copying, the app keeps that choice and shows an action when a copy is waiting.
- Share text from Android’s share sheet or Mac Services without replacing the other clipboard. Regular files, Finder mounts and transfer history are no longer supported. Existing downloads stay in place.
- On the Mac, open a phone’s submenu to rename or unpair it. Removing the last phone rotates the pairing key.
- Find updates and diagnostics in **About**. On Android, you can also track this repository with [Obtainium](https://obtainium.imranr.dev/).

Based on [ClipRelay](https://github.com/geekflyer/cliprelay). AI-assisted and human-validated.

### Android notifications

On supported rooted phones, the production app hides the ongoing **Clipboard Sync** notification once after root approval. It leaves customized channels alone. To show it again, enable **Clipboard Sync** in Android’s notification settings for BinderClip. Android can still list BinderClip under active apps. Link and permission alerts use separate channels.

Without root, or if the phone does not support the channel update, the ongoing notification stays silent. You can hide it in the same Android settings.

### Phone hotspot

Enable **Auto-join hotspot** in BinderClip’s Android Settings on a paired, rooted phone. It starts off. The phone shares its secured hotspot’s name and password with the Mac over the encrypted connection. The Mac saves the password in Keychain. Turning the setting off or unpairing removes BinderClip’s copy when the Mac receives the change.

You control tethering in Android. BinderClip cannot turn it on or off. There is no Mac hotspot menu.

While awake with auto-join enabled, the Mac checks internet access on route changes and once a minute while online. It checks Apple’s connectivity endpoint and falls back to Google’s connectivity check if Apple fails. Blocking both can cause a false offline result.

As soon as it detects an outage, BinderClip scans for the phone’s hotspot. It only tries to join if Wi-Fi is enabled and the phone’s hotspot is visible. It retries with increasing delays up to five minutes. Working internet over Wi-Fi or Ethernet cancels recovery. macOS may also automatically join remembered networks independently.

The usual encrypted connection resumes through a reachable saved address or Bonjour discovery. If the hotspot blocks discovery and the Mac has a new address, a shared mesh VPN can provide a stable route.
