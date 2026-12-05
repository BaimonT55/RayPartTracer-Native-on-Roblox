#!/usr/bin/env python3
"""quixel_prep.py - prepare Quixel Bridge texture folders for Roblox / RayPartTracer.

For every asset folder found under INPUT it
  * picks the albedo / normal / roughness / metalness map (ignores AO, displacement, opacity, cavity ... because a
    Roblox SurfaceAppearance has no slot for them),
  * shrinks each map so its longer side is at most --max-size (RayPartTracer reads at most 1024 px),
  * saves  <asset>_ColorMap.png / _NormalMap.png / _RoughnessMap.png / _MetalnessMap.png  in OUTPUT/<asset>/,
  * writes  <asset>_ids.txt  (a template: fill in the IDs after the upload, then paste it into the plugin).

Usage:  python3 quixel_prep.py INPUT_DIR OUTPUT_DIR [--max-size 1024] [--jpg-color]
Needs:  pip install pillow
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    sys.exit("This tool needs Pillow:  pip install pillow")

IMAGE_EXT = {".png", ".jpg", ".jpeg", ".tif", ".tiff", ".exr", ".bmp", ".tga", ".webp"}
SKIP_EXT = {".exr"}  # Pillow cannot read EXR (Quixel's displacement is often EXR; it is not used anyway)

# map name -> (words that mark it, in priority order)   matched against the lower-case file name
KINDS = {
    "ColorMap": ["albedo", "basecolor", "base_color", "diffuse", "color"],
    "NormalMap": ["normal"],
    "RoughnessMap": ["roughness", "rough"],
    "MetalnessMap": ["metalness", "metallic", "metal"],
}
# words that are never used (reported so you know they were left out)
UNUSED = ["ao", "occlusion", "displacement", "height", "bump", "opacity", "cavity", "specular", "gloss",
          "translucency", "transmission", "fuzz", "mask", "brush", "curvature", "thickness", "emissive"]
# normal map variants that must lose against the plain tangent-space normal
NORMAL_BAD = ["normalbump", "normalobject", "normalworld", "objectspace", "world"]


def words_of(name: str) -> list[str]:
    return [w for w in re.split(r"[^a-z0-9]+", name.lower()) if w]


def classify(stem: str):
    """returns ('ColorMap'|..., score) or ('unused', 0) or (None, 0)"""
    words = words_of(stem)
    lowered = stem.lower()
    if any(bad in lowered for bad in NORMAL_BAD) and "normal" in lowered:
        return "unused", 0
    for kind, keys in KINDS.items():
        for rank, key in enumerate(keys):
            if key in words or (key in lowered and len(key) > 4):
                return kind, 100 - rank
    for key in UNUSED:
        if key in words:
            return "unused", 0
    return None, 0


def find_assets(root: Path):
    """every directory that directly contains image files is one asset"""
    folders: dict[Path, list[Path]] = {}
    for path in sorted(root.rglob("*")):
        if path.is_file() and path.suffix.lower() in IMAGE_EXT:
            folders.setdefault(path.parent, []).append(path)
    return folders


def resolution_of(path: Path) -> int:
    try:
        with Image.open(path) as image:
            return max(image.size)
    except Exception:
        return 0


def convert(src: Path, dst: Path, max_size: int, jpg: bool):
    with Image.open(src) as image:
        image.load()
        if image.mode in ("I;16", "I;16L", "I;16B", "I"):  # 16 bit -> 8 bit
            image = image.point(lambda v: v / 256).convert("L")
        image = image.convert("RGB")
        width, height = image.size
        longest = max(width, height)
        if longest > max_size:
            scale = max_size / longest
            image = image.resize((max(1, round(width * scale)), max(1, round(height * scale))), Image.LANCZOS)
        out = dst.with_suffix(".jpg" if jpg else ".png")
        if jpg:
            image.save(out, quality=92, optimize=True)
        else:
            image.save(out, optimize=True)
        return image.size, out


def is_almost_black(path: Path, limit: int = 8) -> bool:
    """True if no pixel is brighter than `limit` (0..255): a metalness map like that means 'not metal'"""
    with Image.open(path) as image:
        return max(hi for _, hi in image.convert("RGB").getextrema()) <= limit


def clean_name(folder: Path, root: Path) -> str:
    rel = folder.relative_to(root) if folder != root else Path(folder.name)
    name = re.sub(r"[^A-Za-z0-9]+", "_", "_".join(rel.parts)).strip("_")
    return name or "asset"


def prepare(input_dir: Path, output_dir: Path, max_size: int = 1024, jpg_color: bool = False, log=print):
    """returns (manifest, problems). Each manifest entry: asset, source, maps{kind:{from,size,file}}, unused, unknown"""
    folders = find_assets(input_dir)
    if not folders:
        raise SystemExit("no image files found in " + str(input_dir))

    manifest = []
    problems = 0
    for folder, files in folders.items():
        name = clean_name(folder, input_dir)
        picked: dict[str, tuple[tuple[int, int], Path]] = {}
        unused: list[str] = []
        unknown: list[str] = []
        skipped_exr: list[str] = []
        for path in files:
            if path.suffix.lower() in SKIP_EXT:
                skipped_exr.append(path.name)
                continue
            kind, score = classify(path.stem)
            if kind is None:
                unknown.append(path.name)
            elif kind == "unused":
                unused.append(path.name)
            else:
                # prefer the highest resolution; keep the better name rank on a tie
                key = (resolution_of(path), score)
                if kind not in picked or key > picked[kind][0]:
                    picked[kind] = (key, path)

        if "ColorMap" not in picked and "NormalMap" not in picked:
            log(f"[skip] {name}: no albedo and no normal map found ({len(files)} images)")
            continue

        out_dir = output_dir / name
        out_dir.mkdir(parents=True, exist_ok=True)
        entry = {"asset": name, "source": str(folder), "maps": {}, "unused": unused, "unknown": unknown}
        for kind in ("ColorMap", "NormalMap", "RoughnessMap", "MetalnessMap"):
            if kind not in picked:
                continue
            _, src = picked[kind]
            try:
                size, out = convert(src, out_dir / f"{name}_{kind}", max_size, jpg_color and kind == "ColorMap")
            except Exception as exc:  # one bad file must not stop the rest
                log(f"[error] {name}: {src.name}: {exc}")
                problems += 1
                continue
            if kind == "MetalnessMap" and is_almost_black(out):
                out.unlink()
                entry.setdefault("skipped", []).append("MetalnessMap (all black = not metal; saves an upload)")
                log(f"[note] {name}: the metalness map is all black, not used (saves an upload)")
                continue
            entry["maps"][kind] = {"from": src.name, "size": list(size), "file": str(out)}

        manifest.append(entry)
        have = ", ".join(entry["maps"]) or "nothing"
        note = []
        if "ColorMap" not in entry["maps"]:
            note.append("NO ColorMap")
        if "RoughnessMap" not in entry["maps"]:
            note.append("no roughness (surface will look default)")
        if unused:
            note.append(f"left out: {', '.join(unused)}")
        if skipped_exr:
            note.append(f"EXR not read: {', '.join(skipped_exr)}")
        if unknown:
            note.append(f"not recognised: {', '.join(unknown)}")
        log(f"[ok] {name}: {have}" + (("  |  " + "; ".join(note)) if note else ""))
    return manifest, problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("input", type=Path, help="folder exported by Quixel Bridge (one or many assets)")
    parser.add_argument("output", type=Path, help="folder for the prepared files")
    parser.add_argument("--max-size", type=int, default=1024, help="longer side in px (default 1024, RayPartTracer limit)")
    parser.add_argument("--jpg-color", action="store_true", help="save the ColorMap as JPG (smaller upload)")
    args = parser.parse_args()

    if not args.input.is_dir():
        sys.exit(f"not a folder: {args.input}")
    if args.max_size < 16:
        sys.exit("--max-size is too small")

    manifest, problems = prepare(args.input, args.output, args.max_size, args.jpg_color)
    for entry in manifest:
        lines = [f"{kind}=" for kind in entry["maps"]] + ["Tile="]
        (args.output / entry["asset"] / f"{entry['asset']}_ids.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    print(f"\n{len(manifest)} asset(s) prepared in {args.output}  (manifest.json written)")
    print("This only prepares the files. quixel_drop.py also uploads them and writes the Studio file.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
