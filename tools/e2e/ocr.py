#!/usr/bin/env python3
"""Read an emulator screenshot.

The Android Auto screen inside Open Headunit is a decoded video, so the accessibility dump has no
text for it. Usage:
  ocr.py text <png>              every text line: centre, score, text, box height
  ocr.py find <png> <needle>     centre of the first line containing needle; exit 1 if none
  ocr.py findexact <png> <text>  the same, for a line that is exactly text
  ocr.py grid <png> <template>   centre of Android Auto's app launcher button (the 3x3 dot grid,
                                 matched at any scale); exit 1 if not found
"""
import sys

import cv2
import numpy as np


def lines(png):
    from rapidocr_onnxruntime import RapidOCR

    result, _ = RapidOCR()(png)
    for box, text, score in result or []:
        x = int(sum(p[0] for p in box) / 4)
        y = int(sum(p[1] for p in box) / 4)
        h = int(max(p[1] for p in box) - min(p[1] for p in box))
        yield text, float(score), x, y, h


def grid(png, template):
    screen = cv2.cvtColor(cv2.imread(png), cv2.COLOR_BGR2GRAY)
    base = cv2.cvtColor(cv2.imread(template), cv2.COLOR_BGR2GRAY)
    best = (0.0, None)
    for scale in np.arange(0.4, 2.6, 0.05):
        t = cv2.resize(base, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
        if t.shape[0] >= screen.shape[0] or t.shape[1] >= screen.shape[1]:
            break
        res = cv2.matchTemplate(screen, t, cv2.TM_CCOEFF_NORMED)
        _, score, _, loc = cv2.minMaxLoc(res)
        if score > best[0]:
            best = (score, (loc[0] + t.shape[1] // 2, loc[1] + t.shape[0] // 2))
    return best


def main(argv):
    mode, png = argv[1], argv[2]
    if mode == "text":
        for text, score, x, y, h in lines(png):
            print(f"{x},{y}\t{score:.2f}\t{text}\t{h}")
        return 0
    if mode == "moving":
        # Is a video playing between two screenshots: the picture changed, and is not a blank
        # (white or black) loading screen.
        a, b = cv2.imread(png), cv2.imread(argv[3])
        if a is None or b is None or a.shape != b.shape:
            return 1
        diff = float(np.mean(cv2.absdiff(a, b)))
        spread = float(b.std())
        print(f"diff={diff:.1f} spread={spread:.1f}")
        return 0 if diff > 2.0 and spread > 25 else 1
    if mode == "grid":
        score, centre = grid(png, argv[3])
        if centre is None or score < 0.6:
            print(f"no match (best {score:.2f})", file=sys.stderr)
            return 1
        print(centre[0], centre[1], f"{score:.2f}")
        return 0
    # OCR sometimes drops spaces ("Gotit"), so compare without them.
    needle = argv[3].lower().replace(" ", "")
    exact = mode == "findexact"
    for text, _, x, y, _ in lines(png):
        t = text.lower().replace(" ", "")
        if (t == needle) if exact else (needle in t):
            print(x, y)
            return 0
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
