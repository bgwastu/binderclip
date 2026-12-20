package net.wastu.binderclip

import org.junit.Assert.*
import org.junit.Test

class PeerStatusTest {
    @Test fun wifiNameRoundTrip() {
        val status = PeerStatus("wifi", 42, false, false, "Cafe, 家")
        assertEquals("wifi,42,0,0,Q2FmZSwg5a62", status.encode())
        assertEquals(status, PeerStatus.parse(status.encode()))
        assertNull(PeerStatus.parse("wifi,42,0,0,QQo="))
        assertNull(PeerStatus.parse("cell,42,0,0,QQ=="))
        assertEquals("wifi,42,0,0", status.copy(ssid = "<unknown ssid>").encode())
        assertEquals("wifi,42,0,0", status.copy(ssid = "a".repeat(33)).encode())
    }

    @Test fun statusRoundTripsAndRejectsInvalidFlags() {
        val phone = PeerStatus("cell", 51, true, true)
        assertEquals("cell,51,1,1", phone.encode())
        assertEquals(phone, PeerStatus.parse(phone.encode()))
        assertNull(PeerStatus.parse("wifi,101,0,1"))
        assertNull(PeerStatus.parse("wifi,33,0,yes"))
        assertNull(PeerStatus.parse("other,80,0,0"))
    }
}
