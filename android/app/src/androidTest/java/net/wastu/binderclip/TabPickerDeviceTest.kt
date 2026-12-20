package net.wastu.binderclip

import android.app.Instrumentation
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
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                Thread.sleep(2200)
                fun capture(name: String) {
                    check(ui.rootInActiveWindow?.packageName == app.packageName)
                    File(app.filesDir, name).outputStream().use {
                        check(ui.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it))
                    }
                }
                capture("debug-home.png")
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
        }
    }
}
