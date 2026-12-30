#!/usr/bin/env python3
"""Print the centre of the first node whose resource-id ends in ":id/NAME"; exit 1 if none."""
import re
import sys
import xml.etree.ElementTree as ET

name, path = sys.argv[1], sys.argv[2]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(1)
for el in root.iter("node"):
    if el.get("resource-id", "").endswith(":id/" + name):
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", el.get("bounds", ""))
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
