package com.financetracker.finance_tracker_app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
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
    private val GENERIC_PERMISSION_CODE = 102
    private var pendingResult: MethodChannel.Result? = null

    // A runtime-permission request started by the onboarding flow: (manifest permission, reply channel)
    private var pendingPermission: Pair<String, MethodChannel.Result>? = null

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

                // ---- onboarding: permission status / request / settings shortcuts ----
                "permissionStatus" -> {
                    val name = call.argument<String>("name")
                    if (name == "battery") {
                        result.success(if (isIgnoringBatteryOptimizations()) "granted" else "denied")
                    } else {
                        val permission = manifestPermission(name)
                        result.success(
                            if (permission == null || isGranted(permission)) "granted" else "denied"
                        )
                    }
                }
                "requestPermission" -> {
                    val permission = manifestPermission(call.argument<String>("name"))
                    when {
                        permission == null || isGranted(permission) -> result.success("granted")
                        pendingPermission != null -> result.error("BUSY", "Another permission request is in progress", null)
                        else -> {
                            pendingPermission = Pair(permission, result)
                            ActivityCompat.requestPermissions(this, arrayOf(permission), GENERIC_PERMISSION_CODE)
                        }
                    }
                }
                "openAppSettings" -> {
                    startActivity(
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                    result.success(true)
                }
                "requestIgnoreBatteryOptimizations" -> {
                    try {
                        startActivity(
                            Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                    } catch (e: Exception) {
                        // Some OEM builds do not ship the direct dialog: fall back to the list screen
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    }
                    result.success(true)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        when (requestCode) {
            SMS_PERMISSION_CODE -> {
                pendingResult?.success(granted)
                pendingResult = null
            }
            GENERIC_PERMISSION_CODE -> {
                val pending = pendingPermission ?: return
                pendingPermission = null
                val status = when {
                    granted -> "granted"
                    // No rationale after a refusal means Android will not show the dialog again:
                    // either "don't ask again", or the permission is restricted for sideloaded apps.
                    // Either way the only way forward is App Info settings.
                    !ActivityCompat.shouldShowRequestPermissionRationale(this, pending.first) -> "blocked"
                    else -> "denied"
                }
                pending.second.success(status)
            }
        }
    }

    private fun isGranted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

    /** Maps the names used by Dart to manifest permissions; null means "not needed on this Android version". */
    private fun manifestPermission(name: String?): String? = when (name) {
        "sms" -> Manifest.permission.READ_SMS
        "post_notifications" -> if (Build.VERSION.SDK_INT >= 33) Manifest.permission.POST_NOTIFICATIONS else null
        else -> null
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        val pm = getSystemService(POWER_SERVICE) as PowerManager
        return pm.isIgnoringBatteryOptimizations(packageName)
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
