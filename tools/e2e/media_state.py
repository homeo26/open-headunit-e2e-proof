#!/usr/bin/env python3
"""Print a package's media session playback state from `dumpsys media_session` output.

Usage: media_state.py <package> <now elapsed ms> < dumpsys-output
Prints e.g. "PLAYING position=12.3s" or "none" when the package has no session. While playing,
the position is projected to <now> from the session's last update, as Android does.
"""
import re
import sys


def main(package, now_ms):
    text = sys.stdin.read()
    blocks = re.split(r"\n(?=\s{4}\S.*\(userId=\d+\))", text)
    for block in blocks:
        if f"package={package}" not in block:
            continue
        m = re.search(
            r"state=PlaybackState \{state=(?:(\w+)\()?(\d+)\)?, position=(-?\d+).*?speed=([\d.]+), updated=(\d+)",
            block,
        )
        if m:
            code = int(m.group(2))
            name = m.group(1) or {0: "NONE", 1: "STOPPED", 2: "PAUSED", 3: "PLAYING", 6: "BUFFERING", 7: "ERROR"}.get(code, str(code))
            position, speed, updated = int(m.group(3)), float(m.group(4)), int(m.group(5))
            if code == 3 and now_ms > updated:
                position += int((now_ms - updated) * speed)
            print(f"{name} position={position / 1000:.1f}s")
            return 0
    print("none")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], int(float(sys.argv[2]))))
