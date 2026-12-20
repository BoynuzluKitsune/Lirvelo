package com.lirvelo.app

import io.flutter.plugin.common.MethodChannel

internal class MainActivityChannelOwnership {
    private var activeOwner: Any? = null

    @Synchronized
    fun attach(owner: Any) {
        activeOwner = owner
    }

    @Synchronized
    fun detachIfOwned(owner: Any, clearHandler: () -> Unit): Boolean {
        if (activeOwner !== owner) return false
        activeOwner = null
        clearHandler()
        return true
    }

    companion object {
        val shared = MainActivityChannelOwnership()

        fun failAndClearPendingResult(
            pending: MethodChannel.Result?,
            clear: () -> Unit
        ) {
            clear()
            if (pending != null) {
                try {
                    pending.error("activity_destroyed", null, null)
                } catch (_: Exception) {
                }
            }
        }
    }
}
