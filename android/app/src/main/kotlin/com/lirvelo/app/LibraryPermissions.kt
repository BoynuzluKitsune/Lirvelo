package com.lirvelo.app

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class LibraryPermissions(private val activity: Activity) {
    private val audioRequestCode = 7301
    private val notifRequestCode = 7302
    private var pendingAudioResult: MethodChannel.Result? = null
    private var pendingNotifResult: MethodChannel.Result? = null

    val audioPermission: String
        get() = if (Build.VERSION.SDK_INT >= 33) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "permissionStatus" -> result.success(permissionStatus())
            "requestAudioPermission" -> requestAudioPermission(result)
            "notificationPermissionStatus" -> result.success(notificationPermissionStatus())
            "requestNotificationPermission" -> requestNotificationPermission(result)
            else -> return false
        }
        return true
    }

    fun clear() {
        MainActivityChannelOwnership.failAndClearPendingResult(pendingAudioResult) {
            pendingAudioResult = null
        }
        MainActivityChannelOwnership.failAndClearPendingResult(pendingNotifResult) {
            pendingNotifResult = null
        }
    }

    private fun permissionStatus(): String {
        if (ContextCompat.checkSelfPermission(activity, audioPermission) == PackageManager.PERMISSION_GRANTED) return "granted"
        val requested = activity.getPreferences(Activity.MODE_PRIVATE).getBoolean("audio_permission_requested", false)
        return if (requested && !activity.shouldShowRequestPermissionRationale(audioPermission)) "permanentlyDenied" else "denied"
    }

    private fun notificationPermissionStatus(): String {
        if (Build.VERSION.SDK_INT < 33) return "granted"
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return "granted"
        val requested = activity.getPreferences(Activity.MODE_PRIVATE).getBoolean("notif_permission_requested", false)
        return if (requested && !activity.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)) "permanentlyDenied" else "denied"
    }

    private fun requestAudioPermission(result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(activity, audioPermission) == PackageManager.PERMISSION_GRANTED) {
            result.success("granted")
            return
        }
        if (pendingAudioResult != null) {
            result.error("permission_busy", "Audio permission request already in progress", null)
            return
        }
        pendingAudioResult = result
        activity.getPreferences(Activity.MODE_PRIVATE).edit().putBoolean("audio_permission_requested", true).apply()
        activity.requestPermissions(arrayOf(audioPermission), audioRequestCode)
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            result.success("granted")
            return
        }
        if (pendingNotifResult != null) {
            result.error("permission_busy", "Notification permission request already in progress", null)
            return
        }
        pendingNotifResult = result
        activity.getPreferences(Activity.MODE_PRIVATE).edit().putBoolean("notif_permission_requested", true).apply()
        activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), notifRequestCode)
    }

    fun onResult(requestCode: Int) {
        if (requestCode == audioRequestCode) {
            pendingAudioResult?.success(permissionStatus())
            pendingAudioResult = null
        } else if (requestCode == notifRequestCode) {
            pendingNotifResult?.success(notificationPermissionStatus())
            pendingNotifResult = null
        }
    }
}
