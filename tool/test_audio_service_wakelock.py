# Run the vendored service's transition code against fake Android collaborators.
from pathlib import Path
from tempfile import TemporaryDirectory
import os, subprocess
src = Path("third_party/audio_service/android/src/main/java/com/ryanheise/audioservice/AudioService.java").read_text()
def method(name):
    start = src.index("void " + name + "()")
    return src[start:src.index("\n    }", start)+6]
with TemporaryDirectory() as tmp:
    file = Path(tmp)/"AudioService.java"
    file.write_text("""
class AudioService {
    boolean held, foreground, playing, notificationCreated, androidStopForegroundOnPause;
    int releases, acquisitions, STOP_FOREGROUND_REMOVE, STOP_FOREGROUND_DETACH;
    AudioService wakeLock=this, config=this, mediaSession=this, ServiceCompat=this, ContextCompat=this;
    Object contentIntent;
    record Intent(Object service, Class<?> type) {}
    void startForegroundService(Object a, Intent b) {}
    boolean isActive(){return true;}
    void setActive(boolean b){}
    void setSessionActivity(Object o){}
    void internalStartForeground(){foreground=true;}
    void stopForeground(Object o,int mode){foreground=false;}
    boolean isHeld(){return held;}
    void acquire(){assert !held; held=true; acquisitions++;}
    void release(){assert held; held=false; releases++;}
    void deactivateMediaSession(){}
    void stopSelf(){assert !held && !foreground;}
    void update(boolean playing){
        boolean wasPlaying=this.playing;
        this.playing=playing;
""" + src[src.index("if (!wasPlaying && playing)"):src.index("if (oldProcessingState !=")] + "}\n" +
    "\n".join(map(method, ["enterPlayingState","exitPlayingState","acquireWakeLock","releaseWakeLock","stop"])) + """
    void run(){
        update(true);
        for(int i=0;i<20;i++) update(true);
        assert held && releases==0 && acquisitions==1;
        // Both notification and headset resume converge on playing=true.
        for(int i=0;i<2;i++){
            update(false); update(false);
            assert foreground && !held;
            update(true);
            assert foreground && held && acquisitions==i+2;
        }
        stop(); stop();
        assert releases==3;
    }
    public static void main(String[] args){new AudioService().run();}
}
""")
    subprocess.run([str(Path(os.environ["JAVA_HOME"])/"bin/java"), "-ea", str(file)], check=True)
