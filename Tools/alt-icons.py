#!/usr/bin/env python3
"""Cross-platform replacement for Tools/alt-icons.sh (no PlistBuddy / sips needed).

    alt-icons.py <path.ipa>   build sized variants from Assets/AppIcon/sources and register them
                              as CFBundleAlternateIcons in the IPA's Info.plist (in place)
Requires Pillow.
"""
import os, plistlib, shutil, sys, tempfile, zipfile
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
ICON_DIR = ROOT / "Assets" / "AppIcon"
SRC_DIR = ICON_DIR / "sources"
SPECS = (("@2x", 120), ("@3x", 180), ("@2x~ipad", 152), ("~ipad", 76))


def build():
    if not SRC_DIR.is_dir():
        return
    for src in sorted(SRC_DIR.iterdir()):
        if src.suffix.lower() not in (".png", ".jpg", ".jpeg"):
            continue
        for suffix, px in SPECS:
            out = ICON_DIR / f"{src.stem}{suffix}.png"
            if out.exists():  # committed variants are kept as they are
                continue
            Image.open(src).convert("RGBA").resize((px, px), Image.LANCZOS).save(out, "PNG")
        print(f"[alt-icons] built {src.stem}")


def icon_names():
    return sorted(p.name[:-len("@2x.png")] for p in ICON_DIR.glob("*@2x.png") if "~ipad" not in p.name)


def register(info, names):
    for base in ("CFBundleIcons", "CFBundleIcons~ipad"):
        icons = info.get(base)
        if not isinstance(icons, dict):
            continue
        icons["CFBundleAlternateIcons"] = {
            n: {"CFBundleIconFiles": [n], "UIPrerenderedIcon": False} for n in names
        }


def patch_ipa(ipa):
    names = icon_names()
    if not names:
        print("[alt-icons] nothing to register")
        return
    ipa = Path(ipa).resolve()
    tmp = Path(tempfile.mkdtemp(suffix=".ipa"))
    out = tmp / ipa.name
    with zipfile.ZipFile(ipa) as zin:
        plist_name = next(n for n in zin.namelist() if n.count("/") == 2 and n.endswith(".app/Info.plist") and n.startswith("Payload/"))
        app = plist_name.rsplit("/", 1)[0]
        info = plistlib.loads(zin.read(plist_name))
        register(info, names)
        existing = {i.filename for i in zin.infolist()}
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9, allowZip64=True) as zout:
            for item in zin.infolist():
                if item.filename == plist_name:
                    zout.writestr(item, plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
                elif item.filename in {f"{app}/{p.name}" for p in ICON_DIR.glob("*.png")}:
                    continue  # replaced below
                else:
                    zout.writestr(item, zin.read(item.filename))
            for png in sorted(ICON_DIR.glob("*.png")):
                zout.write(png, f"{app}/{png.name}")
    shutil.move(out, ipa)
    shutil.rmtree(tmp, ignore_errors=True)
    print(f"[alt-icons] applied {len(names)} icon(s) to {app}")


if __name__ == "__main__":
    build()
    if len(sys.argv) > 1:
        patch_ipa(sys.argv[1])
