"""Require 16 KiB PT_LOAD alignment for every shared library in an APK."""

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path, PurePosixPath
from zipfile import ZipFile


def main(apk, readelf):
    with ZipFile(apk) as archive, tempfile.TemporaryDirectory() as directory:
        libraries = [
            entry for entry in archive.infolist()
            if not entry.is_dir() and entry.filename.endswith(".so")
        ]
        names = {PurePosixPath(entry.filename).name for entry in libraries}
        required = {"libflutter.so", "libapp.so", "librust_lib_lirvelo.so"}
        if missing := required - names:
            raise SystemExit(f"Missing expected libraries: {', '.join(sorted(missing))}")

        binary = Path(directory) / "library.so"
        failed = False
        for entry in libraries:
            with archive.open(entry) as source, binary.open("wb") as destination:
                shutil.copyfileobj(source, destination)
            headers = subprocess.check_output(
                [readelf, "--program-headers", "--wide", str(binary)], text=True
            )
            alignments = [
                int(fields[-1], 0) for line in headers.splitlines()
                if (fields := line.split()) and fields[0] == "LOAD"
            ]
            if not alignments or min(alignments) < 0x4000:
                failed = True
                print(f"FAIL {entry.filename}: PT_LOAD p_align "
                      f"{', '.join(map(hex, alignments)) or 'missing'}")
            else:
                print(f"PASS {entry.filename}: minimum PT_LOAD p_align "
                      f"{min(alignments):#x}")
        return int(failed)


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
