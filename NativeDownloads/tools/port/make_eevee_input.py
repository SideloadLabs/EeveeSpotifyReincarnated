"""Make an Eevee input IPA for a new Spotify version from a clean decrypted Spotify IPA and an existing
Eevee-injected IPA of an older version (the same injection, carried over).

Carried over: Eevee's frameworks and dylibs, EeveeSpotify.bundle, the alternate icon images and cyan.entitlements;
the Info.plist keys Eevee's injection changes; and the executable's load commands for the injected libraries
(copied verbatim and appended to the new executable's load commands). Everything else is the clean IPA.
usage: make_eevee_input.py <clean.ipa> <old-eevee.ipa> <out.ipa>
"""
import plistlib, struct, sys
from zipfile import ZipFile, ZIP_DEFLATED

APP = "Payload/Spotify.app/"
INJECTED_PREFIXES = [APP + p for p in ("EeveeSpotify.bundle/", "Frameworks/CydiaSubstrate.framework/",
                                       "Frameworks/Orion.framework/", "Frameworks/EeveeSwiftProtobuf.framework/")]
INJECTED_FILES = [APP + p for p in ("Frameworks/EeveeSpotify.dylib", "Frameworks/zxPluginsInject.dylib", "cyan.entitlements")]
INJECTED_DYLIBS = [b"@rpath/EeveeSwiftProtobuf.framework/EeveeSwiftProtobuf", b"@rpath/EeveeSpotify.dylib",
                   b"@rpath/zxPluginsInject.dylib"]
LC_LOAD_DYLIB = 0xC


def commands(data):
    ncmds, size = struct.unpack_from("<II", data, 16)
    offset = 32
    for _ in range(ncmds):
        cmd, length = struct.unpack_from("<II", data, offset)
        yield cmd, offset, length
        offset += length


def dylib_name(data, offset):
    name_offset = struct.unpack_from("<I", data, offset + 8)[0]
    return data[offset + name_offset:data.index(b"\0", offset + name_offset)]


def first_section_offset(data):
    first = len(data)
    for cmd, offset, _ in commands(data):
        if cmd == 0x19:
            for i in range(struct.unpack_from("<I", data, offset + 64)[0]):
                section_offset = struct.unpack_from("<I", data, offset + 72 + i * 80 + 48)[0]
                if section_offset:
                    first = min(first, section_offset)
    return first


def inject(new, old):
    assert struct.unpack_from("<I", new)[0] == 0xFEEDFACF, "expected a thin arm64 executable"
    existing = {dylib_name(new, o) for c, o, _ in commands(new) if c == LC_LOAD_DYLIB}
    carried = {dylib_name(old, o): old[o:o + n] for c, o, n in commands(old) if c == LC_LOAD_DYLIB}
    added = b"".join(carried[name] for name in INJECTED_DYLIBS if name not in existing)
    ncmds, size = struct.unpack_from("<II", new, 16)
    end = 32 + size
    if end + len(added) > first_section_offset(new) or any(new[end:end + len(added)]):
        raise ValueError("no free header space for the injected load commands")
    out = bytearray(new)
    out[end:end + len(added)] = added
    count = sum(1 for name in INJECTED_DYLIBS if name not in existing)
    struct.pack_into("<II", out, 16, ncmds + count, size + len(added))
    return bytes(out), count


def info(new_bytes, old_bytes):
    new, old = plistlib.loads(new_bytes), plistlib.loads(old_bytes)
    for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
        icons = dict(new.get(key, {}))
        icons["CFBundleAlternateIcons"] = old[key]["CFBundleAlternateIcons"]
        new[key] = icons
    schemes = new.setdefault("LSApplicationQueriesSchemes", [])
    schemes += [s for s in old.get("LSApplicationQueriesSchemes", []) if s not in schemes]
    if old.get("UISupportsDocumentBrowser"):
        new["UISupportsDocumentBrowser"] = True
    if "UIRequiredDeviceCapabilities" not in old:
        new.pop("UIRequiredDeviceCapabilities", None)
    return plistlib.dumps(new, fmt=plistlib.FMT_BINARY)


def main(clean_path, old_path, out_path):
    with ZipFile(clean_path) as clean, ZipFile(old_path) as old, ZipFile(out_path, "w", ZIP_DEFLATED, allowZip64=True) as out:
        old_info = plistlib.loads(old.read(APP + "Info.plist"))
        icon_files = {f for icons in (old_info["CFBundleIcons"], old_info["CFBundleIcons~ipad"])
                      for alt in icons["CFBundleAlternateIcons"].values() for f in alt["CFBundleIconFiles"]}
        def carried(name):
            if name in INJECTED_FILES or any(name.startswith(p) for p in INJECTED_PREFIXES):
                return True
            rest = name[len(APP):]
            return name.startswith(APP) and "/" not in rest and rest.endswith(".png") and \
                any(rest.startswith(icon + "@") or rest.startswith(icon + "~") for icon in icon_files)
        new_names = set(clean.namelist())
        executable, count = inject(clean.read(APP + "Spotify"), old.read(APP + "Spotify"))
        for item in clean.infolist():
            if item.filename.startswith(APP + "_CodeSignature/"):
                continue  # the build signs the patched executable itself, as in the older input
            data = clean.read(item.filename)
            if item.filename == APP + "Spotify":
                data = executable
            elif item.filename == APP + "Info.plist":
                data = info(data, old.read(item.filename))
            out.writestr(item, data)
        added = [item for item in old.infolist() if carried(item.filename) and item.filename not in new_names]
        for item in added:
            out.writestr(item, old.read(item.filename))
    print(f"wrote {out_path}: {count} load commands, {len(added)} carried entries")


if __name__ == "__main__":
    main(*sys.argv[1:4])
