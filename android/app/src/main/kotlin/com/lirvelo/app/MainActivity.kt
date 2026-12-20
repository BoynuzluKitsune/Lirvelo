package com.lirvelo.app

import android.content.Intent
import com.lirvelo.app.widget.LirveloWidgetBase
import com.lirvelo.app.widget.LirveloWidgetBridgePlugin
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private val channelName = "com.lirvelo.app/library"
    private var libraryChannel: MethodChannel? = null
    private val channelOwnerToken = Any()
    private val externalAudio by lazy { ExternalAudio(applicationContext) }
    private val permissions = LibraryPermissions(this)
    private val pickers = LibraryPickers(this)
    private val device = DeviceActions(this)
    private val scanner = AudioLibraryScanner(this, permissions.audioPermission)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Attach the engine-scoped widget bridge so background AudioService playback
        // keeps updating all 5 home-screen widgets even if MainActivity is destroyed.
        LirveloWidgetBridgePlugin.ensureAttached(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        libraryChannel = channel
        MainActivityChannelOwnership.shared.attach(channelOwnerToken)
        channel.setMethodCallHandler { call, result ->
            if (!permissions.handle(call, result) &&
                !pickers.handle(call, result) &&
                !scanner.handle(call, result) &&
                !device.handle(call, result)
            ) {
                result.notImplemented()
            }
        }

        externalAudio.attach(MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.lirvelo.app/external_audio"))
        externalAudio.accept(intent)
        handleWidgetIntent(intent)
    }

    private fun cleanupActivityResources() {
        val channel = libraryChannel
        libraryChannel = null
        val owned = MainActivityChannelOwnership.shared.detachIfOwned(channelOwnerToken) {
            channel?.setMethodCallHandler(null)
        }
        externalAudio.detach(owned)
        permissions.clear()
        pickers.clear()
        scanner.clear()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        cleanupActivityResources()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        cleanupActivityResources()
        externalAudio.close()
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        externalAudio.accept(intent)
        handleWidgetIntent(intent)
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        pickers.onActivityResult(requestCode, resultCode, data)
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        @Suppress("DEPRECATION")
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        this.permissions.onResult(requestCode)
    }

    private fun handleWidgetIntent(intent: Intent?) {
        val safeIntent = intent ?: return
        val rawAction = safeIntent.getStringExtra(LirveloWidgetBase.EXTRA_WIDGET_ACTION)
            ?: safeIntent.action
        val action = rawAction?.takeIf { LirveloWidgetBase.isAllowedWidgetAction(it) } ?: return

        val payload = LirveloWidgetBase.buildValidatedActionPayload(action, safeIntent)
        safeIntent.removeExtra(LirveloWidgetBase.EXTRA_WIDGET_ACTION)
        safeIntent.removeExtra(LirveloWidgetBase.EXTRA_QUEUE_INDEX)
        safeIntent.removeExtra(LirveloWidgetBase.EXTRA_PLAYLIST_ID)
        if (payload == null) return

        if (!LirveloWidgetBridgePlugin.tryDispatchLive(payload)) {
            LirveloWidgetBridgePlugin.queuePendingAction(payload)
        }
    }
}
