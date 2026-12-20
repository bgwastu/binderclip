# BinderClip sharing and device experience

Proposed implementation plan · Baseline v1.24.0 · No runtime changes in this plan

## Product decisions

Treat selecting BinderClip as the send gesture. A trusted recipient saves regular files automatically. The sender sees one short-lived surface for the batch. There is no receiver approval queue, permanent Files section, transfer history, Finder mount, remote directory listing, all-files permission or automatic forwarding of copied files. Clipboard images continue to follow clipboard rules. Sharing an image as a file preserves the original bytes supplied by the provider.

Pairing authorizes delivery to one device. Explain automatic saving in the existing pairing screen. For a Mac with more than one authorized phone, show a single destination choice for the whole batch. Never silently choose an arbitrary connected peer or broadcast. Before enabling automatic delivery for existing installations, verify that each endpoint authenticates the intended peer. If an older multi-phone roster shares a group key and cannot distinguish individual senders, require a single trusted pairing or migrate to individual device credentials before enabling automatic receipt there.

## What the repository supports

- Android’s exported ShareReceiverActivity currently accepts one text payload and rejects file streams. The eight-entry text queue in DeviceStore belongs to text. Keep it separate.
- The Mac service in AppDelegate.sendToPhones classifies clipboard data and can send to multiple peers. Add an explicit file path for user-selected file URLs before running the existing classifier. Leave ordinary pasteboard monitoring unchanged.
- Version 1.23.1 contained independent ShareImport, FileTransferStore, ChunkedTransferSession and device tests. Revisit URI handling, quarantine, naming, resume and fault tests. Do not restore PhoneFilesServer, PhoneMount, PhoneFileSystem, NFS, broad storage permissions, TransfersWindow or old cleanup rules. The old 512 MiB per-file limit and 1 GiB spool could reject ordinary videos. The old 128-file count is a useful initial stress test.
- Current clipboard images use 512 KiB chunks, hold an image in memory and replace stale pending images. File batches require durable per-item state. New spool directories must be distinct from the legacy directories v1.24.0 deletes.
- The three uncommitted single-tab changes are a prototype. Review and adapt them separately. Preserve the old single-tab response for older peers and keep unrelated changes intact.

## Sending and receiving

### Android to Mac

1. Accept ACTION_SEND and ACTION_SEND_MULTIPLE from Android Sharesheet, including mixed MIME selections. Consider a [Sharing Shortcut](https://developer.android.com/training/sharing/direct-share-targets) for the paired Mac after validating system ranking and branding. Ordinary Share → BinderClip must always work.
2. Use EXTRA_STREAM as the main list and ClipData as fallback. Avoid duplicating the same attachments across both. Preserve order and distinct files that have identical names. Keep existing text and link handling. Text attached to a batch must never be silently copied to the other clipboard.
3. Require readable content URIs. Reject file paths, self-providers, ungranted or malformed inputs, and unexpected redirection. Treat filenames, MIME types, counts and lengths as untrusted. Validate that the sending app granted access to each selection. Never use root or Shizuku to expand access. Support provider-exported virtual documents when a stream is available. If a provider only offers a converted representation, identify it accurately.
4. Immediately show a compact sending sheet with the paired device icon and name, total count, one progress indicator and Cancel. Start work without a Send button. Show Preparing while a cloud provider downloads bytes, a determinate bar when totals are known, and count-only progress otherwise. Keep the sheet dismissible. Closing it must not cancel accepted work.
5. Start reading while URI grants are valid. Stream into a bounded, app-private, backup-excluded spool, beginning delivery as soon as the first item is ready. Avoid duplicating an entire large batch on disk. Persist URI access only where the provider actually allows it. When a grant cannot survive process death, stage the bytes before promising offline delivery. Clearly mark items requiring reselection. Never claim success for unreadable files.
6. Save verified files in ~/Downloads/BinderClip on the Mac. Request macOS folder access only if required. Use a one-time destination selection if Downloads access is denied. Never prompt for full disk access.

### Mac to Android

1. Drag one or more regular files onto the menu-bar icon. Highlight only valid drops. Offer Send to Stallion through the existing macOS Services integration as a keyboard-accessible alternative. This works with ordinary local file selection. It never exposes Android storage in Finder.
2. A native macOS Share extension is an optional later addition. Validate the signed extension, sandbox access, handoff to the containing app and behavior on a clean Mac before promising Finder’s Share menu. Services and Share extensions are separate integrations.
3. Android writes app-owned entries under Download/BinderClip using MediaStore.Downloads and IS_PENDING where supported. Verify the complete item before publishing it. Test random access and process-death recovery on real providers. Where unavailable, use a bounded private partial file, account for the extra disk space, then publish. Never request MANAGE_EXTERNAL_STORAGE.
4. Copy regular files including PDFs, photos, videos, office documents, archives and mixed selections. Reject folders, symlinks and application bundles in version one. Offer an actionable explanation for unsupported items. Never traverse or auto-unpack them.

### Feedback and exceptions

- One live batch per destination. Queue further explicit shares in order. Clear the surface on success. No per-file prompts, sounds or permanent notification. Keep the Mac menu clear when idle.
- Show a transient progress ring on the Mac. The menu can temporarily expose count, progress and Cancel. A completion affordance can reveal the destination folder. Never auto-open a received file.
- Keep long-running Android transfer progress on a separate silent, badge-free channel. Respect system notification requirements and user preferences. Do not re-enable the hidden Clipboard Sync channel. User-initiated transfer jobs on Android 14+ require a notification and must meet launch eligibility. Use them for eligible user-started sends, not unsolicited background receives. Evaluate WorkManager and a correctly declared short-lived dataSync foreground service where appropriate on other paths. Keep the existing clipboard specialUse service independent. Handle Android 15 timeouts and user stops explicitly.
- Use one summary for partial failure, such as “18 of 20 saved · Retry 2”. Retry failed items only. Preserve completed items when cancelling. Do not require the sender to restart the whole batch. Offline items say “Waiting for Air” only after durable staging.
- Proposed initial bounds are 128 files per share, one active stream per direction, four 512 KiB chunks in flight per direction, and a 24-hour expiry for pending items and partial files. Benchmark these before freezing them. Count actual bytes against available storage, reserve free space, enforce per-peer and total quotas, and cap concurrent imports. Never rely on declared size alone. Do not use the clipboard’s image limit for videos. Test a file larger than 4 GiB before claiming large-video support. Keep compact delivery receipts longer than the retry window, then expire them. No browsable history.

## Transport and storage invariants

- Negotiate a new file-batch capability inside authenticated protocol 3. Keep text, link and clipboard image behavior compatible. Never fall back to plaintext or repurpose an older image-only capability. LAN and mesh carry file bytes. A Bluetooth-only connection queues staged items until IP connectivity returns. Do not activate tethering.
- Use batch and item IDs with explicit order, sanitized display name, optional size and MIME type. Exchange a bounded manifest, readiness and resume offsets, binary chunks, flow-control acknowledgements, final byte count and SHA-256, durable completion receipts and cancellation. Keep acknowledgements and clipboard traffic ahead of bulk payloads. Use separate bounded I/O queues. Stream through memory without Base64 or whole-file buffering.
- Bind all work to the original authenticated device and pairing generation. Reject unexpected IDs, stale receipts, oversized metadata, invalid offsets and quota violations. On unpair or key change, cancel and remove unfinished private data. Reconnect using a verified durable offset. A changed source must restart or ask for reselection. If the final acknowledgement is lost, resend the receipt without saving a duplicate.
- Write partials under generated identifiers. Reject traversal and control characters, unsafe names and links. Normalize and limit filenames, preserve safe extensions, and reserve a unique final name without overwriting existing files. Publish per file only after validation. On macOS preserve quarantine, strip executable permissions and never launch files. Reconcile a crash between publication and receipt recording. Never delete completed user downloads on expiry, unpair or upgrade.
- No diagnostic output containing filenames, paths, clipboard contents, URLs, titles, hotspot credentials or pairing material. Use counts, durations, byte totals and coarse failure types. Localize every visible string in English, Indonesian, Spanish, Chinese, Japanese, German, French, Portuguese and Russian.

## Other interface work

### Browser tabs

Replace Open Mac tab with Browse Mac tabs on capable connections. Request a snapshot only when tapped. Use the shared SettingsSheet layout with a title, count, refresh, search for longer lists, and rows showing a local site icon or letter fallback, title and domain. Put the active tab first, then maintain browser, window and tab order. Group by browser when necessary. Preserve duplicates. Use a bounded paginated response and stable snapshot IDs. Do not wake closed browsers, poll in the background or keep history.

The existing Mac permission covers a single page. Ask once for expanded access to all eligible normal windows. Exclude incognito, private, internal, local file and non-HTTP(S) pages. Verify each browser’s scripting support and private-mode detection. Start with Brave and Chrome where these checks pass. Leave Safari bulk listing unavailable until reliable private-window filtering is proven. Retain explicit single-tab access when supported. If an extension becomes necessary, treat it as a separate product decision.

Prefer local browser-provided icons. Use a consistent domain initial or generic globe otherwise. No third-party favicon service or automatic browsing of tab URLs. Show only the domain under the title. Validate the selected link again, open it in the default browser without a second network request and leave the Mac tab unchanged. Clear snapshots on dismissal, app background, disconnection or revocation. Provide clear loading, empty, blocked and retry states.

### Status and battery

Make Android route, Mac network and battery indicators individually tappable with short Material tooltips, pointer hover, long press and TalkBack descriptions. Keep touch targets at least 48 dp without enlarging the artwork. Show a low-battery symbol directly after the phone icon in the Mac device row, only while connected with fresh telemetry. Amber at 10–19%, red below 10%, charging bolt below 20% when plugged in, normal at 20% or above. Preserve the exact percentage and connection label on separate submenu lines. Add an accessibility description so color is never the sole warning. No toast or notification. Expire or refresh stale data on menu open and after wake.

### Preserve existing behavior

Keep the Android home title BinderClip, two primary actions, pencil-to-rename, consistent sheets and update spinner. Keep the Android-only auto-join setting off by default. Respect working internet and user-controlled tethering. Test a previously unseen secured hotspot without deleting the user’s saved network. Keep the existing silent notification policy. No new persistent Mac menu or Android settings section.

## Build and rollout order

1. Verify consent, non-broadcast routing, native multi-share handling, menu-bar drops, destination access and Android background execution using disposable fixtures. Test both launch directions with a single text file and a mixed batch.
2. Build the negotiated, resumable encrypted transport and storage layer on both platforms. Add compatibility and fault tests before connecting UI. Restore only reviewed pieces of the old implementation.
3. Complete Android-to-Mac, then Mac-to-Android. Polish batch feedback, permissions, cancellation and retry. Test input from Files, Gallery, a cloud provider and Mac Services.
4. Deliver tooltips and battery indicators independently. Complete browser enumeration and privacy tests as a separate change. Do not delay file sharing for optional extensions.
5. Run Swift tests, Android unit tests, lint, localization and release builds. Use isolated Mac and Stallion debug apps with separate keys, private test data and port 39422. Leave production and Atlas untouched. Release both signed apps together only when requested.

## Acceptance tests

| Scenario | Acceptance condition |
|---|---|
| 1, 20 and 128 files, mixed types, same names, Unicode and empty files | One send gesture, no receiver prompts, original bytes and order accounted for, no overwrites |
| Unsupported folder or unreadable cloud item | Remaining valid items finish and only failed items are reported |
| Shared picture versus copied picture | Original file delivered to Downloads for Share, clipboard behavior unchanged for Copy |
| Large video plus live clipboard use | Memory stays bounded, clipboard stays responsive and storage limits are enforced |
| Interrupted connection, sleep, reboot, process death, duplicate acknowledgement | Safe resume or explicit reselection, no duplicate published file and no wake during dark sleep |
| Low storage, cancellation, expiry, changed pairing | No exposed partials, no rerouting to another device, completed downloads remain |
| Unknown sender, invalid metadata, multiple peers, old app | No unsolicited writes, broadcast, downgrade or false success |
| Idle state | No open transfer UI, file polling, extra permanent notification or background browser reads |
| Tabs and battery | Private pages excluded, one-tap open, correct 9/10/19/20% and charging transitions, stale data cleared |

Record transfer times, peak memory and storage, idle wakeups, time to first feedback and clipboard latency with and without a large transfer. Treat a visible response in 300 ms and less than 250 ms added local text latency as proposed performance targets, not measured results.

## Reference material

- Android [sending multiple items](https://developer.android.com/training/sharing/send), [receiving shared data](https://developer.android.com/training/sharing/receive), [temporary URI access](https://developer.android.com/guide/topics/providers/content-provider-basics), [unsafe provider filenames](https://developer.android.com/privacy-and-security/risks/untrustworthy-contentprovider-provided-filename) and [shared storage](https://developer.android.com/training/data-storage/shared/media).
- Android [background transfer options](https://developer.android.com/develop/background-work/background-tasks/data-transfer-options), [user-initiated transfers](https://developer.android.com/develop/background-work/background-tasks/uidt) and [foreground service time limits](https://developer.android.com/develop/background-work/services/fgs/timeout).
- Apple [AirDrop](https://support.apple.com/guide/mac-help/use-airdrop-to-send-items-to-nearby-devices-mh35868/mac), [drag destinations](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/DragandDrop/Concepts/dragdestination.html), [Services](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/SysServices/Articles/providing.html), [Share extensions](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Share.html), [folder permissions](https://support.apple.com/guide/mac-help/control-access-to-files-and-folders-on-mac-mchld5a35146/mac) and [file quarantine](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html).
- Tab and UI references include [Chrome tabs](https://developer.chrome.com/docs/extensions/reference/api/tabs), [Chrome favicons](https://developer.chrome.com/docs/extensions/how-to/ui/favicons), [Android tooltips](https://developer.android.com/develop/ui/compose/components/tooltip) and [bottom sheets](https://developer.android.com/develop/ui/compose/components/bottom-sheets).
