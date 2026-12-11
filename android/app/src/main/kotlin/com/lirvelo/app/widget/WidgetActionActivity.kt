package com.lirvelo.app.widget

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
 *   start exemptions, persists PendingWidgetAction in LirveloWidgetStore, warms the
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
        val rawAction = safeIntent.getStringExtra(LirveloWidgetBase.EXTRA_WIDGET_ACTION)
            ?: safeIntent.action
        val action = rawAction?.takeIf { LirveloWidgetBase.isAllowedWidgetAction(it) } ?: return
        val payload = LirveloWidgetBase.buildValidatedActionPayload(action, safeIntent) ?: return

        // 1. Warm & Dart-ready path (<30ms).
        if (LirveloWidgetBridgePlugin.tryDispatchLive(payload)) {
            return
        }

        val appCtx = applicationContext
        val engineId = AudioServicePlugin.getFlutterEngineId()
        val existingEngine = FlutterEngineCache.getInstance().get(engineId)
        val keyCode = LirveloWidgetBase.mediaKeyCodeForAction(action)

        // 2. Warm AudioService engine present -> fast MediaButtonReceiver dispatch for transport keys.
        if (existingEngine != null) {
            LirveloWidgetBridgePlugin.ensureAttached(existingEngine)
            if (keyCode != null) {
                LirveloWidgetBase.sendMediaButtonKey(appCtx, keyCode)
                return
            }
            LirveloWidgetStore.savePendingAction(appCtx, payload)
            LirveloWidgetBridgePlugin.queuePendingAction(payload)
            return
        }

        // 3. Cold-start path: persist action, warm shared FlutterEngine, and wake AudioService.
        LirveloWidgetStore.savePendingAction(appCtx, payload)
        LirveloWidgetBridgePlugin.queuePendingAction(payload)

        try {
            val engine = AudioServicePlugin.getFlutterEngine(appCtx)
            LirveloWidgetBridgePlugin.ensureAttached(engine)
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
