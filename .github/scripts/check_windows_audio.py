"""Exercise the shipped libmpv filters without using a sound device."""
import ctypes as c
import math
from pathlib import Path
import struct
import tempfile
import wave


DLL = Path("build/windows/x64/runner/Release/libmpv-2.dll").resolve()
mpv = c.CDLL(str(DLL))
handle, string = c.c_void_p, c.c_char_p


def function(name, result, *args):
    fn = getattr(mpv, "mpv_" + name)
    fn.argtypes = args
    fn.restype = result
    return fn


create = function("create", handle)
option = function("set_option_string", c.c_int, handle, string, string)
initialize = function("initialize", c.c_int, handle)
command = function("command", c.c_int, handle, c.POINTER(string))
wait_event = function("wait_event", c.POINTER(c.c_int), handle, c.c_double)
destroy = function("terminate_destroy", None, handle)


def peak(folder, name, graph):
    player = create()
    output = folder / (name + ".wav")
    try:
        for key, value in (("ao", "pcm"), ("ao-pcm-file", str(output)),
                           ("audio-format", "s16"), ("af", graph)):
            if option(player, key.encode(), value.encode()) < 0:
                raise RuntimeError(key)
        if initialize(player) < 0:
            raise RuntimeError("mpv_initialize")
        args = (string * 3)(b"loadfile", str(folder / "tone.wav").encode(), None)
        if command(player, args) < 0:
            raise RuntimeError("loadfile")
        for _ in range(100):
            if wait_event(player, 0.1)[0] == 7:  # MPV_EVENT_END_FILE
                break
        else:
            raise TimeoutError(name)
    finally:
        destroy(player)
    # Skip the container header and filter startup transient.
    return max(struct.unpack("<10000h", output.read_bytes()[10000:30000]))


with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    with wave.open(str(folder / "tone.wav"), "wb") as tone:
        tone.setparams((1, 2, 48000, 0, "NONE", ""))
        tone.writeframes(b"".join(
            struct.pack("<h", int(3000 * math.sin(i * math.pi / 24)))
            for i in range(48000)
        ))
    reference = peak(folder, "flat", "")
    for name, boost in (("eq", "equalizer=f=1000:t=o:w=1:g=6"),
                        ("gain", "volume=6dB")):
        graph = f"lavfi=[{boost},alimiter=limit=0.98:level=false:latency=true]"
        value = peak(folder, name, graph)
        print(name, reference, value)
        if not 1.95 < value / reference < 2.05:
            raise RuntimeError(f"{name} did not produce the expected 6 dB gain")
