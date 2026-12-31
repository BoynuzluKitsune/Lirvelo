# Run the vendored service's lifecycle transition code against fake Android collaborators.
from pathlib import Path
from tempfile import TemporaryDirectory
import os, shutil, subprocess

base = Path("third_party/audio_service/android/src/main/java/com/ryanheise/audioservice")
service_src = (base / "AudioService.java").read_text(encoding="utf-8")
lifecycle_src = (base / "AudioServicePlaybackLifecycle.java").read_text(encoding="utf-8")


def method(name: str) -> str:
    start = service_src.index(f"private void {name}()")
    return service_src[start:service_src.index("\n    }", start) + 6]


def stop_method() -> str:
    start = service_src.index("public void stop()")
    return service_src[start:service_src.index("\n    }", start) + 6]


transition_decl = "final AudioServicePlaybackLifecycle.Transition transition ="
apply_start = service_src.index("if (transition.enterPlaying)")
apply_end = service_src.index("public void setPlaybackInfo(")
apply_block = service_src[apply_start:service_src.rindex("}", 0, apply_end)]

java_home = os.environ.get("JAVA_HOME")
fallback_jbr = Path(r"C:\Program Files\Android\Android Studio\jbr\bin")
if java_home and (Path(java_home) / "bin").exists():
    bin_dir = Path(java_home) / "bin"
    javac = str(bin_dir / ("javac.exe" if os.name == "nt" else "javac"))
    java = str(bin_dir / ("java.exe" if os.name == "nt" else "java"))
elif fallback_jbr.exists():
    javac = str(fallback_jbr / "javac.exe")
    java = str(fallback_jbr / "java.exe")
else:
    javac = shutil.which("javac") or "javac"
    java = shutil.which("java") or "java"

with TemporaryDirectory() as tmp:
    pkg = Path(tmp) / "com/ryanheise/audioservice"
    pkg.mkdir(parents=True)
    (pkg / "AudioProcessingState.java").write_text(
        """package com.ryanheise.audioservice;
public enum AudioProcessingState { idle, loading, buffering, ready, completed }
""",
        encoding="utf-8",
    )
    (pkg / "AudioServicePlaybackLifecycle.java").write_text(lifecycle_src, encoding="utf-8")
    assert transition_decl in service_src, "Missing playbackLifecycle transition call in AudioService.java"
    (pkg / "AudioService.java").write_text(
        f"""package com.ryanheise.audioservice;
class AudioService {{
    boolean held, foreground, androidStopForegroundOnPause;
    int releases, acquisitions, notifications, STOP_FOREGROUND_REMOVE, STOP_FOREGROUND_DETACH;
    final AudioServicePlaybackLifecycle playbackLifecycle = new AudioServicePlaybackLifecycle();
    final AudioService wakeLock = this, config = this, mediaSession = this, ServiceCompat = this, ContextCompat = this;
    Object contentIntent;
    record Intent(Object service, Class<?> type) {{}}
    void startForegroundService(Object a, Intent b) {{}}
    boolean isActive() {{ return true; }}
    void setActive(boolean b) {{}}
    void setSessionActivity(Object o) {{}}
    void startForeground(int id, Object n) {{ foreground = true; }}
    Object buildNotification() {{ return new Object(); }}
    AudioService getNotificationManager() {{ return this; }}
    void notify(int id, Object n) {{ notifications++; }}
    static final int NOTIFICATION_ID = 1;
    void stopForeground(Object o, int mode) {{ foreground = false; }}
    boolean isHeld() {{ return held; }}
    void acquire() {{ assert !held; held = true; acquisitions++; }}
    void release() {{ assert held; held = false; releases++; }}
    void deactivateMediaSession() {{}}
    void stopSelf() {{ assert !held && !foreground; }}
    void update(AudioProcessingState processingState, boolean playing, boolean notificationChanged) {{
        final AudioServicePlaybackLifecycle.Transition transition =
            playbackLifecycle.onSetState(processingState, playing, notificationChanged);
        {apply_block}
    }}
    {stop_method()}
    {method("updateNotification")}
    {method("enterPlayingState")}
    {method("exitPlayingState")}
    {method("acquireWakeLock")}
    {method("releaseWakeLock")}
    {method("internalStartForeground")}
    void run() {{
        update(AudioProcessingState.ready, true, false);
        for (int i = 0; i < 20; i++) update(AudioProcessingState.ready, true, false);
        assert held && releases == 0 && acquisitions == 1;
        // Both notification and headset resume converge on playing=true.
        for (int i = 0; i < 2; i++) {{
            update(AudioProcessingState.ready, false, false);
            update(AudioProcessingState.ready, false, false);
            assert foreground && !held;
            update(AudioProcessingState.ready, true, false);
            assert foreground && held && acquisitions == i + 2;
        }}
        update(AudioProcessingState.idle, false, false);
        assert !held && !foreground && releases == 3;
        stop();
        assert !held && !foreground && releases == 3;
    }}
    public static void main(String[] args) {{ new AudioService().run(); }}
}}
""",
        encoding="utf-8",
    )
    out = Path(tmp) / "out"
    out.mkdir()
    subprocess.run(
        [
            javac,
            "-d",
            str(out),
            str(pkg / "AudioProcessingState.java"),
            str(pkg / "AudioServicePlaybackLifecycle.java"),
            str(pkg / "AudioService.java"),
        ],
        check=True,
    )
    subprocess.run(
        [java, "-ea", "-cp", str(out), "com.ryanheise.audioservice.AudioService"],
        check=True,
    )
print("OK: AudioService + AudioServicePlaybackLifecycle wakelock transitions verified.")
