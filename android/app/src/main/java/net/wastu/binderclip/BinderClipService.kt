package net.wastu.binderclip

import android.app.DownloadManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import android.widget.Toast
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.net.Inet4Address
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import net.wastu.binderclip.shizuku.ShizukuAccess
import net.wastu.binderclip.shizuku.ShizukuClipboardCapture
import net.wastu.binderclip.shizuku.ShizukuStatus

enum class TransportType {
    LAN,
    MESH,
    BLUETOOTH,
    NONE
}

data class AppState(
    val status: String = "Not paired",
    val connectionPhase: ConnectionPhase = ConnectionPhase.NotPaired,
    val transportType: TransportType = TransportType.NONE,
    val peer: RememberedPeer? = null,
    val pendingText: Boolean = false,
    val pendingImage: Boolean = false,
    val pendingSharedText: Boolean = false,
    val autoApplyClipboard: Boolean = DeviceStore.DEFAULT_AUTO_APPLY_CLIPBOARD,
    val transferStatus: String? = null,
    val transferProgress: TransferProgress? = null,
    val transferRevision: Long = 0,
    val transferUpdatedAtMs: Long = 0,
    val members: List<RememberedPeer> = emptyList(),
    val rootAvailable: Boolean = false,
    val automaticClipboardEnabled: Boolean = false,
    /** The shell-uid Shizuku reader is watching the system clipboard. */
    val shizukuCaptureActive: Boolean = false,
    /** Shizuku capture worked before but is not running now (e.g. right after reboot). */
    val shizukuCapturePaused: Boolean = false,
    val syncToastHidden: Boolean = true,
    val btFallbackEnabled: Boolean = false,
    val bluetoothActive: Boolean = false,
    val bluetoothEnabled: Boolean = false,
    val localDeviceId: String = "",
    val localDeviceName: String = "",
    val autostartEnabled: Boolean = true,
    /** The user lets the paired Mac browse this phone's files. */
    val phoneFilesEnabled: Boolean = false,
    /** "All files access" is granted, which browsing needs. */
    val phoneFilesGranted: Boolean = false,
    val macTabSupported: Boolean = false,
)

object AppRuntime {
    val state = kotlinx.coroutines.flow.MutableStateFlow(AppState())
}

/** The only Android background component: a resilient WebSocket sync foreground service. */
class BinderClipService : Service() {
    companion object {
        val ACTION_START = "${BuildConfig.APPLICATION_ID}.START"
        val ACTION_PAIR = "${BuildConfig.APPLICATION_ID}.PAIR"
        val ACTION_UNPAIR = "${BuildConfig.APPLICATION_ID}.UNPAIR"
        val ACTION_SEND_CURRENT = "${BuildConfig.APPLICATION_ID}.SEND_CURRENT"
        val ACTION_OPEN_MAC_TAB = "${BuildConfig.APPLICATION_ID}.OPEN_MAC_TAB"
        const val EXTRA_MAC_TAB_RECEIVER = "macTabReceiver"
        const val EXTRA_MAC_TAB_URL = "macTabUrl"
        val ACTION_COPY_SHARED_TEXT = "${BuildConfig.APPLICATION_ID}.COPY_SHARED_TEXT"
        val ACTION_COPY_SHARED_IMAGE = "${BuildConfig.APPLICATION_ID}.COPY_SHARED_IMAGE"
        val ACTION_COPY_PENDING = "${BuildConfig.APPLICATION_ID}.COPY_PENDING"
        val ACTION_UI_VISIBLE = "${BuildConfig.APPLICATION_ID}.UI_VISIBLE"
        val ACTION_SET_SYNC_TOASTS = "${BuildConfig.APPLICATION_ID}.SET_SYNC_TOASTS"
        val ACTION_SET_BT_FALLBACK = "${BuildConfig.APPLICATION_ID}.SET_BT_FALLBACK"
        val ACTION_SET_AUTOSTART = "${BuildConfig.APPLICATION_ID}.SET_AUTOSTART"
        val ACTION_SET_PHONE_FILES = "${BuildConfig.APPLICATION_ID}.SET_PHONE_FILES"
        /** How long after the Mac's last file request the notification still says it is browsing. */
        private const val FILES_BROWSING_MS = 30_000L
        val ACTION_REFRESH_CAPABILITIES = "${BuildConfig.APPLICATION_ID}.REFRESH_CAPABILITIES"
        val ACTION_REMOVE_MEMBER = "${BuildConfig.APPLICATION_ID}.REMOVE_MEMBER"
        val ACTION_UPDATE_DEVICE_NAME = "${BuildConfig.APPLICATION_ID}.UPDATE_DEVICE_NAME"
        val ACTION_SEND_SHARED = "${BuildConfig.APPLICATION_ID}.SEND_SHARED"
        val ACTION_RETRY_TRANSFER = "${BuildConfig.APPLICATION_ID}.RETRY_TRANSFER"
        val ACTION_AUTO_APPLY_CLIPBOARD = "${BuildConfig.APPLICATION_ID}.AUTO_APPLY_CLIPBOARD"
        val ACTION_CANCEL_TRANSFER = "${BuildConfig.APPLICATION_ID}.CANCEL_TRANSFER"
        const val EXTRA_TRANSFER_ID = "transfer_id"
        val ACTION_SEARCH_RECONNECT = "${BuildConfig.APPLICATION_ID}.SEARCH_RECONNECT"
        const val EXTRA_MEMBER_ID = "member_id"
        const val EXTRA_TARGET_DEVICE_ID = "target_device_id"
        const val EXTRA_DEVICE_NAME = "device_name"
        const val EXTRA_URI = "uri"
        private const val CHANNEL = "binderclip_sync"
        private const val URL_CHANNEL = "binderclip_urls"
        private const val FILE_CHANNEL = "binderclip_files"
        private const val NOTIFICATION_ID = 101
        private const val CAPTURE_PAUSED_NOTIFICATION_ID = 104
        /** After boot, Shizuku can take a while to start (e.g. waiting for trusted Wi-Fi). */
        private const val SHIZUKU_GRACE_MS = 120_000L
        private const val SHIZUKU_REBIND_MS = 5_000L
        /** Require the WebSocket to stay up this long before we tear down a working Bluetooth
         *  session, so a flaky tunnel cannot cause endless BT reconnect flapping. */
        private const val BT_TO_WS_GRACE_MS = 15_000L

        fun startFromBackground(context: Context) {
            DiagnosticLog.initialize(context)
            runCatching {
                ContextCompat.startForegroundService(
                    context,
                    Intent(context, BinderClipService::class.java).setAction(ACTION_START),
                )
            }.onFailure {
                DiagnosticLog.warning("Could not start BinderClipService: ${it.message}")
            }
        }

        fun startIfPaired(context: Context) {
            if (DeviceStore(context).groupKey == null) return
            startFromBackground(context)
        }
    }

    private lateinit var store: DeviceStore
    private lateinit var client: WebSocketClient
    private lateinit var clipboard: AppClipboard
    private var clipboardListener: ClipboardManager.OnPrimaryClipChangedListener? = null
    @Volatile private var stopping = false
    private lateinit var nsdManager: NsdManager
    private var nsdDiscoveryListener: NsdManager.DiscoveryListener? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val executor = Executors.newSingleThreadExecutor()
    private val reconnectExecutor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor()
    @Volatile private var filesServedAtMs = 0L
    @Volatile private var filesBrowsing = false
    private var shareRetry: ScheduledFuture<*>? = null
    private var networkDebounceFuture: ScheduledFuture<*>? = null
    private var bluetoothLink: BluetoothLink? = null
    private var bluetoothEvaluator: ScheduledFuture<*>? = null
    @Volatile private var networkAvailable = false
    private var lastBtEnablePromptMs = 0L
    /** Epoch ms when the WebSocket first became connected on top of an active Bluetooth session. */
    private var wsStableSinceMs = 0L
    /** True while a Bluetooth session is live, so the WS probe only runs once per BT session. */
    private var wsProbedOnThisBtSession = false
    /** Set when we tear down Bluetooth to hand off to a (stable) WebSocket. If that WebSocket
     *  later drops, re-arm Bluetooth immediately instead of waiting for the 20s stall detector. */
    private var btTornDownForWsAtMs = 0L

    @Volatile
    private var uiVisible = false
    private lateinit var clipboardOrdering: ClipboardOrdering
    private var currentClipboard: LocalClipboardContent? = null
    private var lastReadFingerprint: String? = null
    private var remoteClipboardEcho: String? = null
    private var remoteClipboardToken: Long? = null
    private var lastReadClipboardToken: Long? = null
    private var hasObservedClipboard = false
    private var wsClipboardReady = false
    private var btClipboardReady = false
    private var pendingImage: ImagePayload? = null
    private var transferStatus: String? = null
    private var transferProgress: TransferProgress? = null
    private var transferRevision = 0L
    private var transferUpdatedAtMs = 0L
    private var lastError: String? = null
    private var pairingHint: String? = null
    /** Staging for a new pairing, so the Mac we already have survives a failed attempt. */
    private val pairingSwap = PairingSwap()
    private var pairingSwapTimeout: ScheduledFuture<*>? = null

    @Volatile
    private var rootAvailable = false

    @Volatile
    private var automaticClipboardEnabled = false

    private var shizukuCapture: ShizukuClipboardCapture? = null
    private var shizukuToken: Long? = null
    private var shizukuPausedNotice: ScheduledFuture<*>? = null
    private var shizukuRebind: ScheduledFuture<*>? = null
    private val shizukuStatusListener: (ShizukuStatus) -> Unit = { runServiceWork { updateShizukuCapture(); publishState() } }

    private var backgroundPoll: ScheduledFuture<*>? = null
    private val pollInFlight = java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile private var interactive = true
    private val clipboardReadCache = ClipboardReadCache<RootClipboardBridge.Clip>()
    @Volatile private var remoteSleepUntilMs = 0L

    private val screenStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (stopping) return
            when (intent?.action) {
                Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT -> runServiceWork {
                    interactive = true
                    remoteSleepUntilMs = 0L
                    clipboardReadCache.invalidate()
                    bluetoothLink?.resetRetry()
                    client.setInteractive(true)
                    bluetoothLink?.setInteractive(true)
                    if (automaticClipboardEnabled) startBackgroundPolling()
                    if (store.groupKey != null && !client.isConnected()) requestConnectResettingBackoff("screen_on")
                }
                Intent.ACTION_SCREEN_OFF -> runServiceWork {
                    interactive = false
                    client.setInteractive(false)
                    bluetoothLink?.setInteractive(false)
                    stopBackgroundPolling()
                }
            }
        }
    }

    /** The service's only work thread: every callback that touches service state re-dispatches here. */
    private fun runServiceWork(work: () -> Unit) {
        if (stopping) return
        try {
            executor.execute { if (!stopping) work() }
        } catch (error: RejectedExecutionException) {
            if (!stopping) throw error
        }
    }

    override fun onCreate() {
        super.onCreate()
        DiagnosticLog.initialize(this)
        store = DeviceStore(this)
        clipboard = AppClipboard(this)
        val bootId = runCatching { android.provider.Settings.Global.getInt(contentResolver, "boot_count").toString() }.getOrDefault("unknown")
        clipboardOrdering = ClipboardOrdering(store.deviceId, uptime = android.os.SystemClock::elapsedRealtime,
            bootId = bootId, checkpoint = store.clipboardCheckpoint())
        ImageClipboard.clearStale(this)
        nsdManager = getSystemService(Context.NSD_SERVICE) as NsdManager

        createChannel()
        enterForeground("Starting BinderClip…")

        // Transport callbacks arrive on socket and Bluetooth threads. Each one hops onto the work
        // thread before it touches state, so `store`, the transport flags and publishState() are
        // only ever mutated by that single thread. receiveText/receiveImage already serialize
        // themselves through receiveOrderedClipboard.
        val phoneFilesHost = object : PhoneFilesHost {
            private val storage by lazy { PhoneStorage(android.os.Environment.getExternalStorageDirectory()) }
            override fun access() = when {
                !store.isPhoneFilesEnabled() -> PhoneFilesAccess.DISABLED
                !android.os.Environment.isExternalStorageManager() -> PhoneFilesAccess.DENIED
                else -> PhoneFilesAccess.ENABLED
            }
            override fun storage() = storage
            override fun onServed() {
                filesServedAtMs = android.os.SystemClock.elapsedRealtime()
                if (!filesBrowsing) runServiceWork { refreshFilesBrowsing() }
            }
            override fun volume(): Pair<Long, Long> {
                val stats = android.os.StatFs(storage.root.path)
                return stats.totalBytes to stats.availableBytes
            }
        }
        client = WebSocketClient(
            store = store,
            transferStore = FileTransferStore.forContext(this),
            deviceNameProvider = { DeviceNames.android(this) },
            onText = ::receiveText,
            onOpenUrl = { url -> runServiceWork { receiveOpenUrl(url) } },
            onImage = ::receiveImage,
            onFile = { file -> runServiceWork { receiveFile(file) } },
            publishFile = DownloadPublisher(contentResolver)::publish,
            onSharedAck = ::sharedAcknowledged,
            onSharedText = ::receiveSharedText,
            onTransferStatus = { progress -> runServiceWork { updateTransferStatus(progress) } },
            onStatus = { status -> runServiceWork { updateStatus(status) } },
            onFailure = { failure -> runServiceWork { reportFailure(failureText(failure)) } },
            onPeerIdentity = { id, name -> runServiceWork { onPeerIdentified(id, name) } },
            onRosterChanged = { runServiceWork { publishState() } },
            onDisconnected = { runServiceWork { onWebSocketClosed() } },
            onRemoteSleep = { runServiceWork { peerSleeping() } },
            onProtocolFailure = { runServiceWork { reportFailure(getString(R.string.secure_connection_failed)) } },
            onSyncConnected = { supported, sample -> clipboardConnected(supported, sample, websocket = true) },
            onSyncControl = { json -> clipboardControl(json, websocket = true) },
            onSyncText = { text, stamp -> receiveOrderedClipboard(LocalClipboardContent.Text(text), stamp) },
            onSyncImage = { image, stamp -> receiveOrderedClipboard(LocalClipboardContent.Image(image), stamp) },
            phoneFilesHost = phoneFilesHost,
            onUnpaired = { runServiceWork {
                discardPendingPairingSwap()
                lastError = null
                pairingHint = null
                store.unpair()
                resetClipboardOrdering()
                stopNsdDiscovery()
                bluetoothLink?.stop()
                DiagnosticLog.info("Mac unpaired this phone")
                runServiceWork { pairingChanged() }
                publishState()
            } },
        )
        val power = getSystemService(PowerManager::class.java)
        interactive = power?.isInteractive != false
        client.setInteractive(interactive)

        bluetoothLink = BluetoothLink(this, store, { DeviceNames.android(this) }, object : BluetoothLink.Callbacks {
            override fun onRemoteSleep() = runServiceWork { peerSleeping() }

            override fun onAuthenticated(remoteId: String, remoteName: String) = runServiceWork {
                commitPairingSwap(remoteId)
                if (automaticClipboardEnabled && interactive) startBackgroundPolling()
                drainQueuedShares()
                store.peer = (store.peer ?: RememberedPeer("Mac", "bluetooth", 0, remoteId, "macOS", false))
                    .copy(name = remoteName.ifBlank { store.peer?.name ?: "Mac" }, deviceId = remoteId, connected = true)
                // Bluetooth is live; stop the WebSocket racer from fighting it while we probe for
                // a better path. New BT session -> allow one WS probe.
                wsStableSinceMs = 0L
                wsProbedOnThisBtSession = false
                btTornDownForWsAtMs = 0L
                client.setReconnectSuppressed(true)
                publishState()
            }

            override fun onEndpoints(endpoints: List<String>) {
                runServiceWork {
                    val merged = SyncProtocol.mergeAdvertisedEndpoints(store.peerCandidates, endpoints)
                    if (merged != store.peerCandidates) {
                        store.peerCandidates = merged
                        DiagnosticLog.info("Mac endpoints from Bluetooth: ${merged.joinToString()}")
                    }
                    // BLE handed us the live mesh/LAN endpoints. Probe the faster WebSocket path
                    // once per BT session (mesh-first) so a flaky tunnel doesn't tear down and
                    // re-establish Bluetooth in an endless loop. Bluetooth stays as fallback.
                    if (!client.isConnected() && !wsProbedOnThisBtSession) {
                        wsProbedOnThisBtSession = true
                        client.forceReconnect()
                    }
                }
            }

            override fun onLinkDown(reason: String) = runServiceWork {
                btClipboardReady = false
                if (store.groupKey != null) DiagnosticLog.info("Bluetooth link down ($reason)")
                client.setReconnectSuppressed(false)
                if (!client.isConnected()) resumeTextShares()
                refreshNsdDiscovery()
                publishState()
            }

            override fun onSyncConnected(supported: Boolean, sample: ClipboardClockSample?) = clipboardConnected(supported, sample, websocket = false)
            override fun onSyncControl(json: org.json.JSONObject) = clipboardControl(json, websocket = false)
            override fun onSyncText(text: String, stamp: ClipboardStamp?) = receiveOrderedClipboard(LocalClipboardContent.Text(text), stamp)
            override fun onSharedAck(id: String) = sharedAcknowledged(id)
            override fun onSharedText(share: QueuedShare, isCurrent: () -> Boolean, acknowledge: () -> Unit) =
                receiveSharedText(share, isCurrent, acknowledge)
            override fun onText(text: String) = receiveText(text)
            override fun onOpenUrl(url: String) = receiveOpenUrl(url)

            override fun onRename(deviceId: String, name: String) = runServiceWork {
                store.applyRename(deviceId, SyncProtocol.sanitizeDeviceName(name))
                publishState()
            }

            override fun onUnpair() = runServiceWork {
                discardPendingPairingSwap()
                DiagnosticLog.info("Mac unpaired this phone (bluetooth)")
                stopNsdDiscovery()
                unpair()
            }
        })

        bluetoothLink?.setInteractive(interactive)

        clipboardListener = ClipboardManager.OnPrimaryClipChangedListener {
            if (stopping) return@OnPrimaryClipChangedListener
            clipboardReadCache.invalidate()
            if (interactive && (uiVisible || automaticClipboardEnabled)) {
                runServiceWork { if (!stopping) sendCurrentClipboard(userInitiated = false, fromCallback = true) }
            }
        }
        clipboard.addPrimaryClipChangedListener(clipboardListener!!)

        registerNetworkCallback()
        refreshNetworkAvailable()
        refreshNsdDiscovery()
        bluetoothEvaluator = reconnectExecutor.scheduleWithFixedDelay({ runServiceWork(::evaluateBluetooth) }, 5_000, 5_000, TimeUnit.MILLISECONDS)

        val screenFilter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        registerReceiver(screenStateReceiver, screenFilter)

        shizukuCapture = ShizukuClipboardCapture(this, executor,
            onClip = ::receiveShizukuClip,
            onActiveChanged = { runServiceWork { shizukuCaptureChanged() } })
        ShizukuAccess.initialize(this)
        ShizukuAccess.addListener(shizukuStatusListener)

        runServiceWork {
            applyClipboardAutomation()
            if (stopping) return@runServiceWork
            if (store.groupKey != null) {
                client.connect()
            }
            publishState()
        }
        publishState()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action ?: ACTION_START) {
            ACTION_PAIR -> intent?.getStringExtra(EXTRA_URI)?.let { uri -> runServiceWork { pair(uri) } }

            ACTION_UNPAIR -> runServiceWork(::unpair)

            ACTION_SEND_CURRENT -> runServiceWork { sendCurrentClipboard(userInitiated = true) }

            ACTION_OPEN_MAC_TAB -> {
                val receiver = intent?.let {
                    androidx.core.content.IntentCompat.getParcelableExtra(it, EXTRA_MAC_TAB_RECEIVER, android.os.ResultReceiver::class.java)
                }
                if (receiver != null) client.requestBrowserTab { error, url ->
                    receiver.send(error, android.os.Bundle().apply { putString(EXTRA_MAC_TAB_URL, url) })
                }
            }

            ACTION_SEARCH_RECONNECT -> resetReconnectBackoffAndTrigger("user_reconnect")

            ACTION_SEND_SHARED -> {
                runServiceWork {
                    drainQueuedShares()
                    if (!client.isConnected()) {
                        FileTransferStore.forContext(this).next(store.peer?.deviceId.orEmpty())?.let {
                            updateTransferStatus(it.metadata.progress(TransferProgress.State.QUEUED))
                        }
                    }
                    client.resumeQueuedTransfers()
                    if (!client.isConnected() && !client.isConnecting()) {
                        client.forceReconnect()
                    }
                }
            }

            ACTION_RETRY_TRANSFER -> intent?.getStringExtra(EXTRA_TRANSFER_ID)?.let { id ->
                runServiceWork { client.retryTransfer(id) }
            }

            ACTION_AUTO_APPLY_CLIPBOARD -> runServiceWork {
                store.autoApplyClipboard = intent?.getBooleanExtra("enabled", false) == true
                publishState()
            }

            ACTION_CANCEL_TRANSFER -> intent?.getStringExtra(EXTRA_TRANSFER_ID)?.let { id ->
                runServiceWork { client.cancelTransfer(id) }
            }

            ACTION_COPY_SHARED_TEXT -> runServiceWork {
                store.nextReceivedShare()?.let { share ->
                    applyText(share.text)
                    store.removeReceivedShare(share.id)
                    publishState()
                }
            }

            ACTION_COPY_SHARED_IMAGE -> intent?.getStringExtra(EXTRA_TRANSFER_ID)?.let { id ->
                runServiceWork {
                    val peer = store.peer ?: return@runServiceWork
                    val row = FileTransferStore.forContext(this).downloadHistory(peer.deviceId).firstOrNull { it.id == id }
                    val uri = row?.downloadUri ?: return@runServiceWork
                    val image = ImageClipboard.readUri(this, android.net.Uri.parse(uri), row.mimeType)
                    if (image == null || runCatching { applyImage(image) }.isFailure) {
                        syncToast(getString(R.string.transfer_failed))
                    }
                }
            }

            ACTION_COPY_PENDING -> runServiceWork {
                store.pendingText?.let { text ->
                    applyText(text)
                    store.pendingText = null
                    syncToast(getString(R.string.toast_copied_text))
                }
                pendingImage?.let { image ->
                    applyImage(image)
                    pendingImage = null
                    syncToast(getString(R.string.toast_copied_image))
                }
                publishState()
            }

            ACTION_UI_VISIBLE -> runServiceWork {
                uiVisible = intent?.getBooleanExtra("visible", false) ?: false
                if (uiVisible && !client.isConnected() && store.groupKey != null) {
                    requestConnectResettingBackoff("ui_visible")
                }
            }

            ACTION_SET_SYNC_TOASTS -> runServiceWork {
                store.setSyncToastHidden(intent?.getBooleanExtra("hidden", false) ?: false)
                publishState()
            }

            ACTION_SET_BT_FALLBACK -> runServiceWork {
                store.setBtFallbackEnabled(intent?.getBooleanExtra("enabled", false) ?: false)
                if (!store.isBtFallbackEnabled()) bluetoothLink?.stop()
                evaluateBluetooth()
                publishState()
            }

            ACTION_SET_AUTOSTART -> runServiceWork {
                store.setAutostartEnabled(intent?.getBooleanExtra("enabled", true) ?: true)
                publishState()
            }

            ACTION_SET_PHONE_FILES -> runServiceWork {
                store.setPhoneFilesEnabled(intent?.getBooleanExtra("enabled", false) ?: false)
                client.phoneFilesStateChanged()
                publishState()
            }

            ACTION_REFRESH_CAPABILITIES -> runServiceWork {
                ShizukuAccess.refresh()
                applyClipboardAutomation()
                if (stopping) return@runServiceWork
                if (store.groupKey != null && !client.isConnected()) client.connect()
                // The user may be back from granting or revoking "All files access".
                client.phoneFilesStateChanged()
                publishState()
            }

            ACTION_REMOVE_MEMBER -> intent?.getStringExtra(EXTRA_MEMBER_ID)?.let { id ->
                runServiceWork {
                    // Removing the paired Mac is a full unpair: Bluetooth and discovery stop too.
                    if (store.peer?.deviceId == id) {
                        stopNsdDiscovery()
                        unpair()
                    } else {
                        store.removeMember(id)
                        publishState()
                    }
                }
            }

            ACTION_UPDATE_DEVICE_NAME -> {
                val id = intent?.getStringExtra(EXTRA_MEMBER_ID)
                val newName = intent?.getStringExtra(EXTRA_DEVICE_NAME)?.trim()
                runServiceWork {
                    if (id.isNullOrBlank() || newName.isNullOrBlank()) return@runServiceWork
                    store.applyRename(id, newName)
                    client.sendRename(id, newName)
                    publishState()
                }
            }

            ACTION_START -> if (store.groupKey != null && !client.isConnected()) {
                requestConnectResettingBackoff("action_start")
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        synchronized(this) {
            stopping = true
            stopBackgroundPolling()
            networkDebounceFuture?.cancel(false)
            shizukuPausedNotice?.cancel(false)
            shizukuRebind?.cancel(false)
        }
        ShizukuAccess.removeListener(shizukuStatusListener)
        shizukuCapture?.stop()
        clipboardListener?.let { if (::clipboard.isInitialized) clipboard.removePrimaryClipChangedListener(it) }
        clipboardListener = null
        DiagnosticLog.flush()
        if (::client.isInitialized) client.shutdown()
        bluetoothLink?.shutdown()
        if (::client.isInitialized) publishState(notify = false)
        bluetoothEvaluator?.cancel(false)
        pairingSwapTimeout?.cancel(false)
        stopNsdDiscovery()
        unregisterNetworkCallback()
        runCatching { unregisterReceiver(screenStateReceiver) }
        executor.shutdownNow()
        reconnectExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun unpair() {
        discardPendingPairingSwap()
        lastError = null
        pairingHint = null
        pendingImage = null
        store.unpair()
        resetClipboardOrdering()
        client.close()
        bluetoothLink?.stop()
        pairingChanged()
        publishState()
    }

    private fun resetReconnectBackoffAndTrigger(reason: String) {
        runServiceWork {
            Log.d("BinderClip", "Triggering reconnect ($reason)")
            client.forceReconnect()
        }
    }

    private fun requestConnectResettingBackoff(reason: String) {
        runServiceWork {
            Log.d("BinderClip", "Requesting connect ($reason)")
            client.requestConnectResettingBackoff()
        }
    }

    /**
     * A pairing link replaces the key and peer immediately, before the new Mac has answered. Keep the
     * old pairing restorable until it does (see [PairingSwap]).
     */
    private fun pair(uri: String) {
        val info = SyncProtocol.parsePairingUrl(uri)
        val nextKey = info?.let { SyncProtocol.decodeBase64(it.psk) }
        if (info == null || nextKey == null) {
            reportFailure(getString(R.string.pair_invalid_code))
            return
        }
        if (store.peer?.deviceId != info.deviceId || store.groupKey?.contentEquals(nextKey) != true) {
            pairingSwap.begin(
                PairingSnapshot(store.groupKey, store.peer, store.peerCandidates, store.lastGoodEndpoint),
                info.deviceId,
                android.os.SystemClock.elapsedRealtime(),
            )
            schedulePairingSwapTimeout()
        }
        runCatching { client.pair(uri) }
            .onSuccess { pairingChanged() }
            .onFailure {
                reportFailure(getString(R.string.pair_failed))
                rollbackPairingSwap()
            }
    }

    private fun schedulePairingSwapTimeout() {
        pairingSwapTimeout?.cancel(false)
        pairingSwapTimeout = reconnectExecutor.schedule({
            runServiceWork {
                if (pairingSwap.expired(android.os.SystemClock.elapsedRealtime())) {
                    DiagnosticLog.info("Pairing to a new Mac timed out")
                    rollbackPairingSwap()
                }
            }
        }, PairingSwap.DEFAULT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
    }

    /** The new Mac proved who it is, so the staged pairing becomes the real one. */
    private fun commitPairingSwap(deviceId: String) {
        when (pairingSwap.authenticated(deviceId)) {
            PairingSwap.Result.Ignored -> return
            PairingSwap.Result.CommittedSameMac -> {
                DiagnosticLog.info("Re-paired with the same Mac; kept its roster")
            }
            PairingSwap.Result.CommittedNewMac -> {
                DiagnosticLog.info("Paired with a new Mac; cleared the previous group's state")
                store.clearPairedData()
            }
        }
        pairingSwapTimeout?.cancel(false)
        pairingSwapTimeout = null
        resetClipboardOrdering()
    }

    /** Puts the previous Mac back because the new pairing never authenticated. */
    private fun rollbackPairingSwap() {
        val previous = pairingSwap.abandon() ?: return
        pairingSwapTimeout?.cancel(false)
        pairingSwapTimeout = null
        store.groupKey = previous.groupKey
        store.peer = previous.peer
        store.peerCandidates = previous.peerCandidates
        store.lastGoodEndpoint = previous.lastGoodEndpoint
        resetClipboardOrdering()
        if (previous.groupKey == null) {
            // Nothing was paired before this attempt, so leave nothing half-written behind.
            store.clearPairedData()
            client.close()
            bluetoothLink?.stop()
            pairingChanged()
            reportFailure(getString(R.string.pair_failed))
            return
        }
        DiagnosticLog.info("Pairing to a new Mac failed; restored the previous pairing")
        pairingChanged()
        client.clearPairingScan()
        client.forceReconnect()
        reportFailure(getString(R.string.pair_failed_kept_previous))
    }

    private fun discardPendingPairingSwap() {
        pairingSwap.abandon()
        pairingSwapTimeout?.cancel(false)
        pairingSwapTimeout = null
    }

    /** The Mac answered with its own identity: the WebSocket link is authenticated end to end. */
    private fun onPeerIdentified(id: String, name: String) {
        commitPairingSwap(id)
        if (automaticClipboardEnabled && interactive) startBackgroundPolling()
        updateShizukuCapture()
        resumeTextShares()
        store.peer = store.peer?.copy(name = name, deviceId = id)
        refreshNsdDiscovery()
        publishState()
    }

    private fun onWebSocketClosed() {
        transferProgress?.takeIf { it.isBusy }?.let {
            updateTransferStatus(it.copy(state = TransferProgress.State.PAUSED))
        }
        wsClipboardReady = false
        resumeTextShares()
        // If the WebSocket just dropped and we had handed the session to it after tearing down
        // Bluetooth, bring Bluetooth back immediately — the tunnel was flaky and BT is the reliable
        // fallback. Fastest re-arm wins over the 20s stall detector.
        if (store.groupKey != null && btTornDownForWsAtMs > 0L) {
            btTornDownForWsAtMs = 0L
            bluetoothLink?.takeIf { store.isBtFallbackEnabled() && !it.isConnected() && !it.isListening() }?.startListening()
        }
        refreshNsdDiscovery()
        publishState()
    }

    private fun receiveText(text: String) = receiveOrderedClipboard(LocalClipboardContent.Text(text), null)

    private fun receiveOpenUrl(url: String) {
        val trimmed = url.trim()
        if (trimmed.isEmpty() || !isWebUrl(trimmed)) {
            reportFailure(getString(R.string.error_open_link))
            return
        }
        notifyOpenUrl(trimmed)
        ActivityLog.record(ActivityEvent.Kind.Link, outgoing = false)
        syncToast(getString(R.string.toast_received_link))
    }

    private fun receiveImage(image: ImagePayload) = receiveOrderedClipboard(LocalClipboardContent.Image(image), null)

    private fun clipboardFingerprint(value: LocalClipboardContent): String = when (value) {
        is LocalClipboardContent.Text -> "text:" + SyncProtocol.sha256Hex(value.value)
        is LocalClipboardContent.Image -> "image:" + value.value.sha256
        LocalClipboardContent.Unsupported -> "empty:" + SyncProtocol.sha256Hex(ByteArray(0))
    }

    private fun saveClipboardVersion() { store.saveClipboardCheckpoint(clipboardOrdering.checkpoint()) }

    /** Root boot keep-alive and Shizuku capture both follow the pairing. */
    private fun pairingChanged() {
        // Also syncs the root keep-alive and grants or revokes root clipboard access.
        applyClipboardAutomation()
        publishState()
    }

    private fun resetClipboardOrdering() {
        shareRetry?.cancel(false)
        shareRetry = null
        shizukuToken = null
        transferProgress = null; transferStatus = null; transferRevision += 1
        clipboardOrdering.reset(); currentClipboard = null; lastReadFingerprint = null; hasObservedClipboard = false
        remoteClipboardEcho = null; remoteClipboardToken = null; lastReadClipboardToken = null
        wsClipboardReady = false; btClipboardReady = false
    }

    private fun clipboardToken(clip: ClipData?): Long? = clip?.let {
        if (AppProfile.current.isDebug) System.identityHashCode(it).toLong() else it.description.timestamp
    }

    private fun observeClipboard(value: LocalClipboardContent, force: Boolean = false, bootstrap: Boolean = false, publish: Boolean = true): ClipboardStamp? {
        if (value is LocalClipboardContent.Text && value.value.toByteArray(Charsets.UTF_8).size > SyncProtocol.MAXIMUM_TEXT_BYTES) return null
        val fingerprint = clipboardFingerprint(value)
        if (!force && lastReadFingerprint == fingerprint) return null
        lastReadFingerprint = fingerprint
        hasObservedClipboard = true
        currentClipboard = value
        val kind = fingerprint.substringBefore(':')
        val stamp = clipboardOrdering.observe(kind, fingerprint.substringAfter(':'), force, bootstrap) ?: return null
        saveClipboardVersion()
        if (publish && (!bootstrap || stamp.time > 0)) publishClipboard(stamp)
        return stamp
    }

    private fun captureClipboard(publish: Boolean = false) {
        if (!interactive || !(AppProfile.current.isDebug || uiVisible || automaticClipboardEnabled)) return
        if (debugBoardMirrorsRemote()) return
        val value = ClipboardClassifier.read(this, clipboard)
        // A denied/locked read is not a user clearing the clipboard.
        if (value == LocalClipboardContent.Unsupported && !AppProfile.current.isDebug && clipboard.primaryClip == null) return
        val token = clipboardToken(clipboard.primaryClip)
        val changed = hasObservedClipboard && token != null && lastReadClipboardToken != null && token != lastReadClipboardToken
        lastReadClipboardToken = token
        observeClipboard(value, force = changed, bootstrap = !hasObservedClipboard, publish = publish)
    }

    private fun sendCurrentClipboard(userInitiated: Boolean = false, fromCallback: Boolean = false) {
        val value = ClipboardClassifier.read(this, clipboard)
        val fingerprint = clipboardFingerprint(value)
        val token = clipboardToken(clipboard.primaryClip)
        if (!userInitiated && remoteClipboardEcho == fingerprint && token == remoteClipboardToken) {
            remoteClipboardEcho = null
            lastReadFingerprint = fingerprint
            lastReadClipboardToken = token
            hasObservedClipboard = true
            return
        }
        remoteClipboardEcho = null
        val changed = fromCallback && (token == null || token != lastReadClipboardToken)
        lastReadClipboardToken = token
        val stamp = observeClipboard(value, force = userInitiated || changed,
            bootstrap = !hasObservedClipboard && !fromCallback, publish = !userInitiated)
        if (userInitiated && stamp != null && value != LocalClipboardContent.Unsupported) {
            val sent = publishClipboard(stamp)
            if (value is LocalClipboardContent.Text) {
                updateTransferStatus(TransferProgress(
                    if (sent) TransferProgress.State.SENT else TransferProgress.State.PAUSED, "text"))
            } else if (!sent && value is LocalClipboardContent.Image) {
                updateTransferStatus(TransferProgress(TransferProgress.State.PAUSED, "image"))
            }
        } else if (userInitiated && value == LocalClipboardContent.Unsupported) toast(getString(R.string.toast_clipboard_unsupported))
    }

    private fun publishClipboard(stamp: ClipboardStamp, websocket: Boolean? = null): Boolean {
        val useWs = websocket ?: client.isConnected()
        if (useWs && !wsClipboardReady || !useWs && !btClipboardReady) return false
        val sent = when (val value = currentClipboard) {
            is LocalClipboardContent.Text -> if (clipboardFingerprint(value) != stamp.fingerprint) false
                else if (useWs) client.sendText(value.value, stamp.hash, stamp)
                else bluetoothLink?.takeIf { it.isConnected() }?.sendClipboard(value.value, stamp) == true
            is LocalClipboardContent.Image -> if (clipboardFingerprint(value) != stamp.fingerprint) false
                else if (useWs) client.sendImage(value.value, stamp)
                else {
                    // Bluetooth can't carry images; announce the version so ordering stays current.
                    sendClipboardControl(clipboardState(), websocket)
                    false
                }
            else -> sendClipboardControl(clipboardState(), websocket)
        }
        if (sent) {
            clipboardOrdering.markPublished(stamp.event); saveClipboardVersion()
            when (val value = currentClipboard) {
                is LocalClipboardContent.Text -> ActivityLog.record(
                    if (isWebUrl(value.value.trim())) ActivityEvent.Kind.Link else ActivityEvent.Kind.Text, outgoing = true)
                is LocalClipboardContent.Image -> ActivityLog.record(ActivityEvent.Kind.Image, outgoing = true)
                else -> Unit
            }
        }
        return sent
    }

    private fun clipboardState(): org.json.JSONObject = org.json.JSONObject().put("type", "clipboard_state").also { json ->
        clipboardOrdering.head?.putInto(json)
        val available = currentClipboard?.let { clipboardFingerprint(it) == clipboardOrdering.head?.fingerprint } == true
        json.put("clipAvailable", if (available) 1 else 0)
    }

    private fun sendClipboardControl(json: org.json.JSONObject, websocket: Boolean? = null): Boolean {
        return if (websocket ?: client.supportsClipboardSync()) client.sendClipboardControl(json)
        else bluetoothLink?.sendClipboardControl(json) == true
    }

    private fun clipboardConnected(supported: Boolean, sample: ClipboardClockSample?, websocket: Boolean) = runServiceWork {
        sample?.let { clipboardOrdering.calibrate(it) }
        captureClipboard()
        saveClipboardVersion()
        if (websocket) wsClipboardReady = true else btClipboardReady = true
        if (supported) sendClipboardControl(clipboardState(), websocket)
    }

    private fun clipboardControl(json: org.json.JSONObject, websocket: Boolean) = runServiceWork {
        runCatching {
            captureClipboard()
            if (json.optString("type") == "clipboard_request") {
                val head = clipboardOrdering.head
                if (head != null && json.optString("requestEvent") == head.event && currentClipboard != null) {
                    publishClipboard(head, websocket)
                } else sendClipboardControl(clipboardState(), websocket)
                return@runCatching
            }
            val remote = ClipboardStamp.parse(json)
            val local = clipboardOrdering.head
            when {
                remote == null -> if (local != null && currentClipboard != null) publishClipboard(local, websocket)
                remote == local -> {
                    clipboardOrdering.receive(remote); saveClipboardVersion()
                    if ((currentClipboard == null || currentClipboard == LocalClipboardContent.Unsupported) && remote.kind != "empty" && json.optInt("clipAvailable", 1) == 1 && (remote.kind == "text" || websocket)) {
                        sendClipboardControl(org.json.JSONObject().put("type", "clipboard_request").put("requestEvent", remote.event), websocket)
                    }
                }
                local != null && local > remote -> publishClipboard(local, websocket)
                remote.kind == "empty" || remote.fingerprint == local?.fingerprint -> {
                    clipboardOrdering.receive(remote)
                    if (remote.kind == "empty") currentClipboard = null
                    saveClipboardVersion()
                    if (remote.kind != "empty" && (currentClipboard == null || currentClipboard == LocalClipboardContent.Unsupported) &&
                        json.optInt("clipAvailable", 1) == 1 && (remote.kind == "text" || websocket)) {
                        sendClipboardControl(org.json.JSONObject().put("type", "clipboard_request").put("requestEvent", remote.event), websocket)
                    }
                }
                json.optInt("clipAvailable", 1) == 0 -> Unit
                remote.kind == "text" || websocket -> sendClipboardControl(
                    org.json.JSONObject().put("type", "clipboard_request").put("requestEvent", remote.event), websocket)
            }
        }.onFailure { reportFailure(getString(R.string.secure_connection_failed)) }
    }

    private fun receiveOrderedClipboard(value: LocalClipboardContent, stamp: ClipboardStamp?) = runServiceWork {
        if (store.groupKey == null) return@runServiceWork
        captureClipboard()
        val fingerprint = clipboardFingerprint(value)
        if (stamp != null && stamp.fingerprint != fingerprint) { reportFailure(getString(R.string.secure_connection_failed)); return@runServiceWork }
        val missingPayload = currentClipboard == null || currentClipboard == LocalClipboardContent.Unsupported
        val changed = if (stamp == null) {
            clipboardOrdering.observe(fingerprint.substringBefore(':'), fingerprint.substringAfter(':'), force = true) != null
        } else clipboardOrdering.receive(stamp)
        if (stamp != null && clipboardOrdering.head != stamp) { sendClipboardControl(clipboardState()); return@runServiceWork }
        currentClipboard = value
        saveClipboardVersion()
        if (!changed && !missingPayload) return@runServiceWork
        lastReadFingerprint = fingerprint
        hasObservedClipboard = true
        when (value) {
            is LocalClipboardContent.Text -> {
                pendingImage = null
                val applied = store.autoApplyClipboard && runCatching { applyText(value.value); true }.getOrDefault(false)
                if (applied) { ActivityLog.record(ActivityEvent.Kind.Text, outgoing = false); syncToast(getString(R.string.notif_received_text)); store.pendingText = null }
                else store.pendingText = value.value
            }
            is LocalClipboardContent.Image -> {
                store.pendingText = null
                val applied = store.autoApplyClipboard && runCatching { applyImage(value.value); true }.getOrDefault(false)
                if (applied) { ActivityLog.record(ActivityEvent.Kind.Image, outgoing = false); syncToast(getString(R.string.notif_received_image, value.value.mimeType)); pendingImage = null }
                else pendingImage = value.value
            }
            else -> Unit
        }
        publishState()
    }

    private fun receiveFile(file: ReceivedFile) {
        if (stopping) return
        val uri = file.downloadUri?.let(android.net.Uri::parse) ?: return
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, file.metadata.mimeType)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        val fallback = Intent(DownloadManager.ACTION_VIEW_DOWNLOADS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val target = if (view.resolveActivity(packageManager) != null) view else fallback
        val notification = NotificationCompat.Builder(this, FILE_CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentTitle(file.metadata.name)
            .setContentText(getString(R.string.file_saved_downloads))
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(this, file.metadata.id.hashCode(), target,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            .build()
        getSystemService(NotificationManager::class.java).notify("received-file", file.metadata.id.hashCode(), notification)
    }

    private fun resumeTextShares() {
        shareRetry?.cancel(false)
        shareRetry = null
        drainQueuedShares()
    }

    private fun drainQueuedShares() {
        if (store.groupKey == null || shareRetry != null) return
        val share = store.nextQueuedShare() ?: return
        val sent = if (client.isConnected()) client.sendShare(share) else bluetoothLink?.sendShare(share) == true
        if (!sent) return
        shareRetry = reconnectExecutor.schedule({ runServiceWork {
            shareRetry = null
            drainQueuedShares()
        } }, 20, TimeUnit.SECONDS)
    }

    private fun sharedAcknowledged(id: String) = runServiceWork {
        val share = store.nextQueuedShare()
        if (share?.id != id || !store.removeQueuedShare(id)) return@runServiceWork
        shareRetry?.cancel(false)
        shareRetry = null
        val kind = if (isWebUrl(share.text.trim())) "link" else "text"
        updateTransferStatus(TransferProgress(TransferProgress.State.SENT, kind, transferId = id))
        drainQueuedShares()
    }

    private fun receiveSharedText(share: QueuedShare, isCurrent: () -> Boolean, acknowledge: () -> Unit) = runServiceWork {
        if (!isCurrent() || store.groupKey == null) return@runServiceWork
        if (runCatching { store.receiveShare(share) }.getOrDefault(false)) {
            acknowledge()
            publishState()
        }
    }

    private fun applyText(text: String) {
        clipboard.setPrimaryClip(ClipData.newPlainText("BinderClip", text))
        remoteClipboardEcho = "text:" + SyncProtocol.sha256Hex(text)
        remoteClipboardToken = clipboardToken(clipboard.primaryClip)
        lastReadClipboardToken = remoteClipboardToken
    }

    private fun applyImage(image: ImagePayload) {
        ImageClipboard.write(this, clipboard, image)
        remoteClipboardEcho = "image:" + image.sha256
        remoteClipboardToken = clipboardToken(clipboard.primaryClip)
        lastReadClipboardToken = remoteClipboardToken
    }

    private fun pollAllowed(): Boolean = !stopping && !debugBoardMirrorsRemote() && PowerPolicy.shouldPoll(
        automaticClipboardEnabled, interactive, store.groupKey != null,
    )

    /**
     * Once Shizuku reads the system clipboard, debug's private board only mirrors remote content; observing it as a
     * local copy would re-stamp the Mac's clip over the phone's newer one.
     */
    private fun debugBoardMirrorsRemote(): Boolean = AppProfile.current.isDebug && shizukuCapture?.active == true

    private fun peerSleeping() {
        remoteSleepUntilMs = android.os.SystemClock.elapsedRealtime() + PowerPolicy.REMOTE_SLEEP_MS
        client.setReconnectSuppressed(false)
        client.deferReconnect(PowerPolicy.REMOTE_SLEEP_MS)
        bluetoothLink?.deferReconnect(PowerPolicy.REMOTE_SLEEP_MS)
    }

    @Synchronized private fun startBackgroundPolling() {
        if (stopping) return
        stopBackgroundPolling()
        if (!interactive || store.groupKey == null) return
        // The read executes on this scheduler, so fixed delay bounds in-flight polls to one.
        backgroundPoll = reconnectExecutor.scheduleWithFixedDelay({
            if (!pollAllowed() || !pollInFlight.compareAndSet(false, true)) return@scheduleWithFixedDelay
            try {
                EnergyCounters.add("clipboard.poll")
                val ticket = clipboardReadCache.generation()
                val primary = clipboard.primaryClip
                val token = clipboardToken(primary)
                val metadata = primary?.let { clip ->
                    val item = clip.takeIf { it.itemCount > 0 }?.getItemAt(0)
                    // Once/minute revalidation also catches providers mutating a stable URI.
                    val bucket = android.os.SystemClock.elapsedRealtime() / 60_000
                    "$bucket:${clip.description.timestamp}:${clip.description}:${item?.uri}:${item?.text}"
                } ?: run { pollInFlight.set(false); return@scheduleWithFixedDelay }
                val clip = clipboardReadCache.read(metadata) {
                    EnergyCounters.add("clipboard.read")
                    RootClipboardBridge.read(this, clipboard)
                }
                runServiceWork {
                    try {
                        if (!pollAllowed() || ticket != clipboardReadCache.generation()) return@runServiceWork
                        val value = when (clip) {
                            is RootClipboardBridge.Clip.Text -> LocalClipboardContent.Text(clip.value)
                            is RootClipboardBridge.Clip.Image -> LocalClipboardContent.Image(clip.value)
                            else -> null
                        }
                        if (value != null) {
                            val changed = hasObservedClipboard && token != null && lastReadClipboardToken != null && token != lastReadClipboardToken
                            lastReadClipboardToken = token
                            observeClipboard(value, force = changed, bootstrap = !hasObservedClipboard)
                        }
                    } finally { pollInFlight.set(false) }
                }
            } catch (_: Exception) { pollInFlight.set(false) }
        }, PowerPolicy.POLL_MS, PowerPolicy.POLL_MS, TimeUnit.MILLISECONDS)
    }

    @Synchronized private fun stopBackgroundPolling() {
        backgroundPoll?.cancel(false)
        backgroundPoll = null
    }

    /**
     * Root grants background clipboard access to BinderClip itself and polls. Without it, Shizuku (or Sui)
     * captures through a shell-uid reader. Debug polls only its private board, and may additionally read
     * the system clipboard through Shizuku once the owner authorizes the debug app there.
     */
    private fun applyClipboardAutomation() {
        if (stopping) return
        rootAvailable = RootClipboardBridge.isAvailable()
        automaticClipboardEnabled = when {
            AppProfile.current.isDebug -> true
            !rootAvailable -> false
            // Hold root-granted clipboard access (and the device-wide toast setting) only while paired.
            store.groupKey == null -> {
                RootClipboardBridge.syncKeepAlive(this, false)
                RootClipboardBridge.revokeBackgroundAccess(this)
                false
            }
            else -> {
                RootClipboardBridge.syncKeepAlive(this, true)
                RootClipboardBridge.enableBackgroundAccess(this)
            }
        }
        if (stopping) return
        store.setRootClipboardAutomationEnabled(automaticClipboardEnabled && rootAvailable)
        if (automaticClipboardEnabled) startBackgroundPolling() else stopBackgroundPolling()
        updateShizukuCapture()
    }

    private fun shizukuCaptureWanted(): Boolean =
        !stopping && store.groupKey != null && (AppProfile.current.isDebug || !automaticClipboardEnabled)

    private fun updateShizukuCapture() {
        val capture = shizukuCapture ?: return
        val status = ShizukuAccess.status.value
        when {
            !shizukuCaptureWanted() -> capture.stop()
            status == ShizukuStatus.Ready -> capture.start()
            else -> capture.binderLost()
        }
        scheduleShizukuPausedNotice()
    }

    private fun shizukuCaptureChanged() {
        val active = shizukuCapture?.active == true
        if (active) store.setShizukuCaptureConfigured(true)
        // The first read after (re)binding precedes this callback; a null token makes it a bootstrap, not a new copy.
        else {
            shizukuToken = null
            // The reader process can die while Shizuku stays up; no status change will follow, so rebind here.
            if (shizukuCaptureWanted() && ShizukuAccess.status.value == ShizukuStatus.Ready && shizukuRebind?.isDone != false) {
                shizukuRebind = reconnectExecutor.schedule({ runServiceWork { updateShizukuCapture() } },
                    SHIZUKU_REBIND_MS, TimeUnit.MILLISECONDS)
            }
        }
        scheduleShizukuPausedNotice()
        publishState()
    }

    private fun shizukuCapturePaused(): Boolean =
        shizukuCaptureWanted() && store.isShizukuCaptureConfigured() && shizukuCapture?.active != true

    /** One quiet notification if capture stays down past the boot grace period; cleared once it recovers. */
    @Synchronized private fun scheduleShizukuPausedNotice() {
        val manager = getSystemService(NotificationManager::class.java)
        if (!shizukuCapturePaused()) {
            shizukuPausedNotice?.cancel(false)
            shizukuPausedNotice = null
            manager.cancel(CAPTURE_PAUSED_NOTIFICATION_ID)
            return
        }
        if (shizukuPausedNotice != null) return
        shizukuPausedNotice = reconnectExecutor.schedule({
            runServiceWork { if (shizukuCapturePaused()) notifyShizukuPaused() }
        }, SHIZUKU_GRACE_MS, TimeUnit.MILLISECONDS)
    }

    private fun notifyShizukuPaused() {
        val target = ShizukuAccess.launchIntent(this)?.takeIf { ShizukuAccess.status.value == ShizukuStatus.NotRunning }
            ?: Intent(this, MainActivity::class.java)
        val open = PendingIntent.getActivity(this, CAPTURE_PAUSED_NOTIFICATION_ID, target,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentTitle(getString(R.string.capture_paused_title))
            .setContentText(getString(R.string.capture_paused_desc))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify(CAPTURE_PAUSED_NOTIFICATION_ID, notification)
    }

    /** Shizuku reads the system clipboard even while BinderClip is in the background; it never writes it. */
    private fun receiveShizukuClip(value: LocalClipboardContent, token: Long) = runServiceWork {
        if (!shizukuCaptureWanted()) return@runServiceWork
        val fingerprint = clipboardFingerprint(value)
        val previous = shizukuToken
        shizukuToken = token
        // Debug echoes land on the private board, never on the system clipboard.
        if (!AppProfile.current.isDebug) {
            lastReadClipboardToken = token
            if (remoteClipboardEcho == fingerprint) {
                remoteClipboardEcho = null
                lastReadFingerprint = fingerprint
                hasObservedClipboard = true
                return@runServiceWork
            }
        }
        // Unsupported content (files, empty clips) is never published as a clear.
        if (value == LocalClipboardContent.Unsupported) return@runServiceWork
        val changed = hasObservedClipboard && previous != null && token != previous
        observeClipboard(value, force = changed, bootstrap = !hasObservedClipboard)
    }

    private fun updateStatus(status: ClientStatus) {
        when {
            status is ClientStatus.Pairing -> pairingHint = getString(R.string.status_pairing_with, status.macName)
            client.isConnected() -> {
                pairingHint = null
                lastError = null
            }
            status == ClientStatus.Connecting || status == ClientStatus.NotPaired -> lastError = null
        }
        publishState()
    }

    private fun failureText(failure: ClientFailure): String = when (failure) {
        ClientFailure.NoAddress -> getString(R.string.error_no_address)
        ClientFailure.SecureFailed -> getString(R.string.secure_connection_failed)
        ClientFailure.KeyRejected -> getString(R.string.error_key_rejected)
        is ClientFailure.Unreachable -> getString(R.string.error_unreachable, failure.hosts.joinToString(", "))
    }

    @Synchronized private fun updateTransferStatus(progress: TransferProgress) {
        if (stopping) return
        val wasBusy = transferProgress?.isBusy == true
        transferProgress = progress
        transferStatus = progress.message(this)
        transferRevision += 1
        transferUpdatedAtMs = android.os.SystemClock.elapsedRealtime()
        // Clipboard images sync silently; only files the user chose to share get a notification.
        if (wasBusy && progress.state == TransferProgress.State.SENT) {
            if (progress.kind == "file") notifyTransferSent(progress)
            else syncToast(getString(R.string.transfer_sent, getString(R.string.transfer_kind_image)))
        }
        if (progress.isSuccess) ActivityLog.record(activityKind(progress.kind), outgoing = progress.state == TransferProgress.State.SENT)
        publishState()
    }

    private fun activityKind(kind: String) = when (kind) {
        "image" -> ActivityEvent.Kind.Image
        "text" -> ActivityEvent.Kind.Text
        "link" -> ActivityEvent.Kind.Link
        else -> ActivityEvent.Kind.File
    }

    private fun reportFailure(message: String) {
        DiagnosticLog.warning("Failure: $message")
        lastError = message
        publishState()
    }

    private fun publishState(notify: Boolean = true) {
        if (stopping && notify) return
        val paired = store.groupKey != null
        val liveConnected = client.isConnected() || bluetoothLink?.isConnected() == true
        // If any transport is live, we are connected — never let a still-racing WebSocket
        // downgrade the phase to "Connecting" when Bluetooth already carries the session.
        val phase = if (liveConnected) ConnectionPhase.Connected
        else ConnectionStatus.phase(paired, liveConnected, client.isConnecting())
        val peer = store.peer?.copy(connected = liveConnected)
        val members = store.members.map { member ->
            if (peer != null && member.deviceId == peer.deviceId) member.copy(connected = liveConnected)
            else member.copy(connected = false)
        }
        val transportType = when {
            client.isConnected() -> {
                val ep = client.connectedEndpoint() ?: store.peer?.host ?: ""
                val host = SyncProtocol.parseEndpoint(ep)?.first ?: ep
                if (host.startsWith("100.")) TransportType.MESH else TransportType.LAN
            }
            bluetoothLink?.isConnected() == true -> TransportType.BLUETOOTH
            else -> TransportType.NONE
        }
        val statusText = when {
            pairingHint != null && phase != ConnectionPhase.Connected -> pairingHint!!
            phase == ConnectionPhase.Reconnecting && !lastError.isNullOrBlank() -> lastError!!
            phase == ConnectionPhase.Connected && !peer?.name.isNullOrBlank() -> peer!!.name
            else -> getString(ConnectionStatus.labelRes(phase))
        }
        val statusWithTransport = when (transportType) {
            TransportType.BLUETOOTH -> getString(R.string.status_via_bluetooth, statusText)
            TransportType.MESH -> getString(R.string.status_via_mesh, statusText)
            else -> statusText
        }
        if (notify) updateNotification(
            if (filesBrowsing && phase == ConnectionPhase.Connected) getString(R.string.notif_mac_browsing_files, statusWithTransport)
            else statusWithTransport)

        AppRuntime.state.value = AppState(
            status = statusText,
            connectionPhase = phase,
            transportType = transportType,
            peer = peer,
            pendingText = store.pendingText != null,
            pendingImage = pendingImage != null,
            pendingSharedText = store.hasPendingSharedText(),
            transferStatus = transferStatus,
            transferProgress = transferProgress,
            transferRevision = transferRevision,
            transferUpdatedAtMs = transferUpdatedAtMs,
            members = members,
            rootAvailable = rootAvailable,
            automaticClipboardEnabled = automaticClipboardEnabled,
            shizukuCaptureActive = shizukuCapture?.active == true,
            shizukuCapturePaused = shizukuCapturePaused(),
            syncToastHidden = store.isSyncToastHidden(),
            autoApplyClipboard = store.autoApplyClipboard,
            btFallbackEnabled = store.isBtFallbackEnabled(),
            bluetoothActive = bluetoothLink?.isConnected() == true,
            bluetoothEnabled = bluetoothLink?.adapterEnabled() == true,
            localDeviceId = store.deviceId,
            localDeviceName = DeviceNames.android(this),
            autostartEnabled = store.isAutostartEnabled(),
            phoneFilesEnabled = store.isPhoneFilesEnabled(),
            phoneFilesGranted = android.os.Environment.isExternalStorageManager(),
            macTabSupported = client.supportsBrowserTabs(),
        )
    }

    /** Shows "browsing files" in the notification while the Mac keeps asking, and clears it after. */
    private fun refreshFilesBrowsing() {
        val idleMs = android.os.SystemClock.elapsedRealtime() - filesServedAtMs
        val browsing = filesServedAtMs > 0 && idleMs < FILES_BROWSING_MS
        if (browsing != filesBrowsing) {
            filesBrowsing = browsing
            publishState()
        }
        if (browsing && !stopping) reconnectExecutor.schedule({ runServiceWork { refreshFilesBrowsing() } },
            FILES_BROWSING_MS - idleMs, TimeUnit.MILLISECONDS)
    }

    private fun isWebUrl(text: String): Boolean {
        return WebLinks.isWebUrl(text)
    }

    private fun toast(msg: String) {
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            Toast.makeText(applicationContext, msg, Toast.LENGTH_SHORT).show()
        }
    }

    /** Clipboard copy/receive/send feedback; suppressed by the Hide Sync Toasts setting. */
    private fun syncToast(msg: String) {
        if (!store.isSyncToastHidden()) toast(msg)
    }

    // MARK: - Notifications

    private fun enterForeground(statusText: String) {
        val notification = notification(statusText)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun createChannel() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val syncChannel = NotificationChannel(CHANNEL, getString(R.string.channel_clipboard_sync), NotificationManager.IMPORTANCE_LOW).apply {
            description = getString(R.string.channel_clipboard_sync_desc)
            setShowBadge(false)
        }
        manager.createNotificationChannel(syncChannel)

        val urlChannel = NotificationChannel(URL_CHANNEL, getString(R.string.channel_browser_links), NotificationManager.IMPORTANCE_DEFAULT).apply {
            description = getString(R.string.channel_browser_links_desc)
        }
        manager.createNotificationChannel(urlChannel)
        manager.createNotificationChannel(NotificationChannel(FILE_CHANNEL, getString(R.string.received_files), NotificationManager.IMPORTANCE_DEFAULT))
    }

    private fun notification(statusText: String): android.app.Notification {
        val pending = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val builder = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentIntent(pending)
            .setOngoing(true)

        val progress = transferProgress
        // Clipboard images are not shares: they never take over the ongoing notification.
        if (progress != null && progress.isBusy && progress.kind == "file") {
            val name = progress.fileName ?: getString(R.string.transfer_kind_file)
            val title = if (progress.isOutgoing) getString(R.string.transfer_sending, name, progress.percent) else getString(R.string.transfer_receiving, name)
            builder.setContentTitle(title)
                .setContentText("${progress.percent}% - $statusText")
                .setProgress(100, progress.percent, false)
            if (progress.canCancel && progress.transferId != null) {
                val cancelIntent = Intent(this, BinderClipService::class.java)
                    .setAction(ACTION_CANCEL_TRANSFER)
                    .putExtra(EXTRA_TRANSFER_ID, progress.transferId)
                val cancelPending = PendingIntent.getService(this, 99, cancelIntent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
                builder.addAction(0, getString(R.string.cancel_transfer), cancelPending)
            }
        } else {
            builder.setContentTitle(AppProfile.current.displayName)
                .setContentText(statusText)
        }
        return builder.build()
    }

    private fun notifyTransferSent(progress: TransferProgress) {
        val title = getString(R.string.transfer_sent, progress.fileName ?: getString(R.string.transfer_kind_file))
        syncToast(title)
        val notif = NotificationCompat.Builder(this, FILE_CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentTitle(title)
            .setContentText(store.peer?.name ?: AppProfile.current.displayName)
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify("sent-file", (progress.transferId ?: "file").hashCode(), notif)
    }

    private fun updateNotification(text: String) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(NOTIFICATION_ID, notification(text))
    }

    private fun notifyOpenUrl(url: String) {
        val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
            addCategory(Intent.CATEGORY_BROWSABLE)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
        }
        val openPending = PendingIntent.getActivity(
            this,
            url.hashCode(),
            viewIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notif = NotificationCompat.Builder(this, URL_CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentTitle(getString(R.string.notif_open_link))
            .setContentText(url)
            .setStyle(NotificationCompat.BigTextStyle().bigText(url))
            .setContentIntent(openPending)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            // The URL is clipboard content: keep it off the lock screen.
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(
                NotificationCompat.Builder(this, URL_CHANNEL)
                    .setSmallIcon(R.drawable.ic_binder_clip)
                    .setContentTitle(getString(R.string.notif_open_link))
                    .build()
            )
            .build()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(103, notif)
    }

    // MARK: - mDNS Discovery

    private fun nsdLog(message: String) {
        Log.i("BinderClipNSD", message)
        DiagnosticLog.info(message)
    }

    private fun startNsdDiscovery() {
        stopNsdDiscovery()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                if (service.serviceType.trimEnd('.') != AppProfile.current.bonjourType) return
                runCatching {
                    if (Build.VERSION.SDK_INT >= 34) {
                        val infoCallback = object : NsdManager.ServiceInfoCallback {
                            override fun onServiceUpdated(info: NsdServiceInfo) {
                                runCatching { nsdManager.unregisterServiceInfoCallback(this) }
                                runServiceWork { handleResolvedMac(info) }
                            }
                            override fun onServiceLost() {}
                            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {}
                            override fun onServiceInfoCallbackUnregistered() {}
                        }
                        nsdManager.registerServiceInfoCallback(service, mainExecutor, infoCallback)
                    } else {
                        val resolveListener = object : NsdManager.ResolveListener {
                            override fun onResolveFailed(serviceInfo: NsdServiceInfo?, errorCode: Int) {}
                            override fun onServiceResolved(info: NsdServiceInfo) {
                                runServiceWork { handleResolvedMac(info) }
                            }
                        }
                        @Suppress("DEPRECATION")
                        nsdManager.resolveService(service, resolveListener)
                    }
                }
            }
            override fun onServiceLost(service: NsdServiceInfo) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                DiagnosticLog.info("NSD discovery failed to start (error $errorCode)")
                runServiceWork { nsdDiscoveryListener = null }
            }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                runServiceWork { nsdDiscoveryListener = null }
            }
        }
        nsdDiscoveryListener = listener
        runCatching { nsdManager.discoverServices(AppProfile.current.bonjourType + ".", NsdManager.PROTOCOL_DNS_SD, listener) }
            .onSuccess { nsdLog("NSD discovery started") }
    }

    private fun stopNsdDiscovery() {
        nsdDiscoveryListener?.let {
            runCatching { nsdManager.stopServiceDiscovery(it) }
            nsdDiscoveryListener = null
        }
    }

    /** Discovery is only useful while disconnected; pause it while connected to save battery. */
    private fun refreshNsdDiscovery() {
        if (store.groupKey == null || client.isConnected()) {
            if (nsdDiscoveryListener != null) nsdLog("NSD paused (paired and connected)")
            stopNsdDiscovery()
        } else if (nsdDiscoveryListener == null) {
            startNsdDiscovery()
        }
    }

    /** Bare "host:port" candidates must stay IPv4 (see parseEndpoint); loopback is never advertised. */
    private fun resolvedIPv4(info: NsdServiceInfo): String? {
        val hosts = if (Build.VERSION.SDK_INT >= 34) {
            info.hostAddresses.mapNotNull { it.hostAddress }
        } else {
            @Suppress("DEPRECATION")
            listOfNotNull(info.host?.hostAddress)
        }
        return hosts.firstOrNull { it.contains('.') && !it.startsWith("127.") }
    }

    private fun handleResolvedMac(info: NsdServiceInfo) {
        if (store.groupKey == null) return
        val host = resolvedIPv4(info) ?: return
        val advertisedId = SyncProtocol.nsdTxt(info.attributes, SyncProtocol.MDNS_TXT_ID)
        if (!SyncProtocol.shouldAcceptDiscoveredMac(store.peer?.deviceId, advertisedId)) {
            nsdLog("Ignoring BinderClip Mac at $host (device id mismatch)")
            return
        }
        val endpoint = "$host:${info.port}"
        val wasKnown = endpoint in store.peerCandidates
        val merged = SyncProtocol.mergeAdvertisedEndpoints(store.peerCandidates, listOf(endpoint))
        if (merged != store.peerCandidates) {
            store.peerCandidates = merged
            nsdLog("Discovered paired Mac at $endpoint")
        }
        if (!client.isConnected() && bluetoothLink?.isConnected() != true) {
            // Only a *new* endpoint warrants resetting the backoff; repeated re-discoveries of an
            // already-known Mac would keep backoff pinned at 1s and starve the Bluetooth fallback.
            // Known endpoints are already handled by the racer's own reconnect schedule.
            if (!wasKnown) {
                client.requestConnectResettingBackoff()
            }
        }
    }

    // MARK: - Bluetooth fallback

    private fun evaluateBluetooth() {
        if (stopping) return
        val link = bluetoothLink ?: return
        if (store.groupKey == null) {
            link.stop()
            return
        }
        if (android.os.SystemClock.elapsedRealtime() < remoteSleepUntilMs) return
        val btConnected = link.isConnected()
        val decision = BtPolicy.decide(
            paired = true,
            fallbackEnabled = store.isBtFallbackEnabled(),
            wsConnected = client.isConnected(),
            btConnected = btConnected,
            backoffSeconds = client.currentBackoffSeconds(),
            networkAvailable = networkAvailable,
            btAdapterOn = link.adapterEnabled(),
            permissionGranted = link.hasPermission(),
            nowMs = android.os.SystemClock.elapsedRealtime(),
            lastWsConnectedMs = client.lastConnectedAtMs(),
        )

        when (decision) {
            BtPolicy.Decision.LISTEN_BT -> {
                if (!btConnected && !link.isListening()) {
                    android.util.Log.i("BinderClipBLE", "Triggering link.startListening()")
                    val started = link.startListening()
                    if (!started) {
                        // startListening can fail (permission/adapter race); retry next cycle.
                        android.util.Log.w("BinderClipBLE", "startListening() did not start, will retry")
                    }
                }
            }
            BtPolicy.Decision.PROMPT_ENABLE_BT -> {
                // The fallback is active (paired, off-network/unreachable) but the radio is off.
                // Apps can't switch the radio on at targetSdk 33+, so guide the user to Settings.
                if (!link.adapterEnabled()) promptBtEnable()
            }
            else -> Unit
        }
        // While Bluetooth carries the session, quiet the WebSocket racer so it stops cycling
        // through LAN/mesh and never fights the BT link. Un-suppress once BT drops.
        client.setReconnectSuppressed(btConnected && !client.isConnected())
        // Promote to WebSocket only once it has been stable for a grace period. Without this, a
        // flaky tunnel (café WARP) that connects then drops would tear BT down every cycle and
        // flap forever.
        val wsStable = client.isConnected()
        if (wsStable && btConnected) {
            if (wsStableSinceMs == 0L) wsStableSinceMs = android.os.SystemClock.elapsedRealtime()
            val stableForMs = android.os.SystemClock.elapsedRealtime() - wsStableSinceMs
            if (stableForMs >= BT_TO_WS_GRACE_MS) {
                DiagnosticLog.info("WebSocket stable ${stableForMs / 1000}s; tearing down Bluetooth")
                btTornDownForWsAtMs = System.currentTimeMillis()
                link.stop()
                publishState()
            }
        } else {
            wsStableSinceMs = 0L
        }
        // Only tear down a scanning Bluetooth link if we are not relying on it as the live
        // transport (i.e. WS is connected AND the grace period elapsed). A mere WS probe that
        // connects briefly must not kill the fallback.
        if (client.isConnected() && !btConnected && link.isListening()) {
            link.stop()
        }
    }

    private fun promptBtEnable() {
        val now = System.currentTimeMillis()
        if (now - lastBtEnablePromptMs < 10 * 60_000L) return
        lastBtEnablePromptMs = now
        val intent = Intent(android.provider.Settings.ACTION_BLUETOOTH_SETTINGS)
        val pending = PendingIntent.getActivity(this, 104, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notif = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_binder_clip)
            .setContentTitle(getString(R.string.notif_bluetooth_fallback_title))
            .setContentText(getString(R.string.notif_bluetooth_fallback_desc))
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify(105, notif)
    }

    // MARK: - Network Monitor

    /** Wi-Fi, Ethernet, or VPN (mesh) can carry the WebSocket; cellular alone cannot reach the Mac. */
    private fun refreshNetworkAvailable() {
        val connectivity = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        networkAvailable = connectivity.allNetworks.any { net ->
            val caps = connectivity.getNetworkCapabilities(net) ?: return@any false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        }
    }

    private fun registerNetworkCallback() {
        val connectivity = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
            .addTransportType(NetworkCapabilities.TRANSPORT_VPN)
            // NetworkRequest excludes VPNs by default even when the transport is listed.
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()

        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                networkAvailable = true
                scheduleNetworkReconnect("network_available")
            }

            override fun onLost(network: Network) {
                scheduleNetworkReconnect("network_lost")
            }
        }
        networkCallback = cb
        connectivity.registerNetworkCallback(request, cb)
        refreshNetworkAvailable()
    }

    @Synchronized private fun scheduleNetworkReconnect(reason: String) {
        if (stopping) return
        networkDebounceFuture?.cancel(false)
        networkDebounceFuture = reconnectExecutor.schedule({
            if (stopping) return@schedule
            refreshNetworkAvailable()
            runServiceWork(::evaluateBluetooth)
            if (PowerPolicy.shouldProbePreferredTransport(client.isConnected(), bluetoothLink?.isConnected() == true,
                    networkAvailable, reason == "network_available")) {
                DiagnosticLog.info("Network became available; probing WebSocket while retaining Bluetooth")
                runServiceWork { if (!client.isConnected()) client.forceReconnect() }
            } else if (!client.isConnected() && bluetoothLink?.isConnected() != true) {
                requestConnectResettingBackoff(reason)
            }
        }, 2, TimeUnit.SECONDS)
    }

    private fun unregisterNetworkCallback() {
        networkCallback?.let {
            val connectivity = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            runCatching { connectivity.unregisterNetworkCallback(it) }
            networkCallback = null
        }
    }
}
