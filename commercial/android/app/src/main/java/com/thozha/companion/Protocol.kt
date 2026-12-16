package com.thozha.companion

import android.content.Context
import android.util.Base64
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Client side of the Thozha shared-core companion protocol (see core-rs/src/companion.rs). */
class Protocol(ctx: Context) {
    private val prefs = ctx.getSharedPreferences("thozha", Context.MODE_PRIVATE)
    private val rng = SecureRandom()

    val paired get() = prefs.contains("device")
    val deviceName get() = prefs.getString("host", "") ?: ""

    private fun seal(key: ByteArray, plain: ByteArray): String {
        val n = ByteArray(12).also(rng::nextBytes)
        val c = Cipher.getInstance("ChaCha20-Poly1305")
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(n))
        return Base64.encodeToString(n + c.doFinal(plain), Base64.NO_WRAP)
    }
    private fun open(key: ByteArray, blob: String): ByteArray {
        val raw = Base64.decode(blob, Base64.NO_WRAP)
        val c = Cipher.getInstance("ChaCha20-Poly1305")
        c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(raw.copyOfRange(0, 12)))
        return c.doFinal(raw, 12, raw.size - 12)
    }
    private fun post(host: String, port: Int, path: String, body: JSONObject): JSONObject {
        val c = URL("http://$host:$port$path").openConnection() as HttpURLConnection
        c.connectTimeout = 4000; c.readTimeout = 6000; c.requestMethod = "POST"; c.doOutput = true
        c.setRequestProperty("Content-Type", "application/json")
        c.outputStream.use { it.write(body.toString().toByteArray()) }
        val s = (if (c.responseCode < 400) c.inputStream else c.errorStream).bufferedReader().readText()
        return JSONObject(s)
    }

    /** Pairs using the QR payload. Throws on expired/used invites. */
    fun pair(qr: String, deviceLabel: String) {
        val q = JSONObject(qr)
        require(q.optString("t") == "thozha-pair") { "Not a Thozha pairing code" }
        require(q.getLong("e") > System.currentTimeMillis() - 60_000) { "Pairing code expired — show a new QR on the computer" }
        val k = MessageDigest.getInstance("SHA-256").digest(Base64.decode(q.getString("s"), Base64.NO_WRAP))
        val devKey = ByteArray(32).also(rng::nextBytes)
        val payload = JSONObject().put("name", deviceLabel).put("key", Base64.encodeToString(devKey, Base64.NO_WRAP))
        val host = q.getString("h"); val port = q.getInt("p")
        val r = post(host, port, "/pair", JSONObject().put("i", q.getString("i")).put("c", seal(k, payload.toString().toByteArray())))
        if (!r.has("c")) throw IllegalStateException(r.optString("error", "pairing refused"))
        val id = JSONObject(String(open(k, r.getString("c")))).getString("deviceId")
        prefs.edit().putString("device", id).putString("key", Base64.encodeToString(devKey, Base64.NO_WRAP))
            .putString("host", host).putInt("port", port).putLong("ctr", 0).apply()
    }

    fun unpair() = prefs.edit().clear().apply()

    @Synchronized fun rpc(op: String, extra: JSONObject.() -> Unit = {}): JSONObject {
        val key = Base64.decode(prefs.getString("key", "")!!, Base64.NO_WRAP)
        val ctr = prefs.getLong("ctr", 0) + 1
        prefs.edit().putLong("ctr", ctr).apply()
        val msg = JSONObject().put("op", op).put("ts", System.currentTimeMillis()).put("ctr", ctr).apply(extra)
        val r = post(prefs.getString("host", "")!!, prefs.getInt("port", 0), "/rpc",
            JSONObject().put("d", prefs.getString("device", "")).put("c", seal(key, msg.toString().toByteArray())))
        if (!r.has("c")) throw IllegalStateException(r.optString("error", "rejected"))
        return JSONObject(String(open(key, r.getString("c"))))
    }
}
