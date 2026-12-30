"""Drop stale signature data from every Mach-O of an assembled IPA, whatever step left it there.

cyan, ipapatch and similar tools re-sign binaries by appending a new signature, so the previous one stays in
front of it as dead bytes. AltServer/AltStore's ldid asserts that the string table ends within 0x10 bytes of
the signature and crashes on such a binary. This cuts the dead bytes (strip_stale_signature) and re-signs with
the original entitlements. The main executable, app extensions, frameworks and dylibs are all handled; a file
that is already clean is copied unchanged, and one that cannot be repaired is left as it is (the Ubuntu job's
AltServer check then reports it).
"""
import argparse
import json
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from zipfile import ZipFile

from signing_metadata import sign_preserving_entitlements
from strip_stale_signature import strip_stale_signature

MAIN_EXECUTABLE = "Payload/Spotify.app/Spotify"
THIN_ARM64 = b"\xcf\xfa\xed\xfe"


def is_thin_macho(name, data):
    return (not name.endswith("/") and len(data) > 4096 and data[:4] == THIN_ARM64
            and struct.unpack_from("<I", data, 12)[0] in (2, 6, 8))  # executable, dylib, bundle


def repair(name, original, temp, sign=sign_preserving_entitlements, validate=True):
    """Return (new bytes or None when nothing had to change, bytes removed)."""
    try:
        stripped, removed = strip_stale_signature(original)
    except (ValueError, struct.error) as error:
        print(f"note: {name} left unchanged ({error})", file=sys.stderr)
        return None, 0
    if not removed:
        return None, 0
    binary = Path(temp) / "binary"
    binary.write_bytes(stripped)
    binary.chmod(0o755)
    sign(binary, original, Path(temp) / "entitlements.plist")
    if validate and name == MAIN_EXECUTABLE:
        subprocess.run(["xcrun", "dyld_info", "-validate_only", str(binary)], check=True)
    return binary.read_bytes(), removed


def normalize_ipa(source, output, sign=sign_preserving_entitlements, validate=True):
    if output.exists():
        raise ValueError("Choose a fresh output path")
    repaired = {}
    with ZipFile(source) as archive, tempfile.TemporaryDirectory(prefix="normalize-signature-") as temp:
        for entry in archive.infolist():
            if entry.is_dir() or entry.file_size < 4096 or not entry.filename.startswith("Payload/"):
                continue
            with archive.open(entry) as stream:
                if stream.read(4) != THIN_ARM64:
                    continue
            data = archive.read(entry)
            if not is_thin_macho(entry.filename, data):
                continue
            fixed, removed = repair(entry.filename, data, temp, sign, validate)
            if fixed is not None:
                repaired[entry.filename] = (fixed, removed)
        if not repaired:
            shutil.copyfile(source, output)
            return {"stale_signature_bytes_removed": 0, "files": {}}
        partial = output.with_suffix(".ipa.partial")
        with partial.open("xb") as target, ZipFile(target, "w") as result:
            for entry in archive.infolist():
                payload = repaired[entry.filename][0] if entry.filename in repaired else archive.read(entry)
                result.writestr(entry, payload)
    with ZipFile(partial) as result:
        if result.testzip() is not None:
            raise ValueError("Failed IPA integrity check")
    partial.rename(output)
    files = {name: removed for name, (_, removed) in repaired.items()}
    return {"stale_signature_bytes_removed": sum(files.values()), "files": files}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    print(json.dumps(normalize_ipa(args.ipa, args.output), indent=2))
