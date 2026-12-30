#!/usr/bin/env python3
"""Rewrite an IPA from scratch (never `zip` onto the old archive, which keeps stale entries).

    ipa-edit.py <ipa> [--strip-watch] [--strip-appex] [--add-appex DIR_OF_APPEX]
"""
import argparse, os, shutil, sys, tempfile, zipfile
from pathlib import Path

WATCH = ("Watch", "WatchKit", "WatchKitSupport", "com.apple.WatchPlaceholder")

def is_watch(name):
    return any(p in WATCH for p in name.split("/"))

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ipa"); ap.add_argument("--strip-watch", action="store_true"); ap.add_argument("--strip-appex", action="store_true"); ap.add_argument("--add-appex")
    a = ap.parse_args()
    ipa = Path(a.ipa).resolve(); tmp = Path(tempfile.mkdtemp()); out = tmp / ipa.name
    with zipfile.ZipFile(ipa) as zin:
        app = next(n[:-len("/Info.plist")] for n in zin.namelist() if n.count("/") == 2 and n.endswith(".app/Info.plist"))
        new_prefix = f"{app}/PlugIns/{Path(a.add_appex).name}/" if a.add_appex else None
        removed = 0
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9, allowZip64=True) as zout:
            for item in zin.infolist():
                if a.strip_watch and is_watch(item.filename): removed += 1; continue
                if a.strip_appex and (".appex/" in item.filename or item.filename.startswith((f"{app}/PlugIns/", f"{app}/Extensions/"))): removed += 1; continue
                if new_prefix and item.filename.startswith(new_prefix): continue
                zout.writestr(item, zin.read(item.filename))
            if a.add_appex:
                src = Path(a.add_appex)
                for f in sorted(src.rglob("*")):
                    arc = new_prefix + f.relative_to(src).as_posix()
                    if f.is_dir(): continue
                    zi = zipfile.ZipInfo(arc); zi.compress_type = zipfile.ZIP_DEFLATED
                    zi.external_attr = (f.stat().st_mode & 0xFFFF) << 16
                    zout.writestr(zi, f.read_bytes())
    shutil.move(out, ipa); shutil.rmtree(tmp, ignore_errors=True)
    print(f"[ipa-edit] removed {removed} entries" + (f", added {Path(a.add_appex).name}" if a.add_appex else ""))

main()
