package com.kagi.kagi

import android.content.Context
import java.io.File

// Tor を遮断している回線でもつながるよう、Snowflake（Tor Browser と同じブリッジ）を使う。
// IPtProxy が端末の中に小さな入り口（SOCKS）を開き、Tor はそこを通って中継点へつなぐ。
// 記録は残さない（ログを書かない）
object KagiBridges {
    // Tor Browser の組み込みブリッジ（tor-browser-build の pt_config.json と同じ）
    private const val BROKER = "https://1098762253.rsc.cdn77.org/"
    private const val FRONTS = "app.datapacket.com,www.datapacket.com"
    private const val ICE = "stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,stun:stun.voipgate.com:3478," +
        "stun:stun.mixvoip.com:3478,stun:stun.telnyx.com:3478,stun:stun.hot-chilli.net:3478," +
        "stun:stun.fitauto.ru:3478,stun:stun.m-online.net:3478"
    private val BRIDGES = listOf(
        "snowflake 192.0.2.3:80 2B280B23E1107BB62ABFC40DDCC8824814F80A72",
        "snowflake 192.0.2.4:80 8838024498816A039FCBBAB14E6F40A0843051FA",
    ).map { line ->
        val fp = line.split(" ")[2]
        "$line fingerprint=$fp url=$BROKER fronts=$FRONTS ice=$ICE utls-imitate=hellorandomizedalpn"
    }

    private var controller: IPtProxy.Controller? = null
    private var port = 0

    /** Snowflake の入り口を開いて、Tor に渡す設定（SETCONF の "キー 値" の並び）を返す */
    @Synchronized
    fun torConf(context: Context): List<String> {
        if (port <= 0) {
            val dir = File(context.noBackupFilesDir, "pt").apply { mkdirs() }
            val c = controller ?: IPtProxy.Controller(dir.absolutePath, false, false, "ERROR", null).also {
                it.snowflakeBrokerUrl = BROKER
                it.snowflakeFrontDomains = FRONTS
                it.snowflakeIceServers = ICE
                it.snowflakeMaxPeers = 1
                controller = it
            }
            c.start("snowflake", "")
            port = c.port("snowflake").toInt()
        }
        return listOf(
            "UseBridges 1",
            "ClientTransportPlugin snowflake socks5 127.0.0.1:$port",
        ) + BRIDGES.map { "Bridge $it" }
    }
}
