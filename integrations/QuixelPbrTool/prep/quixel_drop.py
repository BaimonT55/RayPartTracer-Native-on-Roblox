#!/usr/bin/env python3
"""quixel_drop.py - drag a Quixel Bridge folder onto QuixelDrop.bat and everything is done:

  1. picks and shrinks the maps (quixel_prep.py),
  2. uploads them to Roblox with the Open Cloud Assets API (asset type Image),
  3. uploads the .fbx too (asset type Model; LOD chosen automatically, or --lod N),
  4. writes  <asset>.rbxmx  = a Folder with a ready SurfaceAppearance + NumberValues "PbrTileStuds" and "ModelAssetId".

If the upload is not possible (limit reached, no key, --manual) it writes a folder you finish by hand instead:
the images, the .fbx, <asset>_ids.txt, a template .rbxmx and MANUAL_STEPS.txt.

Then drag the .rbxmx into Roblox Studio: the "Quixel PBR" plugin loads the model, puts the SurfaceAppearance on every
MeshPart and places it in front of the camera. (Nothing can be stored inside the file itself: Roblox files only point to
uploaded meshes and images by ID.)

First run asks for the API key and your user ID (saved in config.json next to this file).
Make the key at https://create.roblox.com/dashboard/credentials : permission "Assets" with Read + Write.
"""
from __future__ import annotations

import argparse
import struct
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path
from xml.sax.saxutils import escape

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

try:
    import PIL  # noqa: F401
except ImportError:
    print("Installing Pillow (one time) ...")
    subprocess.call([sys.executable, "-m", "pip", "install", "--user", "pillow"])
    try:
        import PIL  # noqa: F401,F811
    except ImportError:
        sys.exit("Could not install Pillow. Run:  pip install pillow")

import quixel_prep  # noqa: E402

API_BASE = os.environ.get("QUIXEL_API_BASE", "https://apis.roblox.com").rstrip("/")
CONFIG_PATH = HERE / "config.json"
CACHE_PATH = HERE / "upload_cache.json"
STUD_METRES = 0.28  # 1 stud = 0.28 m
DEFAULT_TILE_STUDS = 8


RETRY_BASE = float(os.environ.get("QUIXEL_RETRY_DELAY", "2"))


class UploadError(Exception):
    def __init__(self, message: str, quota: bool = False):
        super().__init__(message)
        self.quota = quota  # True when the upload limit (or a rate limit that never cleared) is the likely reason


# ----------------------------------------------------------------------------------------------- config / cache
def load_json(path: Path, default):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return default


# ----------------------------------------------------------------------------------------------- language (v14.5)
# ANY language works. English is built in (STRINGS below). Every other language is one small JSON file in prep/lang/
# (en, th, es, pt, id, zh are included). A missing key falls back to English, so a half-translated file is fine.
# Add your own:   python quixel_drop.py --new-lang fr   -> writes prep/lang/fr.json (a copy of the English text); translate
# the values (keep the {placeholders} and the file names), then run with --lang fr.
LANG_DIR = HERE / "lang"
LANG = "en"
PACK: dict = {}

STRINGS = {
    "api_prompt": "Roblox Open Cloud API key (permission 'Assets' Read+Write; https://create.roblox.com/dashboard/credentials)",
    "ask_who": "Upload as  [u]ser or [g]roup?  (u/g): ",
    "ask_group": "Group ID: ",
    "ask_user": "Your user ID (the number in your profile link): ",
    "need_ids": "API key and user / group ID are required.",
    "mesh_none": "(no .fbx was found next to the textures: import your mesh by hand)",
    "mesh_uploaded": "already uploaded (Model asset {model_id})",
    "nothing_yet": "nothing yet",
    "manual_steps": "DO IT BY HAND IN STUDIO (no API needed)\nAsset: {asset}\nWhy this file exists: {reason}\nAlready uploaded: {done}\n\n1. Studio > View > Asset Manager > Bulk Import. Pick these images (in this folder):\n{images}\n2. Right-click each imported image > Copy ID, and write the number after the name in {asset}_ids.txt\n3. Mesh: Studio > Home > Import 3D  ->  {mesh_note}\n4. EITHER (easy): select the MeshPart(s), open the \"Quixel PBR\" plugin, paste the lines of {asset}_ids.txt into the\n   paste box, press \"Fill fields from pasted lines\", then \"APPLY typed IDs to selection\".\n   OR: drag {asset}_manual.rbxmx into Studio, type the IDs into the SurfaceAppearance properties, then select the\n   {asset}_PBR folder together with the MeshParts and press APPLY TEMPLATE.\n5. RayPartTracer: set renderPbr = true (with renderTextures = true); enable Mesh / Image APIs when Roblox requires it.\n",
    "quota_title": "\n*** UPLOAD LIMIT (or a rate limit that did not clear) ***",
    "quota_limit": "Roblox upload quotas and eligibility can change. Check the current Assets API documentation and Creator Dashboard for the limits that apply to your account.",
    "quota_remember": "Finished uploads are remembered: run this again later and it continues where it stopped.",
    "manual_summary1": "\nFor {n} asset(s) the folder inside *_ready contains MANUAL_STEPS.txt, the images, the .fbx and",
    "manual_summary2": "a template .rbxmx, so you can finish them by hand in Studio (no API needed).",
    "done1": "\nDone assets: drag the .rbxmx into Roblox Studio. With a mesh in it the plugin builds the model by itself;",
    "done2": "without a mesh, select the folder + your MeshParts and press 'APPLY TEMPLATE'.",
    "done_err": "(Done with errors above.)",
    "done_ok": "(Done.)"
}

STRINGS.update({
    "plugin_pack": "  plugin pack: {folder}",
    "plugin_noobj": "  no .obj mesh found: in Quixel Bridge set the export format of the mesh to OBJ and download the asset again (the plugin cannot read .fbx)",
    "plugin_mesh": "  mesh: {name} ({why})",
    "plugin_next": "\nNo API key was used. In Studio open the plugin 'Quixel PBR', press PICK FILES AND BUILD and select every file inside the *_plugin folder of an asset (the .obj, the .rgba maps and the .txt)."
})


def tr(key: str, **kw) -> str:
    """The text for `key` in the chosen language (English if the pack has no such key or its placeholders do not fit)."""
    text = PACK.get(key) or STRINGS[key]
    try:
        return text.format(**kw)
    except (KeyError, IndexError, ValueError):
        return STRINGS[key].format(**kw)


def _clean_code(value) -> str | None:
    code = re.sub(r"[^a-z\-_]", "", str(value or "").strip().lower())
    aliases = {"english": "en", "thai": "th", "spanish": "es", "portuguese": "pt", "indonesian": "id", "chinese": "zh", "russian": "ru", "vietnamese": "vi", "arabic": "ar", "french": "fr", "german": "de"}
    return aliases.get(code, code) or None


def available_langs() -> list[str]:
    found = {p.stem for p in LANG_DIR.glob("*.json") if not p.stem.startswith("_")} if LANG_DIR.is_dir() else set()
    return sorted(found | {"en"})


def system_lang() -> str:
    """The computer's language (for example th_TH -> th) if there is a language file for it, else en."""
    try:
        import locale
        loc = locale.getlocale()[0] or locale.getdefaultlocale()[0] or ""
    except Exception:
        loc = ""
    short = _clean_code(re.split(r"[_\-.]", loc)[0]) if loc else None
    return short if short in available_langs() else "en"


def load_pack(code: str) -> bool:
    global PACK
    if code == "en":
        PACK = {}
        return True
    data = load_json(LANG_DIR / f"{code}.json", None)
    if not isinstance(data, dict):
        return False
    PACK = {k: v for k, v in data.items() if k in STRINGS and isinstance(v, str)}
    return True


def resolve_lang(cli_value: str | None) -> str:
    """Order: --lang, then config.json (\"lang\"), then ask once and remember the answer."""
    global LANG
    saved = load_json(CONFIG_PATH, {})
    code = _clean_code(cli_value) or _clean_code(saved.get("lang"))
    if code is None:
        guess = system_lang()  # the language of the computer, offered as the default
        try:
            code = _clean_code(input(f"Language / ภาษา / 语言  ({', '.join(available_langs())}) [{guess}]: ")) or guess
        except EOFError:
            code = guess
    if not load_pack(code):
        print(f"[language] no language file prep/lang/{code}.json - using English. "
              f"Make one with:  python quixel_drop.py --new-lang {code}")
        code = "en"
        load_pack("en")
    if code != saved.get("lang"):
        saved["lang"] = code  # remember it (the other keys stay as they are)
        try:
            CONFIG_PATH.write_text(json.dumps(saved, indent=2), encoding="utf-8")
        except OSError:
            pass
    LANG = code
    return code


def new_lang_file(code_in: str) -> int:
    code = _clean_code(code_in)
    if not code or code == "en":
        print("Give a language code other than en, for example:  --new-lang fr")
        return 1
    LANG_DIR.mkdir(exist_ok=True)
    target = LANG_DIR / f"{code}.json"
    if target.exists():
        print(f"{target} already exists (not overwritten).")
        return 1
    target.write_text(json.dumps(STRINGS, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Written: {target}\nTranslate the values (keep the {{placeholders}} and file names), then run with  --lang {code}")
    return 0


def get_config() -> dict:
    cfg = load_json(CONFIG_PATH, {})
    cfg["api_key"] = os.environ.get("ROBLOX_API_KEY") or cfg.get("api_key") or ""
    if not cfg["api_key"]:
        print(tr("api_prompt"))
        cfg["api_key"] = input("API key: ").strip()
    if not (cfg.get("user_id") or cfg.get("group_id")):
        who = input(tr("ask_who")).strip().lower()
        if who.startswith("g"):
            cfg["group_id"] = input(tr("ask_group")).strip()
        else:
            cfg["user_id"] = input(tr("ask_user")).strip()
    if not cfg["api_key"] or not (cfg.get("user_id") or cfg.get("group_id")):
        raise SystemExit(tr("need_ids"))
    CONFIG_PATH.write_text(json.dumps({**{k: v for k, v in cfg.items() if k in ("api_key", "user_id", "group_id")}, "lang": LANG}, indent=2), encoding="utf-8")
    return cfg


def creator_of(cfg: dict) -> dict:
    return {"groupId": str(cfg["group_id"])} if cfg.get("group_id") else {"userId": str(cfg["user_id"])}


# ----------------------------------------------------------------------------------------------- HTTP
def build_multipart(request_json: str, file_name: str, content: bytes, content_type: str):
    boundary = "----quixeldrop" + uuid.uuid4().hex
    parts = [
        f'--{boundary}\r\nContent-Disposition: form-data; name="request"\r\nContent-Type: application/json\r\n\r\n{request_json}\r\n'.encode(),
        (f'--{boundary}\r\nContent-Disposition: form-data; name="fileContent"; filename="{file_name}"\r\n'
         f"Content-Type: {content_type}\r\n\r\n").encode(),
        content,
        f"\r\n--{boundary}--\r\n".encode(),
    ]
    return b"".join(parts), f"multipart/form-data; boundary={boundary}"


def http(method: str, url: str, api_key: str, body: bytes | None = None, content_type: str | None = None, retries: int = 6):
    delay = RETRY_BASE
    for attempt in range(retries):
        req = urllib.request.Request(url, data=body, method=method)
        req.add_header("x-api-key", api_key)
        if content_type:
            req.add_header("Content-Type", content_type)
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                return json.loads(resp.read().decode("utf-8") or "{}")
        except urllib.error.HTTPError as exc:
            text = exc.read().decode("utf-8", "replace")[:400]
            if exc.code in (429, 500, 502, 503, 504) and attempt < retries - 1:
                time.sleep(delay)
                delay = min(delay * 2, 30)
                continue
            if exc.code in (401, 403):
                raise UploadError(f"HTTP {exc.code}: the API key was refused (needs 'Assets' Read+Write, and the right user/group). {text}")
            looks_like_quota = exc.code == 429 or bool(re.search(r"quota|limit|too many", text, re.I))
            raise UploadError(f"HTTP {exc.code}: {text}", quota=looks_like_quota)
        except (urllib.error.URLError, TimeoutError) as exc:
            if attempt < retries - 1:
                time.sleep(delay)
                delay = min(delay * 2, 30)
                continue
            raise UploadError(f"network error: {exc}")
    raise UploadError("too many retries")


def upload_asset(cfg: dict, path: Path, asset_type: str, content_type: str, display_name: str, cache: dict, timeout_s: float = 240) -> str:
    data = path.read_bytes()
    if len(data) > 20 * 1024 * 1024:
        raise UploadError(f"{path.name} is {len(data) // 1048576} MB; the Assets API accepts up to 20 MB per file")
    key = "|".join([hashlib.sha256(data).hexdigest(), json.dumps(creator_of(cfg), sort_keys=True), asset_type])
    if key in cache:
        return cache[key]

    request = json.dumps({
        "assetType": asset_type,
        "displayName": display_name[:50],
        "description": "Prepared by QuixelDrop for RayPartTracer",
        "creationContext": {"creator": creator_of(cfg)},
    })
    body, ctype = build_multipart(request, path.name, data, content_type)
    op = http("POST", f"{API_BASE}/assets/v1/assets", cfg["api_key"], body, ctype)
    op_path = op.get("path")
    if not op_path:
        raise UploadError("the answer had no operation path: " + json.dumps(op)[:300])

    deadline = time.time() + timeout_s
    wait = 1.0
    while time.time() < deadline:
        state = http("GET", f"{API_BASE}/assets/v1/{op_path}", cfg["api_key"])
        if state.get("done"):
            if "error" in state:
                err_text = json.dumps(state["error"])[:300]
                raise UploadError("Roblox refused the file: " + err_text, quota=bool(re.search(r"quota|limit|too many", err_text, re.I)))
            asset_id = (state.get("response") or {}).get("assetId")
            if not asset_id:
                path_field = (state.get("response") or {}).get("path", "")
                m = re.search(r"(\d+)$", path_field)
                asset_id = m.group(1) if m else None
            if not asset_id:
                raise UploadError("finished but no assetId: " + json.dumps(state)[:300])
            cache[key] = str(asset_id)
            CACHE_PATH.write_text(json.dumps(cache, indent=1), encoding="utf-8")
            return str(asset_id)
        time.sleep(wait)
        wait = min(wait * 1.5, 5)
    raise UploadError("timed out waiting for Roblox (moderation can be slow; run again, finished uploads are remembered)")


def upload_image(cfg: dict, path: Path, display_name: str, cache: dict) -> str:
    return upload_asset(cfg, path, "Image", "image/png" if path.suffix.lower() == ".png" else "image/jpeg", display_name, cache)


# ----------------------------------------------------------------------------------------------- mesh (FBX)
MESH_SIZE_LIMIT = 4 * 1024 * 1024  # heuristic: a binary FBX above this is usually over Roblox's triangle limit


def pick_fbx(source: Path, lod: int | None = None, ext: str = ".fbx") -> tuple[Path | None, str]:
    files = [p for p in sorted(source.rglob("*")) if p.is_file() and p.suffix.lower() == ext]
    if not files:
        return None, f"no {ext} next to the textures"
    others = [p for p in files if "high" not in p.stem.lower()]
    files = others or files
    by_lod: dict[int, Path] = {}
    for p in files:
        m = re.search(r"lod[_\s-]?(\d+)", p.stem.lower())
        if m:
            by_lod.setdefault(int(m.group(1)), p)
    if lod is not None:
        if lod in by_lod:
            return by_lod[lod], f"LOD{lod} as asked"
        return None, f"no LOD{lod} file (found: {', '.join(p.name for p in files)})"
    if by_lod:
        for n in sorted(by_lod):
            if by_lod[n].stat().st_size <= MESH_SIZE_LIMIT:
                return by_lod[n], f"LOD{n}: the most detailed one under {MESH_SIZE_LIMIT // 1048576} MB (size is only a guess of the triangle count)"
        n = max(by_lod)
        return by_lod[n], f"LOD{n}: the lowest detail there is (all are big, Roblox may refuse it)"
    small = [p for p in files if p.stat().st_size <= MESH_SIZE_LIMIT]
    pick = max(small, key=lambda p: p.stat().st_size) if small else min(files, key=lambda p: p.stat().st_size)
    return pick, "no LOD names; chosen by file size"


PLUGIN_MAX_TRIS = 100000  # the default of the "Max triangles" box in plugin/QuixelPbrSetup.lua (maxTrisValue): the TOTAL, the plugin cuts a bigger mesh into parts of 15000 (one EditableMesh holds at most 20000)


def count_obj_tris(path: Path) -> int:
    """Triangles in a .obj the way the plugin counts them: a face with N corners is a fan of N - 2 triangles."""
    total = 0
    with path.open("rb") as handle:
        for line in handle:
            if line[:2] == b"f ":
                total += max(0, len(line.split()) - 3)
    return total


def pick_obj(source: Path, lod: int | None = None, max_tris: int = PLUGIN_MAX_TRIS) -> tuple[Path | None, str]:
    """--plugin mode: the plugin refuses a mesh above its triangle limit, so choose by TRIANGLE COUNT (not by file size,
    which is only a rough guess for a binary .fbx). Most detailed .obj that fits; else the smallest one, with a warning."""
    files = [p for p in sorted(source.rglob("*")) if p.is_file() and p.suffix.lower() == ".obj"]
    if not files:
        return None, "no .obj next to the textures"
    files = [p for p in files if "high" not in p.stem.lower()] or files
    counts = {p: count_obj_tris(p) for p in files}
    if lod is not None:
        for p in files:
            m = re.search(r"lod[_\s-]?(\d+)", p.stem.lower())
            if m and int(m.group(1)) == lod:
                warn = "" if counts[p] <= max_tris else f"  WARNING: more than {max_tris}, raise 'Max triangles' in the plugin"
                return p, f"LOD{lod} as asked, {counts[p]} triangles{warn}"
        return None, f"no LOD{lod} file (found: {', '.join(p.name for p in files)})"
    fitting = [p for p in files if counts[p] <= max_tris]
    if fitting:
        best = max(fitting, key=lambda p: counts[p])
        return best, f"{counts[best]} triangles: the most detailed one within the plugin limit of {max_tris}"
    best = min(files, key=lambda p: counts[p])
    return best, (f"{counts[best]} triangles: the smallest .obj there is, ABOVE the plugin limit of {max_tris}; "
                  f"raise 'Max triangles' in the plugin or download a lower LOD in Quixel Bridge")


# ----------------------------------------------------------------------------------------------- tile size
def guess_tile_studs(source_dir: Path) -> tuple[float, str]:
    """Best effort: Megascans .json files often hold the scanned area, e.g. '2x2 m'. Falls back to 8 studs."""
    def walk(node):
        if isinstance(node, dict):
            label = " ".join(str(node.get(k, "")) for k in ("key", "name", "title")).lower()
            if re.search(r"scan\s*_?area", label):
                yield str(node.get("value", node.get("val", "")))
            for v in node.values():
                yield from walk(v)
        elif isinstance(node, list):
            for v in node:
                yield from walk(v)
        elif isinstance(node, str):
            pass

    for js in sorted(source_dir.glob("*.json")):
        data = load_json(js, None)
        if data is None:
            continue
        for value in walk(data):
            nums = [float(n) for n in re.findall(r"\d+(?:\.\d+)?", value)]
            if nums:
                metres = nums[0]
                if metres > 0:
                    return max(1.0, round(metres / STUD_METRES, 1)), f"from {js.name} ('{value.strip()}')"
    return float(DEFAULT_TILE_STUDS), "default (no scan size found)"


# ----------------------------------------------------------------------------------------------- rbxmx
def write_rbxmx(path: Path, asset: str, ids: dict, tile: float, model_id: str | None = None):
    def content(prop, key):
        if key not in ids:
            return ""  # no map of this kind: leave the property out
        return f'      <Content name="{prop}"><url>rbxassetid://{escape(str(ids[key]))}</url></Content>\n'

    xml = (
        '<roblox version="4">\n'
        '  <Item class="Folder" referent="RBX0">\n'
        f'    <Properties><string name="Name">{escape(asset)}_PBR</string></Properties>\n'
        '    <Item class="SurfaceAppearance" referent="RBX1">\n'
        '      <Properties>\n'
        '      <string name="Name">SurfaceAppearance</string>\n'
        + "".join(content(k, k) for k in ("ColorMap", "NormalMap", "RoughnessMap", "MetalnessMap"))
        + '      </Properties>\n'
        '    </Item>\n'
        '    <Item class="NumberValue" referent="RBX2">\n'
        f'      <Properties><string name="Name">PbrTileStuds</string><double name="Value">{tile}</double></Properties>\n'
        '    </Item>\n'
        + (
            '    <Item class="NumberValue" referent="RBX3">\n'
            f'      <Properties><string name="Name">ModelAssetId</string><double name="Value">{escape(str(model_id))}</double></Properties>\n'
            '    </Item>\n' if model_id else ""
        )
        + '  </Item>\n'
        '</roblox>\n'
    )
    path.write_text(xml, encoding="utf-8")


MAP_ORDER = ("ColorMap", "NormalMap", "RoughnessMap", "MetalnessMap")


def write_manual_pack(asset_dir: Path, asset: str, entry: dict, ids: dict, tile: float, model_id: str | None,
                      fbx: Path | None, fbx_why: str, reason: str):
    """Everything needed to finish by hand in Studio: template .rbxmx (known IDs only), _ids.txt, the .fbx, the steps."""
    asset_dir.mkdir(parents=True, exist_ok=True)
    write_rbxmx(asset_dir / f"{asset}_manual.rbxmx", asset, ids, tile, None)  # no ModelAssetId: no auto-build of a half-done template
    lines = [f"{k}={ids.get(k, '')}" for k in MAP_ORDER if k in entry["maps"]] + [f"Tile={tile}"]
    if model_id:
        lines.append(f"ModelAssetId={model_id}")
    (asset_dir / f"{asset}_ids.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")

    mesh_note = tr("mesh_none")
    if fbx is not None and not model_id:
        mesh_dir = asset_dir / "mesh"
        mesh_dir.mkdir(exist_ok=True)
        shutil.copy2(fbx, mesh_dir / fbx.name)
        mesh_note = f"mesh/{fbx.name}   ({fbx_why})"
    elif model_id:
        mesh_note = tr("mesh_uploaded", model_id=model_id)

    done = ", ".join(f"{k}={v}" for k, v in ids.items()) or tr("nothing_yet")
    images = "\n".join(f"      {Path(info['file']).name}" for info in entry["maps"].values())
    text = tr("manual_steps", asset=asset, reason=reason, done=done, images=images, mesh_note=mesh_note)
    (asset_dir / "MANUAL_STEPS.txt").write_text(text, encoding="utf-8")


# ----------------------------------------------------------------------------------------------- main
def write_rgba(src: Path, dst: Path) -> tuple[int, int]:
    """Raw pixels the plugin can read without a PNG/JPG decoder: 'RPT1', width, height (uint32 little endian), RGBA bytes."""
    with quixel_prep.Image.open(src) as image:  # Pillow, imported (and installed if needed) by quixel_prep
        image = image.convert("RGBA")
        width, height = image.size
        dst.write_bytes(b"RPT1" + struct.pack("<II", width, height) + image.tobytes())
    return width, height


def write_plugin_packs(manifest: list, out_root: Path, lod: int | None, no_mesh: bool, max_tris: int = PLUGIN_MAX_TRIS) -> int:
    """No API key: for every asset write <asset>_plugin/ with the .obj, the maps as .rgba and a .txt with the tile size."""
    problems = 0
    for entry in manifest:
        asset = entry["asset"]
        pack = out_root / asset / f"{asset}_plugin"
        pack.mkdir(parents=True, exist_ok=True)
        print(f"\n[{asset}]")
        for kind, info in entry["maps"].items():
            try:
                width, height = write_rgba(Path(info["file"]), pack / f"{asset}_{kind}.rgba")
                print(f"  {kind:13s} -> {asset}_{kind}.rgba ({width}x{height})")
            except Exception as exc:  # one bad map must not stop the rest
                print(f"  {kind:13s} FAILED: {exc}")
                problems += 1
        if not no_mesh:
            obj, why = pick_obj(Path(entry["source"]), lod, max_tris)
            if obj is None:
                print(tr("plugin_noobj"))
                problems += 1
            else:
                shutil.copy2(obj, pack / f"{asset}.obj")
                print(tr("plugin_mesh", name=obj.name, why=why))
        tile, why = guess_tile_studs(Path(entry["source"]))
        (pack / f"{asset}_info.txt").write_text(f"Tile={tile}\n", encoding="utf-8")
        print(f"  tile {tile} studs ({why})")
        print(tr("plugin_pack", folder=pack))
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folders", nargs="*", type=Path, help="Quixel folder(s); drag them onto QuixelDrop.bat")
    parser.add_argument("--max-size", type=int, default=1024)
    parser.add_argument("--manual", "--dry-run", dest="manual", action="store_true",
                        help="upload nothing: write the folder you finish by hand in Studio (no API key needed)")
    parser.add_argument("--yes", action="store_true", help="do not ask before uploading")
    parser.add_argument("--no-mesh", action="store_true", help="do not upload the .fbx (textures only)")
    parser.add_argument("--plugin", action="store_true",
                        help="NO API key: write <asset>_plugin/ (.obj + .rgba maps + .txt) that the Studio plugin reads and uploads itself")
    parser.add_argument("--lod", type=int, default=None, help="use this LOD number of the .fbx (default: automatic)")
    parser.add_argument("--max-tris", type=int, default=PLUGIN_MAX_TRIS, metavar="N",
                        help="with --plugin: pick the most detailed .obj with at most N triangles (default 100000 = the plugin's own total limit; the plugin cuts the mesh into parts)")
    parser.add_argument("--lang", default=None, metavar="CODE",
                        help="language of the questions, messages and MANUAL_STEPS.txt: any code that has a file in prep/lang "
                             "(en, th, es, pt, id, zh ...). Asked on the first run, then saved in config.json")
    parser.add_argument("--new-lang", default=None, metavar="CODE",
                        help="write prep/lang/CODE.json (a copy of the English text) so you can translate it, then exit")
    args = parser.parse_args()
    if args.new_lang:
        return new_lang_file(args.new_lang)
    resolve_lang(args.lang)

    if not args.folders:
        print(__doc__)
        folder = input("Folder path (or drag a folder here and press Enter): ").strip().strip('"')
        if not folder:
            return 1
        args.folders = [Path(folder)]

    failures = 0
    plugin_used = False
    quota_hit_any = False
    manual_assets: list[str] = []
    for folder in args.folders:
        if not folder.is_dir():
            print(f"[skip] not a folder: {folder}")
            failures += 1
            continue
        out_root = folder.parent / (folder.name + "_ready")
        print(f"\n=== {folder}\n    output: {out_root}")
        manifest, problems = quixel_prep.prepare(folder, out_root, args.max_size, jpg_color=True)
        failures += problems
        if not manifest:
            failures += 1
            continue

        if args.plugin:
            failures += write_plugin_packs(manifest, out_root, args.lod, args.no_mesh, args.max_tris)
            plugin_used = True
            continue

        meshes = {e["asset"]: ((None, "mesh skipped (--no-mesh)") if args.no_mesh else pick_fbx(Path(e["source"]), args.lod)) for e in manifest}
        total = sum(len(e["maps"]) for e in manifest) + sum(1 for m in meshes.values() if m[0])

        upload = not args.manual
        cfg: dict = {}
        cache: dict = {}
        if upload:
            cfg = get_config()
            cache = load_json(CACHE_PATH, {})
            if total > 10 and not args.yes:
                print(f"\nThis needs up to {total} uploads. Roblox upload quotas and eligibility depend on current Roblox rules and your account. "
                      f"Check the Creator Dashboard if an upload is refused. Already uploaded files are not sent again.")
                answer = input("Continue? (y = upload, m = only write the folder to finish by hand, n = stop): ").strip().lower()
                if answer in ("m", "manual"):
                    upload = False
                elif answer not in ("y", "yes"):
                    print("Stopped. The prepared files are in " + str(out_root))
                    continue

        quota_hit = False
        for entry in manifest:
            asset = entry["asset"]
            asset_dir = out_root / asset
            fbx, fbx_why = meshes[asset]
            ids: dict[str, str] = {}
            model_id: str | None = None
            complete = False
            reason = "upload was switched off (--manual)"
            print(f"\n[{asset}]")

            if upload and quota_hit:
                reason = "the upload limit was reached before this asset"
            elif upload:
                complete = True
                for kind, info in entry["maps"].items():
                    try:
                        ids[kind] = upload_image(cfg, Path(info["file"]), f"{asset}_{kind}", cache)
                        print(f"  {kind:13s} -> {ids[kind]}")
                    except UploadError as exc:
                        print(f"  {kind:13s} FAILED: {exc}")
                        failures += 1
                        complete = False
                        reason = f"{kind} could not be uploaded: {exc}"
                        if exc.quota:
                            quota_hit = quota_hit_any = True
                            break
                if complete and fbx is not None:
                    print(f"  mesh: {fbx.name} ({fbx_why})")
                    try:
                        model_id = upload_asset(cfg, fbx, "Model", "model/fbx", asset, cache)
                        print(f"  Model         -> {model_id}")
                    except UploadError as exc:
                        print(f"  Model         FAILED: {exc}")
                        failures += 1
                        complete = False
                        reason = f"the mesh could not be uploaded: {exc}"
                        if exc.quota:
                            quota_hit = quota_hit_any = True
                elif complete:
                    print(f"  mesh: {fbx_why}")

            tile, why = guess_tile_studs(Path(entry["source"]))
            if complete:
                write_rbxmx(asset_dir / f"{asset}.rbxmx", asset, ids, tile, model_id)
                lines = [f"{k}={ids[k]}" for k in MAP_ORDER if k in ids] + [f"Tile={tile}"]
                if model_id:
                    lines.append(f"ModelAssetId={model_id}")
                (asset_dir / f"{asset}_ids.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
                print(f"  tile {tile} studs ({why})")
                print(f"  Studio file: {asset_dir / (asset + '.rbxmx')}")
            else:
                write_manual_pack(asset_dir, asset, entry, ids, tile, model_id, fbx, fbx_why, reason)
                manual_assets.append(asset)
                print(f"  -> finish by hand: {asset_dir / 'MANUAL_STEPS.txt'}")

    if quota_hit_any:
        print(tr("quota_title"))
        print(tr("quota_limit"))
        print(tr("quota_remember"))
    if manual_assets:
        print(tr("manual_summary1", n=len(manual_assets)))
        print(tr("manual_summary2"))
    if plugin_used:
        print(tr("plugin_next"))
    else:
        print(tr("done1"))
        print(tr("done2"))
    print(tr("done_err") if failures else tr("done_ok"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
