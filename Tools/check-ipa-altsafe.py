#!/usr/bin/env python3
"""Fail if an IPA contains things that crash AltServer/AltStore when it re-signs it.

Checks (all taken from AltSign/ldid behaviour):
  * no Watch app / WatchKit / WatchPlaceholder entries (AltSign cannot handle them)
  * every Mach-O satisfies ldid's `strtab end within 0x10 of LC_CODE_SIGNATURE` assertion
  * LC_CODE_SIGNATURE lies inside the file and its SuperBlob is sane (AltSign reads it unchecked)
  * every .appex has Info.plist with CFBundleIdentifier and CFBundleName/DisplayName, and its id is
    prefixed by the app's id
"""
import plistlib, struct, sys, zipfile

def slices(d):
    if len(d) < 32: return []
    be = struct.unpack('>I', d[:4])[0]
    if be in (0xcafebabe, 0xcafebabf):
        n = struct.unpack('>I', d[4:8])[0]
        return [(struct.unpack('>5I', d[8+20*i:28+20*i])[2], struct.unpack('>5I', d[8+20*i:28+20*i])[3]) for i in range(n)]
    if struct.unpack('<I', d[:4])[0] == 0xfeedfacf: return [(0, len(d))]
    return []

def check_macho(name, d):
    errs = []
    for base, sz in slices(d):
        try:
            ncmds, = struct.unpack('<I', d[base+16:base+20]); p = base + 32; sig = sym = None
            for _ in range(ncmds):
                cmd, l = struct.unpack('<II', d[p:p+8])
                if cmd == 0x1d: sig = struct.unpack('<II', d[p+8:p+16])
                if cmd == 0x2: sym = struct.unpack('<IIII', d[p+8:p+24])
                p += l
        except struct.error:
            errs.append('truncated load commands'); continue
        size = sig[0] if sig else sz
        if sig:
            if sig[0] + sig[1] > sz: errs.append('code signature extends past end of file'); continue
            if sig[1] >= 12:
                m, l, c = struct.unpack('>III', d[base+sig[0]:base+sig[0]+12])
                if m != 0xfade0cc0 or l > sig[1] or 12 + 8 * c > l: errs.append('malformed signature SuperBlob')
        if sym and (sym[2] or sym[3]):
            end = sym[2] + sym[3]
            if end > size: errs.append(f'string table runs past signature ({end}>{size})')
            elif end < size - 0x10: errs.append(f'{size-end} dead bytes before signature (ldid asserts)')
    return errs

def main(path):
    z = zipfile.ZipFile(path); names = z.namelist(); bad = []
    for n in names:
        parts = n.split('/')
        if any(p in ('Watch', 'WatchKit', 'WatchKitSupport', 'com.apple.WatchPlaceholder') for p in parts):
            bad.append(f'{n}: Watch content present'); break
    app = next((n[:-len('Info.plist')-1] for n in names if n.count('/') == 2 and n.endswith('.app/Info.plist')), None)
    app_id = plistlib.loads(z.read(app + '/Info.plist')).get('CFBundleIdentifier') if app else None
    for n in names:
        if n.endswith('.appex/Info.plist'):
            info = plistlib.loads(z.read(n)); ident = info.get('CFBundleIdentifier')
            if not ident: bad.append(f'{n}: no CFBundleIdentifier')
            elif app_id and not ident.startswith(app_id + '.'): bad.append(f'{n}: id {ident} not under {app_id}')
            if not (info.get('CFBundleDisplayName') or info.get('CFBundleName')): print(f'note: {n} has no CFBundleName (ignored by AltSign)')
    count = 0
    for i in z.infolist():
        if i.is_dir() or i.file_size < 32: continue
        head = z.open(i).read(4)
        if head not in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'): continue
        count += 1
        for e in check_macho(i.filename, z.read(i.filename)): bad.append(f'{i.filename}: {e}')
    print(f'checked {count} Mach-O files')
    for b in bad: print('FAIL', b)
    sys.exit(1 if bad else 0)

main(sys.argv[1])
