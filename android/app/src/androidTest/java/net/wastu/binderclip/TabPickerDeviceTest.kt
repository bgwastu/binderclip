package net.wastu.binderclip

import android.app.Instrumentation
import androidx.activity.compose.setContent
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class TabPickerDeviceTest {
    @Test fun selectNormalPage() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val app = instrumentation.targetContext
        assumeTrue(app.packageName == "net.wastu.binderclip.debug")
        assumeTrue(InstrumentationRegistry.getArguments().getString("tabPicker") == "true")
        val ui = instrumentation.uiAutomation
        // Intercept the browser intent so tests never navigate the owner's browser.
        val filter = IntentFilter(Intent.ACTION_VIEW).apply {
            addCategory(Intent.CATEGORY_BROWSABLE)
            addDataScheme("https")
        }
        val monitor = instrumentation.addMonitor(filter, Instrumentation.ActivityResult(0, null), true)
        // Avoid OS permission prompts and keep personal network names out of screenshots.
        val prefs = app.getSharedPreferences(MainActivity::class.java.name, 0)
        val previous = if (prefs.contains("wifiPermissionRequested")) prefs.getBoolean("wifiPermissionRequested", false) else null
        prefs.edit().putBoolean("wifiPermissionRequested", true).commit()
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                Thread.sleep(2200)
                fun capture(name: String) {
                    check(ui.rootInActiveWindow?.packageName == app.packageName)
                    File(app.filesDir, name).outputStream().use {
                        check(ui.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it))
                    }
                }
                scenario.onActivity { activity ->
                    activity.setContent {
                        BinderClipTheme {
                            BinderClipScreen(
                                state = AppState(
                                    peer = RememberedPeer("Air", "test", 39422, connected = true),
                                    transportType = TransportType.LAN,
                                    macStatus = PeerStatus("wifi", 47, false, false, "Studio Wi-Fi"),
                                    macTabSupported = true, automaticClipboardEnabled = true,
                                ),
                                notificationsGranted = true, bluetoothGranted = true, permissionRevision = 0,
                                onScan = {}, onRequestNotifications = {}, onSend = {}, onCopy = {}, onReconnect = {},
                                onHotspot = {}, onToggleBtFallback = {}, onRequestBluetooth = {}, onRemove = {},
                                onUpdateDeviceName = { _, _ -> },
                            )
                        }
                    }
                }
                Thread.sleep(800)
                capture("debug-home.png")
                fun clickable(node: AccessibilityNodeInfo, text: String, parent: Boolean = false): Boolean {
                    if (node.text?.contains(text) == true && (node.isClickable || parent)) return true
                    return (0 until node.childCount).any { i ->
                        node.getChild(i)?.let { clickable(it, text, node.isClickable || parent) } == true
                    }
                }
                assertTrue(clickable(ui.rootInActiveWindow, "Studio Wi-Fi"))
                assertTrue(clickable(ui.rootInActiveWindow, "47"))
                scenario.recreate()
                Thread.sleep(1000)
                scenario.onActivity {
                    it.tabs = listOf(
                        MacPage("https://github.com/bgwastu/binderclip", "BinderClip on GitHub", "Brave"),
                        MacPage("https://developer.android.com", "Android Developers", "Brave"),
                        MacPage("https://www.swift.org", "The Swift Programming Language", "Brave"),
                        MacPage("https://www.openstreetmap.org", "OpenStreetMap", "Brave"),
                    )
                }
                Thread.sleep(1100)
                capture("debug-tabs.png")
                fun find(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
                    if (node.text?.contains("Android Developers") == true) return node
                    for (index in 0 until node.childCount) {
                        node.getChild(index)?.let { child -> find(child)?.let { return it } }
                    }
                    return null
                }
                var node = requireNotNull(find(ui.rootInActiveWindow))
                while (!node.isClickable) node = requireNotNull(node.parent)
                assertTrue(node.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                instrumentation.waitForIdleSync()
                assertTrue(instrumentation.checkMonitorHit(monitor, 1))
            }
        } finally {
            instrumentation.removeMonitor(monitor)
            if (previous == null) prefs.edit().remove("wifiPermissionRequested").commit()
            else prefs.edit().putBoolean("wifiPermissionRequested", previous).commit()
        }
    }
}
