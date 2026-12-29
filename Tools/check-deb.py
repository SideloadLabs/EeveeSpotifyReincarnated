#!/usr/bin/env python3
"""Check that a built EeveeSpotify .deb can actually load, without a jailbroken device or a terminal.

    check-deb.py <package.deb>

Extracts EeveeSpotify.dylib, reads its load commands and verifies that every non-system library it needs
(`@rpath/EeveeSwiftProtobuf.framework/...`, Orion, ...) resolves, through one of its LC_RPATH entries or an
absolute path, to a file that ships inside the same package, and that all of them carry a code signature.
A dylib that cannot find or load a dependency is skipped silently by the tweak loader, which looks exactly
like "the deb does nothing".
"""
import io, lzma, gzip, bz2, os, struct, sys, tarfile

LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LOAD_UPWARD_DYLIB, LC_RPATH = 0xC, 0x80000018, 0x8000001F, 0x80000023, 0x8000001C
LC_BUILD_VERSION, LC_VERSION_MIN_IPHONEOS, LC_CODE_SIGNATURE = 0x32, 0x25, 0x1D
SYSTEM = ("/usr/lib/", "/System/Library/")
DEPENDS = ""
# Frameworks that are not bundled but come from a package named in the deb's Depends (installed by the
# package manager next to the tweak), so they must not count as missing.
EXTERNAL = {"Orion.framework": "dev.theos.orion", "CydiaSubstrate.framework": "mobilesubstrate", "libsubstrate": "mobilesubstrate", "libroothide": "roothide"}

def read_deb(path):
    data = open(path, "rb").read()
    assert data[:8] == b"!<arch>\n", "not a .deb (ar) archive"
    pos, files = 8, {}
    while pos < len(data):
        name = data[pos:pos+16].decode().strip().rstrip("/")
        size = int(data[pos+48:pos+58])
        files[name] = data[pos+60:pos+60+size]
        pos += 60 + size + (size & 1)
    global DEPENDS
    ctl = next((n for n in files if n.startswith("control.tar")), None)
    DEPENDS = ""
    if ctl and not ctl.endswith(".zst"):
        blob = files[ctl]
        blob = lzma.decompress(blob) if ctl.endswith(".xz") else gzip.decompress(blob) if ctl.endswith(".gz") else bz2.decompress(blob) if ctl.endswith(".bz2") else blob
        with tarfile.open(fileobj=io.BytesIO(blob)) as t:
            for m in t.getmembers():
                if m.name.lstrip("./") == "control":
                    for line in t.extractfile(m).read().decode(errors="replace").splitlines():
                        if line.startswith("Depends:"):
                            DEPENDS = line[len("Depends:"):].lower()
    member = next((n for n in files if n.startswith("data.tar")), None)
    if member is None: sys.exit("no data.tar member in the deb")
    blob = files[member]
    if member.endswith(".xz"): blob = lzma.decompress(blob)
    elif member.endswith(".gz"): blob = gzip.decompress(blob)
    elif member.endswith(".bz2"): blob = bz2.decompress(blob)
    elif member.endswith(".zst"): sys.exit("data.tar.zst: unpack with `zstd -d` first (python has no zstd)")
    tar = tarfile.open(fileobj=io.BytesIO(blob))
    return {m.name.lstrip("./"): tar.extractfile(m).read() for m in tar.getmembers() if m.isfile()}

def macho(d):
    if struct.unpack(">I", d[:4])[0] in (0xCAFEBABE, 0xCAFEBABF):
        off = struct.unpack(">5I", d[8:28])[2]; d = d[off:]
    ncmds, = struct.unpack("<I", d[16:20]); p = 32
    deps, rpaths, minos = [], [], None
    for _ in range(ncmds):
        cmd, size = struct.unpack("<II", d[p:p+8])
        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LOAD_UPWARD_DYLIB):
            off, = struct.unpack("<I", d[p+8:p+12])
            deps.append((d[p+off:p+size].split(b"\0")[0].decode(), cmd == LC_LOAD_WEAK_DYLIB))
        elif cmd == LC_RPATH:
            off, = struct.unpack("<I", d[p+8:p+12]); rpaths.append(d[p+off:p+size].split(b"\0")[0].decode())
        elif cmd == LC_BUILD_VERSION:
            v, = struct.unpack("<I", d[p+12:p+16]); minos = f"{v>>16}.{(v>>8)&255}"
        elif cmd == LC_VERSION_MIN_IPHONEOS:
            v, = struct.unpack("<I", d[p+8:p+12]); minos = f"{v>>16}.{(v>>8)&255}"
        p += size
    return deps, rpaths, minos

def is_signed(d):
    """True when every architecture in the file has a code signature."""
    slices = [0]
    if struct.unpack(">I", d[:4])[0] == 0xCAFEBABE:
        slices = [struct.unpack(">5I", d[8+20*i:28+20*i])[2] for i in range(struct.unpack(">I", d[4:8])[0])]
    for start in slices:
        ncmds, = struct.unpack("<I", d[start+16:start+20]); p = start + 32
        cmds = set()
        for _ in range(ncmds):
            cmd, size = struct.unpack("<II", d[p:p+8]); cmds.add(cmd); p += size
        if LC_CODE_SIGNATURE not in cmds: return False
    return True

def main(path):
    files = read_deb(path)
    dylibs = [n for n in files if n.endswith("EeveeSpotify.dylib")]
    if not dylibs: sys.exit("FAIL: EeveeSpotify.dylib is not in the package")
    dylib = dylibs[0]
    deps, rpaths, minos = macho(files[dylib])
    print(f"dylib: {dylib}\nminos: {minos}\nrpaths: {rpaths or 'NONE'}")
    # <jbroot> is whatever sits in front of Library/MobileSubstrate (the package's install prefix).
    prefix = dylib.split("Library/MobileSubstrate/")[0]
    loader_dir = os.path.dirname(dylib)
    problems = 0
    if not is_signed(files[dylib]):
        print("  NOT SIGNED     EeveeSpotify.dylib"); problems += 1
    for name, weak in deps:
        if name.startswith(SYSTEM) or name.startswith("@executable_path"):
            continue
        candidates = []
        if name.startswith("@rpath/"):
            tail = name[len("@rpath/"):]
            for rp in rpaths:
                if rp.startswith("@loader_path/.jbroot/"):   # RootHide: .jbroot is the jailbreak root
                    candidates.append(os.path.normpath(prefix + rp[len("@loader_path/.jbroot/"):] + "/" + tail))
                elif rp.startswith("@loader_path/"):
                    candidates.append(os.path.normpath(os.path.join(loader_dir, rp[len("@loader_path/"):], tail)))
                elif rp.startswith("/var/jb/"):
                    candidates.append(os.path.normpath(prefix + rp[len("/var/jb/"):] + "/" + tail))
                elif rp.startswith("/"):
                    candidates.append(os.path.normpath(rp.lstrip("/") + "/" + tail))
        elif name.startswith("@loader_path/.jbroot/"):
            candidates.append(os.path.normpath(prefix + name[len("@loader_path/.jbroot/"):]))
        elif name.startswith("@loader_path/"):
            candidates.append(os.path.normpath(os.path.join(loader_dir, name[len("@loader_path/"):])))
        elif name.startswith("/var/jb/"):
            candidates.append(os.path.normpath(prefix + name[len("/var/jb/"):]))
        elif name.startswith("/"):
            candidates.append(os.path.normpath(name.lstrip("/")))
        found = next((c for c in candidates if c in files), None)
        provider = next((pkg for key, pkg in EXTERNAL.items() if key in name), None)
        if not found and provider and (provider in DEPENDS or provider in ("mobilesubstrate", "roothide")):
            print(f"  {'ok (Depends)':14s} {name}  <- provided by {provider}")
            continue
        status = "ok" if found else ("weak, missing" if weak else "MISSING")
        if found and not is_signed(files[found]):
            status = "NOT SIGNED"; problems += 1
        print(f"  {status:14s} {name}")
        if not found and not weak and "CydiaSubstrate" not in name and "libsubstrate" not in name:
            problems += 1
    if problems:
        print(f"\nFAIL: {problems} dependency(ies) missing from the package or not signed; the tweak will not load.")
        sys.exit(1)
    print("\nOK: every bundled dependency resolves and is signed.")

main(sys.argv[1])
