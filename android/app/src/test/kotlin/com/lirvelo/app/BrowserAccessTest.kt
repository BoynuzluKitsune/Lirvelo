package com.lirvelo.app

import com.ryanheise.audioservice.BrowserAccess
import org.junit.Assert.*
import org.junit.Test

class BrowserAccessTest {
    @Test fun verifiesUidOwnershipBeforeTrustingController() {
        fun allowed(name: String, uid: Int, owner: String = name) =
            BrowserAccess.allowed(name, uid, 11000, arrayOf(owner), true)
        val auto = "com.google.android.projection.gearhead"
        assertTrue(allowed("com.lirvelo.app", 11000))
        assertTrue(allowed("android", 1000))
        assertTrue(allowed(auto, 12000))
        assertFalse(BrowserAccess.allowed(auto, 13000, 11000, arrayOf(auto), false))
        assertFalse(allowed(auto, 13000, "untrusted"))
        assertFalse(allowed("untrusted", 13000))
    }
}
