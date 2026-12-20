package net.wastu.binderclip

import android.Manifest
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import java.util.Base64
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager

/** Status stays in memory and travels only over the authenticated link. */
data class PeerStatus(val network: String, val battery: Int, val charging: Boolean, val hotspot: Boolean, val ssid: String? = null) {
    fun encode(): String {
        val status = listOf(network, battery, if (charging) 1 else 0, if (hotspot) 1 else 0).joinToString(",")
        val name = ssid?.takeIf { network == "wifi" && validName(it) } ?: return status
        return status + "," + Base64.getEncoder().encodeToString(name.toByteArray())
    }

    companion object {
        private fun validName(name: String) = name.isNotBlank() && name.toByteArray().size <= 32 &&
            !name.equals("<unknown ssid>", true) && name.none {
                it.isISOControl() || Character.getType(it) == Character.FORMAT.toInt() || it == '\u2028' || it == '\u2029'
            }

        @Suppress("DEPRECATION")
        private fun wifiName(context: Context): String? {
            if (context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) return null
            // Read the physical interface even when the default network is a VPN.
            val raw = runCatching {
                context.applicationContext.getSystemService(WifiManager::class.java)?.connectionInfo?.ssid
            }.getOrNull() ?: return null
            if (!raw.startsWith('"') || !raw.endsWith('"')) return null
            return raw.removeSurrounding("\"").takeIf(::validName)
        }

        fun parse(value: String): PeerStatus? {
            if (value.length > 64) return null
            val fields = value.split(',')
            if (fields.size !in 4..5 || fields[0] !in setOf("wifi", "cell", "wired", "offline", "online", "unknown")) return null
            val pct = fields[1].toIntOrNull()?.takeIf { it in -1..100 } ?: return null
            if (fields.subList(2, 4).any { it != "0" && it != "1" }) return null
            val name = fields.getOrNull(4)?.let {
                if (fields[0] != "wifi") return null
                runCatching { Base64.getDecoder().decode(it).decodeToString(throwOnInvalidSequence = true) }
                    .getOrNull()?.takeIf(::validName) ?: return null
            }
            return PeerStatus(fields[0], pct, fields[2] == "1", fields[3] == "1", name)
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
            return PeerStatus(network, percent, power.isCharging, hotspot, if (network == "wifi") wifiName(context) else null)
        }
    }
}
