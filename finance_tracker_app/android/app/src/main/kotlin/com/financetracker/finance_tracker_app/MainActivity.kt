package com.financetracker.finance_tracker_app

import android.Manifest
import android.content.pm.PackageManager
import android.provider.Telephony
import androidx.annotation.NonNull
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL = "finance_tracker/sms_channel"
    private val SMS_PERMISSION_CODE = 101
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasSmsPermission" -> {
                    val granted = ContextCompat.checkSelfPermission(this, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED
                    result.success(granted)
                }
                "requestSmsPermission" -> {
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED) {
                        result.success(true)
                    } else {
                        pendingResult = result
                        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.READ_SMS), SMS_PERMISSION_CODE)
                    }
                }
                "getSmsMessages" -> {
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_SMS) != PackageManager.PERMISSION_GRANTED) {
                        result.error("PERMISSION_DENIED", "SMS read permission not granted", null)
                        return@setMethodCallHandler
                    }
                    // Dart sends small ints as Integer and epoch-ms values as Long
                    val sinceMs = (call.argument<Any>("since_ms") as? Number)?.toLong() ?: 0L
                    val untilMs = (call.argument<Any>("until_ms") as? Number)?.toLong() ?: 0L
                    val maxCount = (call.argument<Any>("limit") as? Number)?.toInt() ?: MAX_SMS_SAFETY_CAP

                    // A long window can mean tens of thousands of rows: keep it off the UI thread
                    Thread {
                        try {
                            val messages = readSmsMessages(sinceMs, untilMs, maxCount)
                            runOnUiThread { result.success(messages) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("QUERY_ERROR", e.localizedMessage, null) }
                        }
                    }.start()
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == SMS_PERMISSION_CODE) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingResult?.success(granted)
            pendingResult = null
        }
    }

    /**
     * Reads inbox messages delivered in [sinceMs, untilMs). A bound of 0 means "unbounded".
     *
     * The window is applied in code rather than in the SQL selection: passing a null selection is
     * the one query shape every OEM provider (OneUI, MIUI, ColorOS) accepts. Rows are newest-first,
     * so the date column is read before the body and out-of-window rows are skipped cheaply.
     */
    private fun readSmsMessages(sinceMs: Long, untilMs: Long, limit: Int): List<Map<String, Any>> {
        val list = mutableListOf<Map<String, Any>>()
        val uri = Telephony.Sms.Inbox.CONTENT_URI
        val projection = arrayOf(
            Telephony.Sms.ADDRESS,
            Telephony.Sms.BODY,
            Telephony.Sms.DATE
        )
        val cursor = contentResolver.query(
            uri,
            projection,
            null,
            null,
            "${Telephony.Sms.DATE} DESC"
        )
        cursor?.use {
            val addressIdx = it.getColumnIndex(Telephony.Sms.ADDRESS)
            val bodyIdx = it.getColumnIndex(Telephony.Sms.BODY)
            val dateIdx = it.getColumnIndex(Telephony.Sms.DATE)

            while (it.moveToNext() && list.size < limit) {
                val date = if (dateIdx != -1) it.getLong(dateIdx) else System.currentTimeMillis()
                if (untilMs > 0L && date >= untilMs) continue
                if (sinceMs > 0L && date < sinceMs) continue

                val address = if (addressIdx != -1) it.getString(addressIdx) ?: "" else ""
                val body = if (bodyIdx != -1) it.getString(bodyIdx) ?: "" else ""

                list.add(mapOf(
                    "sender" to address,
                    "body" to body,
                    "date" to date
                ))
            }
        }
        return list
    }

    companion object {
        // Upper bound on a single import so a pathological inbox cannot exhaust memory
        private const val MAX_SMS_SAFETY_CAP = 50000
    }
}
