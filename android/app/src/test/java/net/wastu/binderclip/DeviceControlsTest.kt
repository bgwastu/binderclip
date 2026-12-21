package net.wastu.binderclip

import org.junit.Assert.*
import org.junit.Test

class DeviceControlsTest {
    @Test fun onlyCurrentUnlockedReplyAllowsOneLock() {
        val lock = LockControl()
        assertNull(lock.begin(true, 0))
        val old = lock.begin(false, 0)
        val query = lock.begin(false, 1)
        assertFalse(lock.receive("$old,unlocked", 2))
        assertFalse(lock.receive("$query,unlocked,extra", 2))
        assertTrue(lock.receive("$query,unlocked", 3))
        val request = lock.begin(true, 4)
        assertNotNull(request)
        assertNull(lock.begin(true, 5))
        assertNull(lock.begin(false, 5))
        assertFalse(lock.receive("$request,unlocked", 6))
        assertTrue(lock.receive("$request,locked", 7))
        assertEquals(MacLockState.LOCKED, lock.state)
        assertNull(lock.begin(true, 8))
    }

    @Test fun periodicQueryPreservesFreshStateButManualTransitionInvalidatesIt() {
        val lock = LockControl()
        assertTrue(lock.receive("${lock.begin(false, 0)},unlocked", 1))
        val periodic = lock.begin(false, 20_000, periodic = true)
        assertEquals(MacLockState.UNLOCKED, lock.state)
        val change = lock.begin(false, 20_001)
        assertEquals(MacLockState.UNKNOWN, lock.state)
        assertFalse(lock.receive("$periodic,unlocked", 20_002))
        assertTrue(lock.receive("$change,locked", 20_003))
        assertEquals(MacLockState.LOCKED, lock.state)
    }

    @Test fun disconnectExpiryAndDenialDisableLock() {
        val lock = LockControl()
        val stale = lock.begin(false, 0)
        lock.reset()
        assertFalse(lock.receive("$stale,unlocked", 1))
        for (state in listOf("denied", "unknown", "failed", "locked")) {
            assertTrue(lock.receive("${lock.begin(false, 1)},$state", 2))
            assertNull(lock.begin(true, 3))
        }
        assertTrue(lock.receive("${lock.begin(false, 4)},unlocked", 5))
        assertNull(lock.begin(true, 30005))
    }

    @Test fun repeatedAndReorderedCommandsCannotRestartOrStopAnotherRing() {
        val ring = RingRequests()
        val first = "a".repeat(32)
        val second = "b".repeat(32)
        assertFalse(ring.start("bad", 0))
        assertFalse(ring.stop(first))
        assertFalse(ring.start(first, 0))
        assertTrue(ring.start(second, 0))
        assertFalse(ring.start(second, 10_000))
        assertFalse(ring.stop(first))
        assertEquals(second, ring.active)
        assertTrue(ring.stop(second))
        assertFalse(ring.start(second, 20_000))
        assertNull(ring.active)
    }
}
