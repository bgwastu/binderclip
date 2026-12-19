package net.wastu.binderclip

import android.content.Context
import android.content.Intent
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File

/** Consume an ephemeral debug invite without exposing the URL in shell arguments. */
class DebugPairDeviceTest {
    @Test fun pairOverNetwork() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("debugPair") == "true")
        val context = ApplicationProvider.getApplicationContext<Context>()
        check(AppProfile.current.isDebug && context.packageName == "net.wastu.binderclip.debug")
        val source = File(context.filesDir, "device-test-invite")
        val invite = try { source.readText().trim() } finally { source.delete() }
        check(invite.startsWith("binderclip-debug://pair") && SyncProtocol.parsePairingUrl(invite) != null)
        check(DeviceStore(context).peer == null)
        ActivityScenario.launch(MainActivity::class.java).use {
            context.startForegroundService(Intent(context, BinderClipService::class.java)
                .setAction(BinderClipService.ACTION_PAIR).putExtra(BinderClipService.EXTRA_URI, invite))
            repeat(150) {
                if (AppRuntime.state.value.peer?.connected == true) return@use
                Thread.sleep(200)
            }
            assertTrue("Debug connection did not authenticate", AppRuntime.state.value.peer?.connected == true)
        }
    }
}
