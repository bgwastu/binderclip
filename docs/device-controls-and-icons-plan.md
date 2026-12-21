# Ring phone, lock Mac, and refresh the BinderClip icon

Repository baseline `d2fa1d2`. This is an implementation plan. The durations, permission defaults and design variants below are proposals. The Mac lock mechanism needs a device prototype before release.

## Implementation decisions

The [settings guide](settings.md#ring-phone-and-lock-mac) covers the current controls. Pairing authorizes Lock Mac. The Mac reports its session state without requesting Accessibility access. Only an explicit lock attempt can trigger macOS setup. The Mac uses a native confirmation alert followed by a nonblocking status window. Android plays the default alarm, shows a Stop dialog inside BinderClip and offers an optional floating button over other apps. The protocol table below records the original proposal.

## What the user sees

- **Mac menu → phone name → Ring Phone…** opens a confirmation dialog naming the phone. Cancel sends nothing. Ring changes the same dialog to “Contacting phone…” with Stop available immediately. Show “Ringing…” only after Android confirms playback started. Show Stop until the phone confirms it stopped. Reopening the action brings the existing dialog forward.
- **Android Home → Lock Mac** sits below Send current clipboard, independent of Browse Mac Tabs. One tap requests a lock. Disable immediately while pending. Show “Mac locked” disabled after confirmation. Automatically enable again on a fresh unlocked report. Keep the control visible for a paired Mac with an inline reason when unavailable. No remote unlock.
- Both work on a live paired link, including Bluetooth alone. Neither action waits in an outbox for a future connection. A sleeping Mac stays asleep.

## Repository findings

Paths below are relative to `macos/BinderClipMac/Sources/Direct` and `android/app/src/main/java/net/wastu/binderclip` unless stated otherwise.

| Area | Current behavior and consequence |
| --- | --- |
| Mac menu | `AppDelegate.swift:532–577` builds the device submenu, disables automatic item enabling and assigns the peer ID to each action. Use that ID through confirmation. Recheck it when Ring is pressed. The menu can rebuild while open, so keep the dialog controller outside the menu. |
| Status | `AppDelegate.swift:411–434,954–970` answers phone status with Mac status, including asynchronous Wi-Fi lookup. `DeviceStatus.swift` and `PeerStatus.kt` accept only four fields plus optional SSID, capped at 64 bytes. Separate control messages avoid breaking battery/network display or triggering a status response loop. |
| Transport | `WebSocketServer.swift:19–40` targets an authenticated socket first, then Bluetooth. Omitting the peer broadcasts. Extend both receive switches near 1048 and 1583 and outbound `btFields` near 1259. Preserve JSON over WebSocket and canonical CBOR over Bluetooth. |
| Android transport | `WebSocketClient.kt:519,614` checks the active socket. `BluetoothLink.kt:712,872` checks connection. Both call into `BinderClipService.kt:163–215`. Its send helper discards the final result. Expose delivery-to-transport failure and retain a separate application acknowledgement. |
| Android UI | `BinderClipService.kt:1227–1272` combines both links into live state. `HomeScreens.kt:128–175` currently substitutes Reconnect for connected actions. Place Lock in the paired branch, outside the tab capability check. Route callbacks through `MainActivity.kt` and the service action dispatcher. |
| Lifecycle | Mac sleep handling in `AppDelegate.swift:233–284` suspends transports through dark wake. Android has separate authentication callbacks, pairing replacement, remote sleep and service teardown. Clear pending actions on invalidation even when a replacement socket leaves the connected boolean true. |

## 1. Prove Mac lock and state detection first

The package supports macOS 13+. I found no documented public lock-state boolean in Apple's [Window Server session properties](https://developer.apple.com/documentation/coregraphics/window-server-session-properties). Display sleep, screensaver and session switching each have different semantics. Treat this as the largest feasibility risk.

1. Build an injectable `MacLockController` with a state reader, change observer and single fixed lock operation. Prototype the system Lock Screen action via Accessibility, checking trust locally. Evaluate the [Control–Command–Q shortcut](https://support.apple.com/en-us/102650) only if it can be invoked reliably across layouts and remappings. Prefer targeting a verified system menu action if possible. Never send a blind shortcut to an uncertain target, accept remote key sequences, invoke a private lock function or substitute display sleep.
2. Evaluate [CGSessionCopyCurrentDictionary](https://developer.apple.com/documentation/coregraphics/cgsessioncopycurrentdictionary()) with the undocumented `CGSSessionScreenIsLocked` key and distributed `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` notifications as hints. Re-read on change. Record only state transitions in a local test harness. Determine whether unlocked sessions omit the key. Require positive evidence for unlocked. Unknown stays disabled. If startup cannot be classified reliably, keep the feature unavailable until a verified transition and document that limitation.
3. Test on macOS 13 and current macOS, including app start while locked, manual lock/unlock, Touch ID, screen saver with password delay, external display, fast user switching, permission revocation and sleep/wake. Verify that locking actually requires authentication. Gate release on reliable detection and invocation. If the prototype fails, keep Lock unavailable and ship Ring independently.
4. Keep lock authorization tied to the authenticated pairing. Do not add a separate menu switch or prompt for Accessibility during status checks.

## 2. Add a small encrypted control vocabulary

Keep protocol 3 and its existing authenticated channels. Use separate bounded `type` and `value` messages. Proposed values use ASCII, a 32-character random hexadecimal request ID, strict enums and at most 64 UTF-8 bytes. Reject invalid directions, fields, trailing data and oversized values before dispatch.

| Direction | Type | Value |
| --- | --- | --- |
| Both | `control_caps` | Versioned list of supported actions, e.g. `1,ring` from Android and `1,lock` from Mac |
| Mac → phone | `ring_start`, `ring_stop` | Same ID for one ringing session |
| Phone → Mac | `ring_state` | ID plus starting, ringing, stopped, expired, busy, muted or failed |
| Phone → Mac | `lock_query`, `lock_request` | Fresh ID for each query or tap |
| Mac → phone | `lock_state` | Query/request ID or push marker, increasing revision, and unlocked, locked, unknown, denied or unavailable |
| Mac → phone | `lock_result` | Request ID plus locked, already_locked, denied, failed or unconfirmed |

- Exchange capabilities after authentication on each link. Send initial state when support is known. Test old builds ignoring new frames before enabling this approach. Missing capability leaves the action unavailable. Do not infer support from browser tabs or protocol version.
- Bind callbacks to peer and connection generation through the async queue hop. Both current Android callbacks pass only type/value. Carry source identity too. Ignore retired links, clear old revisions on a new session and refresh state on handoff. Preserve an active ring ID across a same-peer handoff so Stop can follow the live route.
- Target one transport per action. Do not automatically resend Start or Lock after ambiguous delivery. Keep a bounded in-memory cache of completed IDs across brief handoffs. Repeated requests return current results without repeating effects. Stop arriving before Start retires that ID. A stale Stop cannot silence a later ring.
- Reject requests during suspension, after unpairing or from a superseded session. Recheck pairing and permissions at execution time. Rate-limit new starts and lock attempts, exempt Stop. Keep controls out of clipboard history, share retries, persistent storage and payload logs.

## 3. Ring phone

**Mac.** Add a retained AppKit window controller presented via `runAfterMenuCloses`. Use a nonblocking dialog so acknowledgement callbacks and Stop remain responsive. Bind it to the selected peer. Disable Ring for disconnected or unsupported phones. Before confirmation, Escape or close cancels without sending anything. After confirmation, either requests Stop. Show “Stopping…” during cleanup. Dismiss on confirmed stop, including local Android stop. After five seconds without Start acknowledgement, attempt Stop and show “Couldn’t confirm ringing”. If Stop cannot be confirmed, say the phone may still be ringing and offer retry for that ID. Never claim silence based on a timeout.

**Android.** Own one `PhoneRingController` in `BinderClipService`, serialize transitions with service work and keep playback asynchronous. Prepare a bundled short locator tone, request transient [audio focus](https://developer.android.com/media/optimize/audio-focus), use alarm audio attributes and ramp up player gain. Respect the user's alarm volume, audio routing and Do Not Disturb policy. Do not change global volume or DND. Report known muted or playback failures. Playback confirmation cannot guarantee audibility.

- Start a 60-second local monotonic cutoff at acceptance. Duplicate starts never extend it. Stop immediately on local or remote Stop, focus loss, playback error, pairing removal or service teardown. Cancel preparation callbacks, release player and focus, remove the notification and publish terminal state exactly once. A lost link leaves local Stop and the deadline in force. On reconnect report the active session or its terminal result.
- Provide a dedicated silent notification channel with an ongoing “Phone ringing” notification and immutable, ID-scoped Stop action to the non-exported service. Add an in-app Stop above normal Home actions. Test locked-screen access and [notification permission denial](https://developer.android.com/develop/ui/views/notifications/notification-permission). If alerts are blocked, keep in-app Stop and the cutoff and warn the Mac before starting when known.
- The app targets API 36, minimum 31. Keep the existing sync service as `specialUse`. Verify [foreground service type requirements](https://developer.android.com/develop/background-work/services/fgs/service-types) for the chosen playback implementation. If required, declare the media playback type and permission and activate it only for the ringing interval. Test with the display off. No root, Shizuku, full-screen activity or global settings changes.

## 4. Lock Mac from Android

- Publish state on authentication, confirmed transitions, policy changes and real wake. Query on Home resume and transport replacement. While Home is visible, refresh after 20 seconds and expire at 30 seconds as a fallback for missed events. Stop refreshes when hidden. Reject stale revisions and results for older requests.
- Derive button availability in one place and enforce the same check in the service. Require a live paired connection, a fresh unlocked reply and no pending request. Clear immediately on remote sleep, disconnection or pairing change. Distinguish checking, unavailable, setup required, locking and locked in accessible text.
- The Mac checks the active user and actual state again immediately before invocation. Already locked returns success without acting. Unknown or denied returns a reason. Confirm success only after observing locked. On five-second timeout, return unconfirmed, invalidate stale state and query again. If the link closes first, show disconnected until a fresh report arrives. No automatic retry.

## 5. Icon directions

Keep the upright binder clip, open wire handles and broad jaws. The shared SVG uses a rounded blue tile and border. Use its clip geometry as the reference and keep platform masks separate. Measurements from the source paths and transforms at the baseline commit follow.

- **Mac** uses a 1024-square Icon Composer canvas. The frame spans about 444 × 538 px. The pale insert and white frame share one group on #385579 with glass, shadow and specular disabled. The menu icon is a separate 18-point template with dimming and a transfer progress ring.
- **Android** already declares background, foreground and monochrome in `mipmap-anydpi-v26/ic_launcher.xml`. Both release vectors scale the 423 × 512 path bounds by 0.38 in a 512 viewport on 108 dp, yielding about 34 × 41 dp. Debug uses 0.46, a different offset and a D badge. The splash references the launcher. Notifications use `ic_binder_clip`. Check references before removing any density PNGs.

| Direction | Mac | Android | Tradeoff |
| --- | --- | --- | --- |
| **1. Larger classic clip** | Compare current height with 60% and 64% of canvas. Keep slate blue and ivory. | Compare 52 and 56 dp heights with optical recentering. | Highest continuity and easiest way to isolate scale improvements. |
| **2. Stronger silhouette** | Widen wire strokes, open the handle gap and simplify jaw seams. | Use solid negative-space cutouts for themed icons instead of relying on translucent gray. | Best small-size clarity. Watch for handles merging into a padlock. |
| **3. Layered enamel** | Split wire and painted body into depth groups. Try subdued system highlights on the wire only. | Use flat two-tone enamel and pale wire with a full-bleed blue background. | More physical character. Check that reflections preserve contrast. |
| **4. Clipped sheet** | Add a narrow paper edge under the jaw. | One inset shape that survives monochrome tinting. | Suggests clipboard sharing but may read as a document app. |
| **5. Tonal blue** | Test a deeper navy base with a subtle gradient and cool white frame. | Compare a brighter cobalt background with the existing slate. | Distinctive color with minimal geometry changes. Check splash and accent resources. |

Start with 1 and 2 together, compare 3 as the richer alternative. Leave the menu and notification glyphs monochrome. Do not add a bell, lock or permanent connection badge.

Follow [Apple’s app icon guidance](https://developer.apple.com/design/human-interface-guidelines/app-icons) and [Icon Composer](https://developer.apple.com/icon-composer/) for unmasked layers and appearance previews. Follow [Android adaptive icon guidance](https://developer.android.com/develop/ui/compose/system/icon_design_adaptive) for 108 dp layers, a 48–66 dp mark and a centered 66 dp safe circle. Check actual contours under circular, squircle and rounded-square masks, motion and themed tint. Review at launcher size alongside neighboring apps, in Finder at 16/32 px, Dock, light/dark/tinted appearances, splash, debug and release. Preserve debug differentiation.

Edit `macos/AppIcon/AppIcon.icon`, run `./macos/app-icon.sh` with Xcode 26+, and commit both `Assets.car` and `AppIcon.icns`. Update Android foreground and monochrome vectors together and reconcile `assets/binderclip-icon.svg` after approval.

## Delivery and acceptance

1. Prototype Mac lock locally with explicit tester control. Use fake state and invocation in automated tests. Never lock a developer machine from CI.
2. Land shared controls and compatibility tests. Extend Swift secure WebSocket and both CBOR suites with matching vectors, malformed inputs, unsupported older peers, duplicate delivery, stale callbacks and simultaneous links.
3. Land Ring end to end. Test Cancel emits zero frames, Stop during preparation, lost acknowledgement, local Stop, Bluetooth handoff, duplicate Start, cutoff, headphones, focus loss, blocked notifications, service destruction and unpairing.
4. Land Lock after the prototype passes. Test manual transitions, pending double tap, lost response, stale unlocked reports, missing permission, lock between tap and receipt, reconnect while locked and dark wake. Verify battery, tabs, clipboard, transfers and Bluetooth backoff still work.
5. Localize each feature in en, id, es, zh, ja, de, fr, pt and ru via `L10n.tr` and Android resources. Run localization parity, VoiceOver and TalkBack checks. Update README and settings help. Keep icon work in a separate commit. Release both signed apps together.
6. Run `swift test --package-path macos/BinderClipMac` and `JAVA_HOME=$HOME/.local/share/mise/installs/java/21.0.2 ./android/gradlew -p android testDebugUnitTest`. Follow `scripts/device-tests/TESTING.md` for device coverage using only debug identities and port 39422. Use temporary rosters. Leave production, global radios and Doze untouched.
