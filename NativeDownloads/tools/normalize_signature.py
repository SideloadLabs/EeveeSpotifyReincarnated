"""Drop stale signature data from the main executable of an assembled IPA, whatever step left it there.

cyan, ipapatch and similar tools re-sign the executable by appending a new signature, so the previous one
stays in front of it as dead bytes. AltServer/AltStore's ldid asserts that the string table ends within 0x10
bytes of the signature and crashes on such a binary. This cuts the dead bytes (strip_stale_signature) and
re-signs with the original entitlements. An executable that is already clean is copied unchanged.
"""
import argparse
import json
import shutil
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZipFile

from signing_metadata import sign_preserving_entitlements
from strip_stale_signature import strip_stale_signature


def normalize_ipa(source, output):
    if output.exists():
        raise ValueError("Choose a fresh output path")
    executable = "Payload/Spotify.app/Spotify"
    with ZipFile(source) as archive:
        original = archive.read(executable)
        stripped, removed = strip_stale_signature(original)
        if not removed:
            shutil.copyfile(source, output)
            return {"stale_signature_bytes_removed": 0}
        with tempfile.TemporaryDirectory(prefix="normalize-signature-") as temp:
            binary = Path(temp) / "Spotify"
            binary.write_bytes(stripped)
            binary.chmod(0o755)
            sign_preserving_entitlements(binary, original, Path(temp) / "entitlements.plist")
            subprocess.run(["xcrun", "dyld_info", "-validate_only", str(binary)], check=True)
            patched = binary.read_bytes()
        partial = output.with_suffix(".ipa.partial")
        with partial.open("xb") as target, ZipFile(target, "w") as result:
            for entry in archive.infolist():
                payload = patched if entry.filename == executable else archive.read(entry)
                result.writestr(entry, payload)
    with ZipFile(partial) as result:
        if result.testzip() is not None:
            raise ValueError("Failed IPA integrity check")
    partial.rename(output)
    return {"stale_signature_bytes_removed": removed}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    print(json.dumps(normalize_ipa(args.ipa, args.output), indent=2))
