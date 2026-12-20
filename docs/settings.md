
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

On each device, open BinderClip Settings and choose **Share Wi-Fi name** to let the paired device see the current network name. macOS asks for Location Services access. Android requires precise location access and may hide the name while BinderClip is in the background.

The Mac shows the phone’s network when you hover over the phone in the menu. Android shows the Mac’s network beside the Wi-Fi icon. If permission is unavailable, you’ll see Wi-Fi without the name. This setting never joins a network or enables tethering.
