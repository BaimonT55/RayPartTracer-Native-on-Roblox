#!/usr/bin/env python3
"""Check the wiring of the renderer parts (src/RayPartTracer/Renderer/*.lua).

The parts share one table, `RT` (State.lua), and call each other as RT.name(...). A name that is read but never
assigned anywhere is nil at run time (a typo, or a function that was never moved over). This tool finds those.

    python3 tools/check_rt.py /path/to/luau-ast        (luau-ast comes with the Luau release zip)

Exit code 1 when a name is read but never written (nil at run time) or written but never read (a typo in a write:
the value goes into a field nobody uses). A field that is meant to be write-only goes into ALLOW_WRITE_ONLY below.
"""
import json
import pathlib
import subprocess
import sys

ALLOW_WRITE_ONLY: set = set()   # RT fields that are written on purpose and read by nobody

luau_ast = sys.argv[1] if len(sys.argv) > 1 else "luau-ast"
root = pathlib.Path(__file__).resolve().parent.parent / "src" / "RayPartTracer" / "Renderer"


def walk(node, fn, parent=None):
    if isinstance(node, dict):
        if "type" in node:
            fn(node, parent)
        for v in node.values():
            walk(v, fn, node)
    elif isinstance(node, list):
        for v in node:
            walk(v, fn, parent)


writes, reads = {}, {}
for f in sorted(root.glob("*.lua")):
    res = subprocess.run([luau_ast, str(f)], capture_output=True, text=True)
    if res.returncode != 0:
        print("luau-ast failed on", f.name, res.stderr[:200])
        sys.exit(2)
    ast = json.loads(res.stdout)
    rt_keys = set()

    def find_rt(n, p):
        if n["type"] == "AstStatLocal":
            for v in n["vars"]:
                if v["name"] == "RT":
                    rt_keys.add(v["location"])
    walk(ast["root"], find_rt)

    def is_rt_field(e):
        return e["type"] == "AstExprIndexName" and e["expr"]["type"] == "AstExprLocal" and e["expr"]["local"]["location"] in rt_keys

    written_nodes = set()

    def visit(n, parent):
        t = n["type"]
        if t == "AstStatAssign":
            for v in n["vars"]:
                if is_rt_field(v):
                    writes.setdefault(v["index"], []).append(f.name)
                    written_nodes.add(id(v))
        elif t == "AstStatCompoundAssign":
            if is_rt_field(n["var"]):
                writes.setdefault(n["var"]["index"], []).append(f.name)
                reads.setdefault(n["var"]["index"], []).append(f.name)   # x += 1 also reads
                written_nodes.add(id(n["var"]))
        elif t == "AstStatFunction":
            if is_rt_field(n["name"]):
                writes.setdefault(n["name"]["index"], []).append(f.name)
                written_nodes.add(id(n["name"]))
    walk(ast["root"], visit)

    def visit_reads(n, parent):
        if is_rt_field(n) if n["type"] == "AstExprIndexName" else False:
            if id(n) not in written_nodes:
                reads.setdefault(n["index"], []).append(f.name)
    walk(ast["root"], visit_reads)

bad = sorted(k for k in reads if k not in writes)
print(f"{len(writes)} RT fields are written, {len(reads)} are read")
for k in bad:
    print(f"PROBLEM  RT.{k} is read in {sorted(set(reads[k]))} but never written")
never_read = sorted(k for k in writes if k not in reads and k not in ALLOW_WRITE_ONLY)
for k in never_read:
    print(f"PROBLEM  RT.{k} is written in {sorted(set(writes[k]))} but never read (typo?)")
problems = len(bad) + len(never_read)
print("OK" if not problems else f"{problems} problem(s)")
sys.exit(1 if problems else 0)
