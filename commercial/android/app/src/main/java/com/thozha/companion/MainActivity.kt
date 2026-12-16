package com.thozha.companion

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Notification
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.widget.*
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import kotlin.concurrent.thread

/** Pair, approve/reject consequential actions, watch live tasks and cancel them. */
class MainActivity : Activity() {
    private lateinit var proto: Protocol
    private lateinit var root: LinearLayout
    private val ui = Handler(Looper.getMainLooper())
    @Volatile private var polling = false
    private val notified = HashSet<String>()

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        proto = Protocol(this)
        root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(40, 80, 40, 40) }
        setContentView(ScrollView(this).apply { addView(root) })
        if (android.os.Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 1)
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel("approvals", "Approvals", NotificationManager.IMPORTANCE_HIGH))
        render(emptyList(), emptyList(), null)
    }
    override fun onResume() { super.onResume(); polling = true; loop() }
    override fun onPause() { super.onPause(); polling = false }

    private fun text(s: String, size: Float = 16f) = TextView(this).apply { text = s; textSize = size; setPadding(0, 12, 0, 12) }
    private fun button(s: String, f: () -> Unit) = Button(this).apply { text = s; setOnClickListener { f() } }

    private fun render(approvals: List<org.json.JSONObject>, tasks: List<org.json.JSONObject>, err: String?) {
        root.removeAllViews()
        root.addView(text("Thozha Companion", 26f))
        if (!proto.paired) {
            root.addView(text("Open Thozha on your computer → Settings → Intelligence mode → Phone companion → Show pairing QR."))
            root.addView(button("Scan pairing QR") { scan() })
            val box = EditText(this).apply { hint = "…or paste pairing code" }
            root.addView(box); root.addView(button("Pair with pasted code") { pair(box.text.toString()) })
        } else {
            root.addView(text("Paired with ${proto.deviceName}", 14f))
            if (err != null) root.addView(text("Connection problem: $err", 14f))
            root.addView(text("Approvals", 20f))
            if (approvals.isEmpty()) root.addView(text("Nothing waiting.", 14f))
            for (a in approvals) {
                root.addView(text(a.optString("summary")))
                val row = LinearLayout(this).apply { gravity = Gravity.START }
                row.addView(button("Approve") { decide(a.getString("id"), true) }); row.addView(button("Reject") { decide(a.getString("id"), false) })
                root.addView(row)
            }
            root.addView(text("Tasks", 20f))
            if (tasks.isEmpty()) root.addView(text("No tasks.", 14f))
            for (t in tasks) {
                root.addView(text("${t.optString("title")}\n${t.optString("status")} ${t.optString("detail")}", 14f))
                val st = t.optString("status")
                if (st !in listOf("done", "failed", "cancelled", "unverified", "interrupted")) root.addView(button("Cancel task") { cancelTask(t.getString("id")) })
            }
            root.addView(button("Unpair this phone") { proto.unpair(); render(emptyList(), emptyList(), null) })
        }
    }

    private fun scan() {
        val opts = GmsBarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build()
        GmsBarcodeScanning.getClient(this, opts).startScan()
            .addOnSuccessListener { pair(it.rawValue ?: "") }
            .addOnFailureListener { toast("Scan failed: ${it.message}") }
    }
    private fun pair(code: String) = thread {
        try { proto.pair(code.trim(), android.os.Build.MODEL ?: "Android"); ui.post { render(emptyList(), emptyList(), null); loop() } }
        catch (e: Exception) { ui.post { toast("Pairing failed: ${e.message}") } }
    }
    private fun decide(id: String, ok: Boolean) = thread { try { proto.rpc("decide") { put("id", id); put("approve", ok) } } catch (e: Exception) { ui.post { toast(e.message ?: "failed") } } }
    private fun cancelTask(id: String) = thread { try { proto.rpc("cancel") { put("taskId", id) } } catch (e: Exception) { ui.post { toast(e.message ?: "failed") } } }
    private fun toast(s: String) = Toast.makeText(this, s, Toast.LENGTH_LONG).show()

    private fun loop() {
        if (!proto.paired) return
        thread {
            while (polling && proto.paired) {
                try {
                    val r = proto.rpc("poll")
                    val ap = r.getJSONArray("approvals").let { a -> List(a.length()) { a.getJSONObject(it) } }
                    val tk = r.getJSONArray("tasks").let { a -> List(a.length()) { a.getJSONObject(it) } }
                    ap.filter { notified.add(it.getString("id")) }.forEach { notify(it.optString("summary")) }
                    ui.post { render(ap, tk, null) }
                } catch (e: Exception) { ui.post { render(emptyList(), emptyList(), e.message) } }
                Thread.sleep(2000)
            }
        }
    }
    private fun notify(summary: String) {
        val n = Notification.Builder(this, "approvals").setSmallIcon(android.R.drawable.ic_dialog_alert).setContentTitle("Thozha needs approval").setContentText(summary).setAutoCancel(true).build()
        getSystemService(NotificationManager::class.java).notify(summary.hashCode(), n)
    }
}
