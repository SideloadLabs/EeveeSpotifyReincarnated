#!/usr/bin/env python3

import os
import plistlib
import subprocess
import tempfile
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "Tools" / "strip-ipa.sh"


def write_plist(path, values):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("wb") as handle:
        plistlib.dump(values, handle)


with tempfile.TemporaryDirectory(prefix="eevee-strip-test.") as tmp:
    tmp = Path(tmp)
    payload = tmp / "Payload"
    spotify = payload / "Spotify.app"
    spotify.mkdir(parents=True)

    write_plist(
        spotify / "Info.plist",
        {
            "CFBundleIdentifier": "com.spotify.client",
            "CFBundleShortVersionString": "9.2.2",
        },
    )
    write_plist(
        spotify / "Watch" / "Info.plist",
        {
            "CFBundleIdentifier": "com.spotify.client.watchkitapp",
            "WKCompanionAppBundleIdentifier": "com.spotify.client",
        },
    )
    write_plist(
        spotify / "PlugIns" / "Spotify.appex" / "Info.plist",
        {"CFBundleIdentifier": "com.spotify.client.extension"},
    )

    ipa = tmp / "EeveeSpotify.ipa"
    with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in payload.rglob("*"):
            if path.is_file():
                archive.write(path, path.relative_to(tmp))

    subprocess.run([str(SCRIPT), str(ipa)], check=True)

    with zipfile.ZipFile(ipa) as archive:
        names = set(archive.namelist())

    assert not any("Watch" in name or "appex" in name for name in names), names

print("Strip IPA test passed")
