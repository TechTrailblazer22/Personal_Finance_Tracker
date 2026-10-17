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
                    val sinceMs = when (val s = call.argument<Any>("since_ms")) {
                        is Number -> s.toLong()
                        is String -> s.toLongOrNull() ?: 0L
                        else -> 0L
                    }
                    val maxCount = call.argument<Int>("limit") ?: 10000
                    try {
                        val messages = readSmsMessages(sinceMs, maxCount)
                        result.success(messages)
                    } catch (e: Exception) {
                        result.error("QUERY_ERROR", e.localizedMessage, null)
                    }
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

    private fun readSmsMessages(sinceMs: Long, limit: Int): List<Map<String, Any>> {
        val list = mutableListOf<Map<String, Any>>()
        val uri = Telephony.Sms.Inbox.CONTENT_URI
        val projection = arrayOf(
            Telephony.Sms._ID,
            Telephony.Sms.THREAD_ID,
            Telephony.Sms.ADDRESS,
            Telephony.Sms.BODY,
            Telephony.Sms.DATE
        )

        // Pass null selection to ensure 100% compatibility across all Android OEM skins (OneUI, MIUI, ColorOS)
        val cursor = contentResolver.query(
            uri,
            projection,
            null,
            null,
            "${Telephony.Sms.DATE} DESC"
        )
        cursor?.use {
            val idIdx = it.getColumnIndex(Telephony.Sms._ID)
            val threadIdx = it.getColumnIndex(Telephony.Sms.THREAD_ID)
            val addressIdx = it.getColumnIndex(Telephony.Sms.ADDRESS)
            val bodyIdx = it.getColumnIndex(Telephony.Sms.BODY)
            val dateIdx = it.getColumnIndex(Telephony.Sms.DATE)

            while (it.moveToNext() && list.size < limit) {
                val date = if (dateIdx != -1) it.getLong(dateIdx) else System.currentTimeMillis()
                // Stop scanning when messages are older than the requested time window
                if (sinceMs > 0L && date < sinceMs) {
                    break
                }

                val id = if (idIdx != -1) it.getLong(idIdx) else 0L
                val threadId = if (threadIdx != -1) it.getLong(threadIdx) else 0L
                val address = if (addressIdx != -1) it.getString(addressIdx) ?: "" else ""
                val body = if (bodyIdx != -1) it.getString(bodyIdx) ?: "" else ""

                list.add(mapOf(
                    "sms_id" to id,
                    "thread_id" to threadId,
                    "sender" to address,
                    "body" to body,
                    "date" to date
                ))
            }
        }
        return list
    }
}
