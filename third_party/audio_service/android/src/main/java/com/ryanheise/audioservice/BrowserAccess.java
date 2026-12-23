package com.ryanheise.audioservice;

public final class BrowserAccess {
    private BrowserAccess() {}

    static boolean trustedSigner(String sha256) {
        switch (sha256) {
            // Google app, Gearhead (Android Auto), and Clockwork (Wear OS).
            case "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83":
            case "fdb00c43dbde8b51cb312aa81d3b5fa17713adb94b28f598d77f8eb89daceedf":
            case "1ca8dcc0bed3cbd872d2cb791200c0292ca9975768a82d676b8b424fb65b5295":
            case "85cd5973541be6f477d847a0bcc6aa2527684b819cd5968529664cb07157b6fe":
                return true;
            default:
                return false;
        }
    }

    public static boolean allowed(String name, int uid, int ownUid, String[] packages, boolean trustedInstall) {
        if (name == null || packages == null || !java.util.Arrays.asList(packages).contains(name)) {
            return false;
        }
        if (uid == ownUid || uid == android.os.Process.SYSTEM_UID || uid == 1002 /* Bluetooth */) {
            return true;
        }
        if (!trustedInstall) return false;
        switch (name) {
            case "com.google.android.projection.gearhead":
            case "com.android.systemui":
            case "com.android.bluetooth":
            case "com.google.android.bluetooth":
            case "com.google.android.wearable.app":
            case "com.google.android.wearable.app.cn":
            case "com.google.android.wearable.app.phone":
            case "com.google.android.carassistant":
            case "com.google.android.googlequicksearchbox":
            case "com.google.android.apps.googleassistant":
                return true;
            default:
                return false;
        }
    }
}
