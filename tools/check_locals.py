#!/usr/bin/env python3
"""Count top-level `local` names per file.

Luau allows at most 200 active locals in one function, and the main chunk of a file is one function.
Run after every edit of a big file:   python3 tools/check_locals.py
Exit code 1 if any file is at 180 or more (warning) or at 200 or more (compile error).
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent / "src"
LIMIT, WARN = 200, 180
status = 0

for f in sorted(root.rglob("*.lua")):
    n = 0
    for line in f.read_text(encoding="utf8").splitlines():
        if re.match(r"^local function \w+", line):
            n += 1
            continue
        m = re.match(r"^local ([\w, ]+?)\s*(:[^=]*)?(=|$)", line)
        if m:
            n += len([x for x in m.group(1).split(",") if x.strip()])
    flag = "OK" if n < WARN else ("WARN" if n < LIMIT else "TOO MANY")
    if n >= WARN:
        status = 1
    if n >= 100 or flag != "OK":
        print(f"{flag:8} {n:4}  {f.relative_to(root)}")

sys.exit(status)
