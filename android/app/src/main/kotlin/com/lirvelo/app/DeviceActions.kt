package com.lirvelo.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class DeviceActions(private val activity: Activity) {

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "openAppSettings" -> {
                activity.startActivity(
                    Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:${activity.packageName}")
                    )
                )
                result.success(null)
            }
            "getDeviceDiagnostics" -> {
                val manufacturer = Build.MANUFACTURER?.trim().orEmpty()
                val model = Build.MODEL?.trim().orEmpty()
                val deviceModel = if (model.startsWith(manufacturer, ignoreCase = true)) {
                    model
                } else {
                    "$manufacturer $model".trim()
                }
                result.success(
                    mapOf(
                        "androidVersion" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
                        "deviceModel" to deviceModel
                    )
                )
            }
            "openExternalUrl" -> {
                val rawUrl = call.argument<String>("url")
                if (!isAllowedExternalUrl(rawUrl)) {
                    result.error("invalid_url", "URL is not in Lirvelo's HTTPS allowlist", null)
                } else {
                    try {
                        val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse(rawUrl)).apply {
                            addCategory(Intent.CATEGORY_BROWSABLE)
                        }
                        activity.startActivity(viewIntent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("open_url_failed", e.message, null)
                    }
                }
            }
            else -> return false
        }
        return true
    }

    /**
     * Restricts external browser launches strictly to Lirvelo's HTTPS GitHub repository
     * and optional developer support links.
     */
    private fun isAllowedExternalUrl(rawUrl: String?): Boolean {
        if (rawUrl.isNullOrBlank() || rawUrl.length > 4096) return false
        if (rawUrl.any { it == '\u0000' || it == '\r' || it == '\n' }) return false
        val uri = try {
            Uri.parse(rawUrl)
        } catch (_: Exception) {
            return false
        }
        val scheme = uri.scheme?.lowercase() ?: return false
        val host = uri.host?.lowercase() ?: return false
        val path = uri.path ?: return false
        if (scheme != "https" || !uri.userInfo.isNullOrEmpty() || path.contains("..")) return false
        return when (host) {
            "github.com" ->
                path == "/BoynuzluKitsune/Lirvelo" ||
                    path == "/BoynuzluKitsune/Lirvelo/" ||
                    path.startsWith("/BoynuzluKitsune/Lirvelo/") ||
                    path == "/sponsors/BoynuzluKitsune" ||
                    path == "/sponsors/BoynuzluKitsune/"
            "buymeacoffee.com" ->
                path == "/kitsunerei" || path == "/kitsunerei/"
            else -> false
        }
    }
}
