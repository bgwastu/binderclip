package net.wastu.binderclip

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager

/** Only coarse connection type and battery state cross the encrypted link. */
data class PeerStatus(val network: String, val battery: Int, val charging: Boolean, val hotspot: Boolean) {
    fun encode() = listOf(network, battery, if (charging) 1 else 0, if (hotspot) 1 else 0).joinToString(",")

    companion object {
        fun parse(value: String): PeerStatus? {
            if (value.length > 32) return null
            val fields = value.split(',')
            if (fields.size != 4 || fields[0] !in setOf("wifi", "cell", "wired", "offline", "online", "unknown")) return null
            val pct = fields[1].toIntOrNull()?.takeIf { it in -1..100 } ?: return null
            if (fields.drop(2).any { it != "0" && it != "1" }) return null
            return PeerStatus(fields[0], pct, fields[2] == "1", fields[3] == "1")
        }

        fun local(context: Context, hotspot: Boolean): PeerStatus {
            val manager = context.getSystemService(ConnectivityManager::class.java)
            val caps = manager.getNetworkCapabilities(manager.activeNetwork)
            val network = when {
                caps == null -> "offline"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cell"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wired"
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) -> "online"
                else -> "unknown"
            }
            val power = context.getSystemService(BatteryManager::class.java)
            val percent = power.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).takeIf { it in 0..100 } ?: -1
            return PeerStatus(network, percent, power.isCharging, hotspot)
        }
    }
}
