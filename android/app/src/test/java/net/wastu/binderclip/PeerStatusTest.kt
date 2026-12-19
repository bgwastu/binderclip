package net.wastu.binderclip

import org.junit.Assert.*
import org.junit.Test

class PeerStatusTest {
    @Test fun statusRoundTripsAndRejectsInvalidFlags() {
        val phone = PeerStatus("cell", 51, true, true)
        assertEquals("cell,51,1,1", phone.encode())
        assertEquals(phone, PeerStatus.parse(phone.encode()))
        assertNull(PeerStatus.parse("wifi,101,0,1"))
        assertNull(PeerStatus.parse("wifi,33,0,yes"))
        assertNull(PeerStatus.parse("other,80,0,0"))
    }
}
