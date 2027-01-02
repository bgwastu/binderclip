
# Android notifications

On supported rooted phones, the production app hides the ongoing **Clipboard Sync** notification once after root approval. It leaves customized channels alone. To show it again, enable **Clipboard Sync** in Android’s notification settings for BinderClip. Android can still list BinderClip under active apps. Link and permission alerts use separate channels.

Without root, or if the phone does not support the channel update, the ongoing notification stays silent. You can hide it in the same Android settings.

## Phone hotspot

Enable **Auto-join hotspot** in BinderClip’s Android Settings on a paired, rooted phone. It starts off. The phone shares its secured hotspot’s name and password with the Mac over the encrypted connection. The Mac saves the password in Keychain. Turning the setting off or unpairing removes BinderClip’s copy when the Mac receives the change.

You control tethering in Android. BinderClip cannot turn it on or off. There is no Mac hotspot menu.

While awake with auto-join enabled, the Mac checks internet access on route changes and once a minute while online. It checks Apple’s connectivity endpoint and falls back to Google’s connectivity check if Apple fails. Blocking both can cause a false offline result.

As soon as it detects an outage, BinderClip scans for the phone’s hotspot. It only tries to join if Wi-Fi is enabled and the phone’s hotspot is visible. It retries with increasing delays up to five minutes. Working internet over Wi-Fi or Ethernet cancels recovery. macOS may also automatically join remembered networks independently.

The usual encrypted connection resumes through a reachable saved address or Bonjour discovery. If the hotspot blocks discovery and the Mac has a new address, a shared mesh VPN can provide a stable route.

## Wi-Fi names

BinderClip automatically shows the paired device’s Wi-Fi name when available. macOS asks for Location Services access. Android requires precise location access and may hide the name while BinderClip is in the background.

The Mac shows the phone’s network when you hover over the phone in the menu. Android shows the Mac’s network beside the Wi-Fi icon. If permission is unavailable, you’ll see Wi-Fi without the name. Displaying a name never joins a network or enables tethering.

## Ring Phone and Lock Mac

Update both apps and connect the paired devices over Wi-Fi, mesh or Bluetooth. These actions work without root or Shizuku.

**Ring Phone.** In the Mac menu bar, choose your phone, then **Ring Phone…** and **Ring**. The phone plays its default alarm at increasing volume up to your alarm volume for at most one minute. Do Not Disturb and audio routing can affect what you hear. Choose **Stop** on the Mac, or **Stop ringing** in the Android dialog or notification. For a floating button over other apps, open BinderClip’s Android settings, choose **Floating Stop button** and allow display over other apps. Android may hide overlays on the lock screen or in sensitive apps. Allow BinderClip notifications to see the notification action. If the connection drops, you can still stop the sound on Android.

**Lock Mac.** Tap **Lock Mac** on Android Home. Pairing authorizes this action. Locking does not need Accessibility access. The button is disabled while locking, while the Mac is locked, or when the connection or lock state is unavailable. Unlock locally on the Mac.

BinderClip uses a private macOS lock function. If a macOS update removes it, Lock Mac becomes unavailable. Clipboard sync and Ring Phone continue to work.

## Notification sync (Android → Mac)

Enable **Sync notifications to Mac** in BinderClip’s Android **Settings**, then grant **Notification Access**. On Android 13–16 for sideloaded APKs, open **App Info → ⋮ → Allow restricted settings** if the toggle is disabled. Android 15+ hides one-time passcodes (OTPs) from notification listeners by default.

On the Mac, choose **Notifications** in the menu bar to open the floating notification panel with app icons, inline replies, action buttons, and dismiss/clear controls. macOS banner alerts are **off by default** and can be toggled with the bell button in the panel header. Notifications require a Wi-Fi or mesh connection; when connected over Bluetooth only, the panel displays an unsupported notice.

Clicking a notification card triggers its action on the phone and, when `scrcpy` and `adb` are installed, opens a `scrcpy` window connected to the phone (falling back to `--start-app` if Android blocks or lacks the notification action).
