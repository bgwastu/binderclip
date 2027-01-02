package net.wastu.binderclip

import android.os.SystemClock
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Coordinates the Bluetooth fallback/handoff deadlines with the preferred WebSocket transport.
 * All methods run on the service's single-threaded [runServiceWork] executor.
 */
internal class BluetoothFallback(
    private val reconnectExecutor: ScheduledExecutorService,
    private val runServiceWork: (() -> Unit) -> Unit,
    private val isStopping: () -> Boolean,
    private val hasGroupKey: () -> Boolean,
    private val isEnabled: () -> Boolean,
    private val isNetworkAvailable: () -> Boolean,
    private val remoteSleepUntilMs: () -> Long,
    private val client: WebSocketClient,
    private val link: () -> BluetoothLink?,
    private val onPromptEnable: () -> Unit,
    private val onStateChanged: () -> Unit,
) {
    private var evaluator: ScheduledFuture<*>? = null
    /** Epoch ms when the WebSocket first became connected on top of an active Bluetooth session. */
    private var wsStableSinceMs = 0L
    /** True while a Bluetooth session is live, so the WS probe only runs once per BT session. */
    private var wsProbedOnThisBtSession = false
    /** Set when tearing down Bluetooth to hand off to a stable WebSocket. */
    private var btTornDownForWsAtMs = 0L

    fun onBluetoothAuthenticated() {
        wsStableSinceMs = 0L
        wsProbedOnThisBtSession = false
        btTornDownForWsAtMs = 0L
        evaluate()
    }

    fun shouldProbeWebSocket(): Boolean {
        if (client.isConnected() || wsProbedOnThisBtSession) return false
        wsProbedOnThisBtSession = true
        return true
    }

    fun consumePostHandoffDrop(): Boolean {
        if (!hasGroupKey() || btTornDownForWsAtMs <= 0L) return false
        btTornDownForWsAtMs = 0L
        return true
    }

    fun cancel() {
        evaluator?.cancel(false)
        evaluator = null
    }

    // One deadline at a time. A healthy single transport needs no polling timer.
    fun scheduleAfter(delayMs: Long) {
        if (isStopping()) return
        evaluator = reconnectExecutor.schedule(
            { runServiceWork(::evaluate) },
            delayMs.coerceAtLeast(100),
            TimeUnit.MILLISECONDS,
        )
    }

    fun evaluate() {
        if (isStopping()) return
        cancel()
        val bt = link() ?: return
        if (!hasGroupKey()) {
            bt.stop()
            return
        }
        if (!isEnabled()) {
            client.setReconnectSuppressed(false)
            return
        }
        val now = SystemClock.elapsedRealtime()
        val sleepUntil = remoteSleepUntilMs()
        if (now < sleepUntil) {
            scheduleAfter(sleepUntil - now)
            return
        }
        val btConnected = bt.isConnected()
        val decision = BtPolicy.decide(
            paired = true,
            fallbackEnabled = true,
            wsConnected = client.isConnected(),
            btConnected = btConnected,
            backoffSeconds = client.currentBackoffSeconds(),
            networkAvailable = isNetworkAvailable(),
            btAdapterOn = bt.adapterEnabled(),
            permissionGranted = bt.hasPermission(),
            nowMs = now,
            lastWsConnectedMs = client.lastConnectedAtMs(),
        )

        when (decision) {
            BtPolicy.Decision.LISTEN_BT -> {
                if (!btConnected && !bt.isListening()) {
                    if (!bt.canRetry()) scheduleAfter(bt.nextScanMs() - now)
                    else if (!bt.startListening()) scheduleAfter(PowerPolicy.SCAN_WINDOW_MS)
                }
            }
            BtPolicy.Decision.IDLE -> if (!btConnected && !client.isConnected()) {
                scheduleAfter(client.lastConnectedAtMs() + BtPolicy.FALLBACK_AFTER_STALL_MS - now)
            }
            BtPolicy.Decision.PROMPT_ENABLE_BT -> {
                // Apps can't switch the radio on at targetSdk 33+, so guide the user to Settings.
                if (!bt.adapterEnabled()) onPromptEnable()
            }
            else -> Unit
        }
        // Quiet the WebSocket racer while Bluetooth carries the session.
        client.setReconnectSuppressed(btConnected && !client.isConnected())
        // Promote to WebSocket only once it has been stable for the grace period.
        val wsStable = client.isConnected()
        if (wsStable && btConnected) {
            if (wsStableSinceMs == 0L) wsStableSinceMs = SystemClock.elapsedRealtime()
            val stableForMs = SystemClock.elapsedRealtime() - wsStableSinceMs
            if (stableForMs >= BT_TO_WS_GRACE_MS) {
                DiagnosticLog.info("WebSocket stable ${stableForMs / 1000}s; tearing down Bluetooth")
                btTornDownForWsAtMs = System.currentTimeMillis()
                bt.stop()
                onStateChanged()
            } else {
                scheduleAfter(BT_TO_WS_GRACE_MS - stableForMs)
            }
        } else {
            wsStableSinceMs = 0L
        }
        // Only tear down a scanning link if WS is connected; a brief probe must not kill a live fallback.
        if (client.isConnected() && !btConnected && bt.isListening()) {
            bt.stop()
        }
    }

    companion object {
        /** Require the WebSocket to stay up this long before tearing down a working Bluetooth session. */
        const val BT_TO_WS_GRACE_MS = 15_000L
    }
}
