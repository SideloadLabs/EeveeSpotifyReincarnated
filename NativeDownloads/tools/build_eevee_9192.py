"""Build the guarded Eevee/Pixie IPA for the active pixie_target profile.

The filename is retained for the existing project build entry point.
"""
import argparse
import hashlib
import json
import plistlib
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path
from zipfile import ZipFile

from patch_imports import patch as patch_audio_imports, add_dependency as add_companion_dependency
from patch_native_restrictions import patch as patch_limits, guard_header, limits_header, layout
from patch_key_request_mode import patch as patch_key_mode
from patch_native_trace import patch as patch_native_trace,header as native_trace_header
from patch_export import patch as patch_export
from strip_stale_signature import strip_stale_signature
from export_headers import headers as export_headers
from export_release_materials import notices, retain_relink_sources
from companion_build import build_companion
from signing_metadata import sign_preserving_entitlements
from patch_lyrics_offline_cache import patch as patch_lyrics_offline_cache
from patch_offline_backup_default import patch as patch_offline_backup_default
from patch_offline_access_default import patch as patch_offline_access_default

from pixie_target import PROFILE, ROOT, resolve_source, validate_sources
UUID = bytes.fromhex(PROFILE["uuid"])


def run(*command):
    subprocess.run([str(part) for part in command], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--eevee-dylib", type=Path, help="EeveeSpotify rebuilt from the local sources")
    parser.add_argument("--output", type=Path, help="Output IPA path")
    parser.add_argument("--generic", action="store_true",
        help="Pattern patches only; do not require a target profile, UUID or version match")
    args = parser.parse_args()
    validate_sources()
    source = args.ipa.resolve()
    eevee = args.eevee_dylib.resolve() if args.eevee_dylib else None
    if eevee:
        # The dylib from a .deb is unsigned; it is ad-hoc signed and validated below.
        if b"EeveePixieUpdateArtistDownloads" not in eevee.read_bytes():
            raise RuntimeError("The rebuilt EeveeSpotify lacks the Pixie artist controls")
    if not source.is_file():
        parser.error("Input IPA not found")
    if resolve_source("NativeRestrictionsPatch.h").read_text() != guard_header():
        raise RuntimeError("Native restriction header is out of sync")
    if resolve_source("OfflineLimits.h").read_text() != limits_header():
        raise RuntimeError("Offline limits header is out of sync")
    if not args.generic and resolve_source("NativeTracePatch.h").read_text() != native_trace_header():
        raise RuntimeError("Native trace header is out of sync")
    for name, expected in ({} if args.generic else export_headers()).items():
        if resolve_source(name).read_text() != expected:
            raise RuntimeError(f"Generated export header is out of sync: {name}")

    with ZipFile(source) as archive:
        info_name = "Payload/Spotify.app/Info.plist"
        info = plistlib.loads(archive.read(info_name))
        spotify_version = info.get("CFBundleShortVersionString")
        if not args.generic and spotify_version != PROFILE["spotify_version"]:
            raise RuntimeError(f"Expected Spotify {PROFILE['spotify_version']}")
        executable = "Payload/Spotify.app/Spotify"
        native = archive.read(executable)
        native_uuid = layout(native)[3]
        if not args.generic and native_uuid != UUID:
            raise RuntimeError("Unsupported Spotify executable UUID")
        if "Payload/Spotify.app/Frameworks/EeveeSpotify.dylib" not in archive.namelist():
            raise RuntimeError("Expected EeveeSpotify's EeveeSpotify.dylib")
        eevee_bytes = eevee.read_bytes() if eevee else archive.read("Payload/Spotify.app/Frameworks/EeveeSpotify.dylib")
    output = args.output.resolve() if args.output else ROOT.parent / "outputs" / \
        datetime.now().strftime("build-%Y%m%d-%H%M%S-%f") / f"Spotify-{spotify_version}-EeveeSpotify-Pixie-v{PROFILE['pixie_version']}.ipa"
    if output.exists():
        parser.error("Choose a new output folder; the output IPA already exists")

    if args.generic:
        patched = native
        patched, access_default = patch_offline_access_default(patched)
        patched, backup_default = patch_offline_backup_default(patched)
        patched, lyrics_cache = patch_lyrics_offline_cache(patched, spotify_version)
        patched, key = patch_key_mode(patched)
        patched, dependency = add_companion_dependency(patched)
        # Last of the cave users, so it takes padding nothing else claimed.
        patched, limits = patch_limits(patched)
        # Unknown code shapes are skipped, not fatal. Say so loudly: "::warning::" lines become
        # annotations on the GitHub Actions run, and are plain warnings in a local build.
        for label, result, effect in (
                ("Restriction guard", limits, "Pixie re-applies the 10000-track limit at runtime, but Spotify may lower it in between"),
                ("Key request mode (mov w2, #0)", key, "Spotify keeps its own key request argument 1"),
                ("Offline lyrics cache", lyrics_cache, "Native offline lyrics viewer keeps reading Spotify's in-memory cache and offline flag")):
            if not result.get("applied"):
                print(f"::warning::{label} not installed on Spotify {spotify_version}: {result.get('reason')}. {effect}.",
                      file=sys.stderr)
        patched, stale_bytes = strip_stale_signature(patched)
        audio = {}
        native_trace = {}
        export = {}
    else:
        patched, audio = patch_audio_imports(native)
        patched, key = patch_key_mode(patched)
        if not key.get("applied"):
            raise RuntimeError(f"Key request call site not patched: {key.get('reason')}")
        patched, native_trace = patch_native_trace(patched)
        patched, export = patch_export(patched)
        patched, lyrics_cache = patch_lyrics_offline_cache(patched, PROFILE["spotify_version"])
        patched, backup_default = patch_offline_backup_default(patched)
        patched, access_default = patch_offline_access_default(patched)
        # Last of the cave users, so it takes padding the trace and export observers left free.
        patched, limits = patch_limits(patched)
        if not limits.get("applied"):
            raise RuntimeError(f"Restriction guard not installed: {limits.get('reason')}")
        patched, stale_bytes = strip_stale_signature(patched)
        dependency = {"dependency": "not added; target build redirects imports", "added": False}
        key['implementation']='verified static observation boundary restores fixed w2=0 before the original indirect call'
        key['configuration_source']='verified_static_trace_argument'
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="eevee-9192-") as temporary:
        temporary = Path(temporary)
        staged_eevee = temporary / "EeveeSpotify.dylib"
        staged_eevee.write_bytes(eevee_bytes)
        run("codesign", "--force", "--sign", "-", "--timestamp=none", staged_eevee)
        run("codesign", "--verify", "--strict", staged_eevee)
        run("xcrun", "dyld_info", "-validate_only", staged_eevee)
        eevee = staged_eevee
        companion = temporary / "SpotifyAudioProbe.dylib"
        build_companion(companion, temporary)
        binary = temporary / "Spotify"
        binary.write_bytes(patched)
        binary.chmod(0o755)
        signing_metadata = sign_preserving_entitlements(binary, native, temporary / "Spotify.entitlements.plist")
        run("xcrun", "dyld_info", "-validate_only", binary)
        if not args.generic:
            imports = subprocess.check_output(["xcrun", "dyld_info", "-imports", str(binary)], text=True)
            for change in audio["changes"]:
                matches = [line for line in imports.splitlines() if change["symbol"] in line]
                if not matches or not all("SpotifyAudioProbe" in line for line in matches):
                    raise RuntimeError(f"Audio import not redirected: {change['symbol']}")
        with ZipFile(source) as original, ZipFile(output, "w", allowZip64=True) as result:
            for member in original.infolist():
                if member.filename == "Payload/Spotify.app/Frameworks/SpotifyAudioProbe.dylib":
                    continue
                replacement = binary.read_bytes() if member.filename == executable else eevee.read_bytes() if eevee and member.filename == "Payload/Spotify.app/Frameworks/EeveeSpotify.dylib" else original.read(member.filename)
                result.writestr(member, replacement)
            result.write(companion, "Payload/Spotify.app/Frameworks/SpotifyAudioProbe.dylib")
            for name, data in notices().items():
                result.writestr(name, data)

    with ZipFile(output) as check:
        if check.testzip() is not None:
            raise RuntimeError("IPA ZIP integrity check failed")
        with ZipFile(source) as original:
            changed = [item.filename for item in original.infolist()
                       if original.read(item.filename) != check.read(item.filename)]
            # The rebuild always ad-hoc signs whatever EeveeSpotify dylib it packages,
            # so that member differs even when no rebuilt dylib was passed.
            allowed = {executable, "Payload/Spotify.app/Frameworks/EeveeSpotify.dylib"}
            if args.generic and any(item.filename == "Payload/Spotify.app/Frameworks/SpotifyAudioProbe.dylib" for item in original.infolist()):
                allowed.add("Payload/Spotify.app/Frameworks/SpotifyAudioProbe.dylib")
            if args.generic and not set(changed) <= allowed:
                raise RuntimeError(f"Unexpected changed IPA entries: {changed}")
            if not args.generic and set(changed) != {executable, "Payload/Spotify.app/Frameworks/EeveeSpotify.dylib"}:
                raise RuntimeError(f"Unexpected changed IPA entries: {changed}")
            plugins = {name: hashlib.sha256(check.read(name)).hexdigest()
                       for name in original.namelist() if name.endswith('.dylib') and 'EeveeSpotify' not in name}
    from source_provenance import snapshot
    report = {"output": str(output), "sha256": hashlib.sha256(output.read_bytes()).hexdigest(),
                      "input": str(source), "input_sha256": hashlib.sha256(source.read_bytes()).hexdigest(),
                      "spotify_version": spotify_version, "pixie_version": PROFILE['pixie_version'],
                      "source_commit": subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT.parent,text=True).strip(),
                      "source_sha256_by_file": snapshot(), "changed_entries": changed,
                      "preserved_plugin_sha256": plugins,
                      "eevee_ui_artifact_sha256": hashlib.sha256(args.eevee_dylib.read_bytes()).hexdigest() if args.eevee_dylib else None,
                      "phone_runtime_tested": False,
                      "spotify_uuid": native_uuid.hex(), "audio_imports": audio,
                      "native_limits": limits, "key_request_mode": key, "native_observation": native_trace,
                      "offline_lyrics_cache": lyrics_cache,
                      "offline_backup_default": backup_default,
                      "offline_access_default": access_default,
                      "generic": args.generic, "companion_dependency": dependency,
                      "export_observation": export, "stale_signature_bytes_removed": stale_bytes, "relink_sources": retain_relink_sources(output),
                      "signing_metadata": signing_metadata}
    output.with_suffix('.build.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
