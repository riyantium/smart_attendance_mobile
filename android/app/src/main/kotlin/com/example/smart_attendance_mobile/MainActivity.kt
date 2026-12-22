package com.example.smart_attendance_mobile

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import android.app.Activity
import android.content.Intent

class MainActivity : FlutterActivity() {
    private var pending: Result? = null
    private var report: ByteArray? = null
    private val requestCode = 7401

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smart_attendance/documents")
            .setMethodCallHandler { call, result ->
                if (call.method != "saveReport") {
                    result.notImplemented()
                } else if (pending != null) {
                    result.error("BUSY", "A document picker is already open", null)
                } else {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                    if (bytes == null || name == null || !Regex("attendance-[a-z]+\\.(xlsx|csv)").matches(name)) {
                        result.error("INVALID", "Invalid report", null)
                    } else {
                        pending = result
                        report = bytes
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = if (name.endsWith(".csv")) "text/csv" else
                                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                            putExtra(Intent.EXTRA_TITLE, name)
                        }
                        try {
                            startActivityForResult(intent, requestCode)
                        } catch (e: Exception) {
                            pending = null
                            report = null
                            result.error("PICKER", "Document picker unavailable", null)
                        }
                    }
                }
            }
    }

    @Deprecated("Android document picker result")
    override fun onActivityResult(request: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(request, resultCode, data)
        if (request != requestCode) return
        val callback = pending
        val bytes = report
        pending = null
        report = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || bytes == null) {
            callback?.success(null)
            return
        }
        try {
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: throw IllegalStateException("Cannot write document")
            callback?.success(null)
            AlertDialogShare(uri)
        } catch (e: Exception) {
            callback?.error("WRITE", "Could not save report", null)
        }
    }

    private fun AlertDialogShare(uri: android.net.Uri) {
        android.app.AlertDialog.Builder(this)
            .setMessage("Report saved. Share it now?")
            .setNegativeButton("Done", null)
            .setPositiveButton("Share") { _, _ ->
                val share = Intent(Intent.ACTION_SEND).apply {
                    type = contentResolver.getType(uri) ?: "application/octet-stream"
                    putExtra(Intent.EXTRA_STREAM, uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                startActivity(Intent.createChooser(share, "Share report"))
            }.show()
    }
}
