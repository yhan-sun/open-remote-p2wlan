// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package org.openremote.native_plugin

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.net.Inet4Address
import java.net.NetworkInterface

/**
 * Enumerates active Android network interfaces via ConnectivityManager Binder
 * IPC (zero AF_NETLINK sockets), with a best-effort NetworkInterface merge for
 * loopback / hotspot interfaces when allowed by SELinux.
 */
internal object AndroidNetworkInterfaces {
    @Volatile
    private var appContext: Context? = null

    fun init(context: Context) {
        appContext = context.applicationContext
    }

    private class Entry(
        val name: String,
        var index: Int = 0,
        var mtu: Int = 0,
        var up: Boolean = false,
        var broadcast: Boolean = false,
        var loopback: Boolean = false,
        var pointToPoint: Boolean = false,
        var multicast: Boolean = false,
        var hardwareAddr: String = "",
        val addrs: LinkedHashSet<String> = LinkedHashSet(),
    )

    fun collectJson(context: Context? = appContext): String = try {
        val entries = LinkedHashMap<String, Entry>()
        collectFromConnectivityManager(context ?: appContext, entries)
        collectFromJavaNetworkInterfaces(entries)

        val array = JSONArray()
        for (entry in entries.values) {
            if (entry.addrs.isEmpty()) continue
            val obj = JSONObject()
            obj.put("name", entry.name)
            obj.put("index", entry.index)
            obj.put("mtu", entry.mtu)
            obj.put("up", entry.up)
            if (entry.broadcast) obj.put("broadcast", true)
            if (entry.loopback) obj.put("loopback", true)
            if (entry.pointToPoint) obj.put("pointToPoint", true)
            if (entry.multicast) obj.put("multicast", true)
            if (entry.hardwareAddr.isNotEmpty()) obj.put("hardwareAddr", entry.hardwareAddr)
            val addrs = JSONArray()
            for (addr in entry.addrs) {
                addrs.put(addr)
            }
            obj.put("addrs", addrs)
            array.put(obj)
        }
        array.toString()
    } catch (_: Throwable) {
        "[]"
    }

    private fun collectFromConnectivityManager(
        context: Context?,
        entries: LinkedHashMap<String, Entry>,
    ) {
        if (context == null) return
        val cm = runCatching {
            context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        }.getOrNull() ?: return

        val networks = LinkedHashSet<Network>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            runCatching { cm.activeNetwork }.getOrNull()?.let { networks.add(it) }
        }
        @Suppress("DEPRECATION")
        runCatching { cm.allNetworks }.getOrNull()?.forEach { networks.add(it) }

        for (network in networks) {
            val lp = runCatching { cm.getLinkProperties(network) }.getOrNull() ?: continue
            val caps = runCatching { cm.getNetworkCapabilities(network) }.getOrNull()
            addLinkProperties(lp, caps, entries)
        }
    }

    private fun addLinkProperties(
        lp: LinkProperties,
        caps: NetworkCapabilities?,
        entries: LinkedHashMap<String, Entry>,
    ) {
        val name = lp.interfaceName?.trim().orEmpty()
        if (name.isNotEmpty()) {
            val entry = entries.getOrPut(name) { Entry(name = name) }
            entry.up = true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val mtu = runCatching { lp.mtu }.getOrDefault(0)
                if (mtu > 0) entry.mtu = mtu
            }

            val isLoopback = name == "lo" || name.startsWith("lo:")
            val isVpn = caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            val isCellular = caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
            val isP2P = isVpn || isCellular || isPointToPointName(name)

            if (isLoopback) entry.loopback = true
            if (isP2P) entry.pointToPoint = true
            if (!isLoopback && !isP2P) {
                entry.broadcast = true
                entry.multicast = true
            }

            val linkAddresses = runCatching { lp.linkAddresses }.getOrNull().orEmpty()
            for (la in linkAddresses) {
                val addr = la.address ?: continue
                val host = stripZone(addr.hostAddress) ?: continue
                val prefix = la.prefixLength.takeIf { it > 0 }
                    ?: if (addr is Inet4Address) 32 else 128
                entry.addrs.add("$host/$prefix")
            }
        }
    }

    private fun collectFromJavaNetworkInterfaces(entries: LinkedHashMap<String, Entry>) {
        try {
            val all = NetworkInterface.getNetworkInterfaces() ?: return
            while (all.hasMoreElements()) {
                val ni = all.nextElement() ?: continue
                val up = runCatching { ni.isUp }.getOrDefault(false)
                if (!up) continue
                val name = ni.name?.trim().orEmpty()
                if (name.isEmpty()) continue

                val ifAddrs = runCatching { ni.interfaceAddresses }.getOrNull().orEmpty()
                val collected = ArrayList<String>(ifAddrs.size)
                for (ia in ifAddrs) {
                    val addr = ia.address ?: continue
                    val host = stripZone(addr.hostAddress) ?: continue
                    val prefix = ia.networkPrefixLength.toInt().takeIf { it > 0 }
                        ?: if (addr is Inet4Address) 32 else 128
                    collected.add("$host/$prefix")
                }
                if (collected.isEmpty() && !entries.containsKey(name)) continue

                val entry = entries.getOrPut(name) { Entry(name = name) }
                entry.up = true
                val index = runCatching { ni.index }.getOrDefault(0)
                if (index > 0) entry.index = index
                val mtu = runCatching { ni.mtu }.getOrDefault(0)
                if (mtu > 0) entry.mtu = mtu

                val loopback = runCatching { ni.isLoopback }.getOrDefault(false)
                val p2p = runCatching { ni.isPointToPoint }.getOrDefault(false)
                val multicast = runCatching { ni.supportsMulticast() }.getOrDefault(false)
                if (loopback) entry.loopback = true
                if (p2p) entry.pointToPoint = true
                if (multicast) entry.multicast = true
                if (!loopback && !p2p) entry.broadcast = true

                if (entry.hardwareAddr.isEmpty()) {
                    val hw = runCatching { ni.hardwareAddress }.getOrNull()
                    if (hw != null && hw.size == 6) {
                        entry.hardwareAddr = hw.joinToString(":") { b ->
                            String.format(java.util.Locale.US, "%02x", b.toInt() and 0xff)
                        }
                    }
                }
                entry.addrs.addAll(collected)
            }
        } catch (_: Throwable) {
            // HarmonyOS / strict SELinux policies may deny getifaddrs()/AF_NETLINK.
            // ConnectivityManager results collected above remain intact.
        }
    }

    private fun isPointToPointName(name: String): Boolean =
        name.startsWith("tun") ||
            name.startsWith("ppp") ||
            name.startsWith("rmnet") ||
            name.startsWith("ccmni") ||
            name.startsWith("v4-")

    private fun stripZone(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val pct = raw.indexOf('%')
        val clean = (if (pct >= 0) raw.substring(0, pct) else raw).trim()
        return clean.takeIf { it.isNotEmpty() }
    }
}
