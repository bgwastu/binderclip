# BinderClip efficiency and reliability review

## Implementation and device results

The Mac now samples addresses every 120 seconds when dynamic store notifications are available, with a 30-second fallback if registration fails. Clipboard checks stay at 500 ms while connected and slow to 1.5 seconds while disconnected. Android schedules Bluetooth checks around transport events, retry deadlines and the 15-second promotion grace period. Foreground callback coverage allows a 15-second safety poll in production. Background root capture retains the three-second interval while the display is awake.

Clipboard images use one acknowledged chunk in flight per direction. Each session keeps only the latest waiting image. A reconnect retries the current clipboard image from offset zero. This removes the disk queue and its extra hashing, at the cost of potentially retransmitting up to 30 MiB and buffering the current image in memory.

Isolated debug builds ran on an Apple Silicon Mac and Atlas running Android 16. The suites passed 80 macOS and 121 Android unit tests. Android lint reported 66 warnings and zero errors.

| Physical check | Observed result |
| --- | --- |
| LAN and mesh | Text and PNGs matched in both directions, including a repeated text copy after an image |
| Large mesh payload | Bidirectional text fixture repeated 4,096 times passed |
| Clipboard ordering | Newer offline copies and identical recopies won in both directions |
| Private clipboard and provider | Both instrumentation tests passed |
| Screen off | Connection survived 65 seconds with no clipboard polls or reads |
| Image revalidation | One read and one hash of a 3,651,648-byte image over 70 seconds. Mutation behind the same URI arrived byte-for-byte |
| Lifecycle | Three service stop/start cycles reauthenticated |
| Explicit sharing | Text outbox, Mac Services and actionable link notifications passed with debug notification permission |

These measurements do not establish a percentage battery, memory or CPU reduction. The scheduled counts below describe the previous code. Real hotspot association, Bluetooth handoff, system sleep and production clipboard permissions require separate hardware acceptance. Debug uses private clipboards and disables root integration.

## Original findings and measurement plan

1. **Measure the time from Wi-Fi association to authenticated sync.** The Mac refreshes Bonjour when local addresses change in WebSocketServer.refreshAddresses. Android initiates the socket. A phone hosting a hotspot may see no new upstream network callback when a Mac joins. Test a previously unknown Mac address with mesh disabled in the test environment, then repeat over mesh. Record discovery, first socket attempt and authenticated connection separately. If discovery fails, show a local recovery hint. Avoid resetting backoff on repeated sightings of known endpoints. Android describes the distinction between network availability and link changes in its [network state guide](https://developer.android.com/develop/connectivity/network-ops/reading-network-state).
2. **Reduce idle Bluetooth work on Android.** BinderClipService schedules evaluateBluetooth every five seconds, up to 720 calls per hour even when the WebSocket is healthy. Trigger evaluation on transport, adapter, permission and pairing changes. Keep a single delayed retry for failed starts and the remote sleep deadline. Compare scan milliseconds, GATT attempts and fallback latency with Bluetooth enabled and disabled. A successful WebSocket must survive late Bluetooth authentication.
3. **Measure clipboard latency before reducing polling.** ClipboardBridge checks the Mac pasteboard change count every half second while paired, up to 7,200 checks per hour. It already allows 100 ms tolerance and stops on sleep. Android PowerPolicy permits fallback reads every three seconds while interactive and paired with capture enabled, up to 1,200 per hour. Compare callback coverage and duplicate reads with root, Shizuku and neither. Test conflicting offline copies before changing intervals because capture time affects ordering. See [Apple’s timer guidance](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/Timers.html).
4. **Tune Mac network sampling with evidence.** WebSocketServer already watches path and dynamic store changes. Its 30-second safety sample adds 120 checks per active hour. Count changes found only by the sampler before lengthening the interval. Cover VPN address changes where the default route stays up. Android’s [default VPN exclusion](https://developer.android.com/reference/android/net/NetworkCapabilities#NET_CAPABILITY_NOT_VPN) was removed from BinderClip’s callback request in this change.
5. **Check file and image costs separately.** Measure peak memory, bytes hashed, cache misses and bytes retransmitted for repeated Finder previews, a large image and an interrupted transfer. Compare cold and warm runs. Prioritize duplicate reads or hashing only if the counters show repeated work. Verify cache wipe on unpair and bounded memory during retries.

## Verification plan

Use isolated debug builds and synthetic data. Compare the previous build, feature off, and feature on. Run three 30-minute idle trials per condition with identical display and charging states. Use Instruments Energy Log and Android Studio System Trace alongside existing EnergyCounters. Report median CPU time, timer activity, scan duration and network bytes. For connection latency use at least 30 transitions per route and report median, 95th percentile and failures. Keep all labels free of network names, addresses, clipboard content and credentials.

For hotspot testing use a dedicated test Mac and phone. Cover hotspot already available, delayed availability, saved network forgotten, Wi-Fi off, association to another network, sleep and dark wake, unpairing and cancellation during retry. Check that disabling leaves no further attempts and that an encrypted clipboard exchange succeeds after joining. A successful Wi-Fi command alone does not establish sync. Android’s [local-only hotspot](https://developer.android.com/develop/connectivity/wifi/localonlyhotspot) provides no internet access and is a separate feature.
