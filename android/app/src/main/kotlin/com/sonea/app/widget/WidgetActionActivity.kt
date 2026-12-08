package com.sonea.app.widget

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.Log
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngineCache

/**
 * Lightweight translucent trampolining Activity for home-screen widget taps.
 *
 * - Warm path: dispatches straight into AudioService / MediaSession (<30ms) and finishes.
 * - Cold path (process killed): satisfies Android 12-15 / Xiaomi HyperOS foreground
 *   start exemptions, persists PendingWidgetAction in SoneaWidgetStore, warms the
 *   shared AudioService FlutterEngine, wakes AudioService, and immediately finishes()
 *   so no UI window or Recents entry appears.
 */
class WidgetActionActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        suppressTransition()

        try {
            handleIntent(intent)
        } catch (t: Throwable) {
            Log.e(TAG, "WidgetActionActivity dispatch failed", t)
        } finally {
            finish()
            suppressTransition()
        }
    }

    private fun handleIntent(incoming: Intent?) {
        val safeIntent = incoming ?: return
        val rawAction = safeIntent.getStringExtra(SoneaWidgetBase.EXTRA_WIDGET_ACTION)
            ?: safeIntent.action
        val action = rawAction?.takeIf { SoneaWidgetBase.isAllowedWidgetAction(it) } ?: return
        val payload = SoneaWidgetBase.buildValidatedActionPayload(action, safeIntent) ?: return

        // 1. Warm & Dart-ready path (<30ms).
        if (SoneaWidgetBridgePlugin.tryDispatchLive(payload)) {
            return
        }

        val appCtx = applicationContext
        val engineId = AudioServicePlugin.getFlutterEngineId()
        val existingEngine = FlutterEngineCache.getInstance().get(engineId)
        val keyCode = SoneaWidgetBase.mediaKeyCodeForAction(action)

        // 2. Warm AudioService engine present -> fast MediaButtonReceiver dispatch for transport keys.
        if (existingEngine != null) {
            SoneaWidgetBridgePlugin.ensureAttached(existingEngine)
            if (keyCode != null) {
                SoneaWidgetBase.sendMediaButtonKey(appCtx, keyCode)
                return
            }
            SoneaWidgetStore.savePendingAction(appCtx, payload)
            SoneaWidgetBridgePlugin.queuePendingAction(payload)
            return
        }

        // 3. Cold-start path: persist action, warm shared FlutterEngine, and wake AudioService.
        SoneaWidgetStore.savePendingAction(appCtx, payload)
        SoneaWidgetBridgePlugin.queuePendingAction(payload)

        try {
            val engine = AudioServicePlugin.getFlutterEngine(appCtx)
            SoneaWidgetBridgePlugin.ensureAttached(engine)
        } catch (e: Exception) {
            Log.w(TAG, "Warming AudioService FlutterEngine failed", e)
        }

        try {
            appCtx.startService(
                Intent(appCtx, com.ryanheise.audioservice.AudioService::class.java)
            )
        } catch (e: Exception) {
            Log.w(TAG, "Cold AudioService startService failed", e)
        }
    }

    private fun suppressTransition() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_OPEN, 0, 0)
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }

    companion object {
        private const val TAG = "WidgetActionActivity"
    }
}
