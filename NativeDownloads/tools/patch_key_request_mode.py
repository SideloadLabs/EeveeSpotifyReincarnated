"""Make Spotify request offline keys with argument 0 ("mov w2, #0" at the verified call site).

A profiled build writes that one instruction at the profile's call site after checking the UUID and
the surrounding code window. A build without a profile finds the same window by its instruction
shape (generic_static_patch). Nothing is added to the executable and nothing changes at runtime.

The dlsym stub check below is shared by the trace and export patches, whose observers resolve
SpotifyAudioProbe through dlsym.
"""
import struct
import json
from pathlib import Path

from patch_native_restrictions import UUID, layout

from pixie_target import native_address, native_bytes

CALL_SITE = native_address("call_site")
WINDOW = native_address("window")
ORIGINAL = native_bytes("window_original")
DLSYM_STUB = native_address("dlsym_stub")


def _offset(segments, address, size):
    for name, vm, _, fileoff, filesize, protection in segments:
        if name == b'__TEXT' and vm <= address and address + size <= vm + filesize and protection & 5 == 5:
            return fileoff + address - vm
    raise ValueError('Expected executable file-backed text')


def _verify_dlsym_binding(data):
    cursor = 32
    symtab = dysym = stubs = None
    for _ in range(struct.unpack_from('<I', data, 16)[0]):
        command, length = struct.unpack_from('<II', data, cursor)
        if command == 2:
            symtab = struct.unpack_from('<IIII', data, cursor + 8)
        elif command == 0xB:
            dysym = struct.unpack_from('<IIIIIIIIIIIIIIIIII', data, cursor + 8)
        elif command == 0x19:
            for index in range(struct.unpack_from('<I', data, cursor + 64)[0]):
                section = cursor + 72 + index * 80
                if data[section:section + 16].split(b'\0')[0] == b'__stubs':
                    address, size = struct.unpack_from('<QQ', data, section + 32)
                    first, width = struct.unpack_from('<II', data, section + 68)
                    if address <= DLSYM_STUB < address + size:
                        stubs = (address, first, width)
        cursor += length
    if not symtab or not dysym or not stubs:
        raise ValueError('Cannot verify dlsym import binding')
    address, first, width = stubs
    if width != 12 or (DLSYM_STUB - address) % width:
        raise ValueError('dlsym stub layout changed')
    index = struct.unpack_from('<I', data, dysym[12] + 4 * (first + (DLSYM_STUB - address) // width))[0]
    if index >= symtab[1]:
        raise ValueError('dlsym indirect symbol index invalid')
    string = symtab[2] + struct.unpack_from('<I', data, symtab[0] + 16 * index)[0]
    if data[string:data.index(b'\0', string)] != b'_dlsym':
        raise ValueError('Expected dlsym stub is bound to another symbol')


def patch(data):
    _, _, segments, uuid = layout(data)
    if uuid != UUID:
        raise ValueError('Unsupported Spotify UUID')
    at = _offset(segments, WINDOW, len(ORIGINAL))
    if data[at:at + len(ORIGINAL)] != ORIGINAL:
        raise ValueError(f'Key requester code differs at {WINDOW:#x}')
    out = bytearray(data)
    struct.pack_into('<I', out, _offset(segments, CALL_SITE, 4), 0x52800002)
    return bytes(out), {'caller': hex(CALL_SITE), 'original_mode': 1, 'initial_mode': 0,
        'implementation': 'direct mov w2, #0', 'native_callbacks_and_persistence_unchanged': True}


def generic_static_patch(data):
    """Set the key-request argument to zero by its code shape, not a version profile.

    The guarded code windows in the target profiles are catalogues of known
    instruction shapes. Search the executable for any of them; if exactly one
    occurs, the call site is at its declared delta and can be changed to
    ``mov w2, #0``. No UUID or absolute address is used.
    """
    patterns = {}
    target_dir = Path(__file__).resolve().parents[1] / "targets"
    for profile_path in sorted(target_dir.glob("spotify-*.json")):
        try:
            native = json.loads(profile_path.read_text()).get("native", {})
            pattern = bytes.fromhex(native["window_original"])
            delta = int(native["call_site"], 16) - int(native["window"], 16)
        except (KeyError, TypeError, ValueError, json.JSONDecodeError):
            continue
        patterns.setdefault(pattern, set()).add(delta)
    matches = []
    for pattern, deltas in patterns.items():
        if len(deltas) != 1:
            continue
        delta = next(iter(deltas))
        start = 0
        while True:
            offset = data.find(pattern, start)
            if offset < 0:
                break
            matches.append((offset, delta))
            start = offset + 1
    if len(matches) != 1:
        return data, {"applied": False, "reason": "the key-request call-site shape is missing or ambiguous (%d)" % len(matches)}
    offset, delta = matches[0]
    call_site = offset + delta
    if call_site + 4 > len(data):
        return data, {"applied": False, "reason": "the key-request call site is outside the executable"}
    old = struct.unpack_from("<I", data, call_site)[0]
    if old == 0x52800002:
        return data, {"applied": True, "already_applied": True, "caller_file_offset": call_site}
    if old != 0x52800022:
        return data, {"applied": False, "reason": "unexpected instruction at the key-request call site: 0x%08x" % old}
    result = bytearray(data)
    struct.pack_into("<I", result, call_site, 0x52800002)
    return bytes(result), {"applied": True, "caller_file_offset": call_site,
        "original_mode": 1, "initial_mode": 0,
        "implementation": "direct mov w2, #0; pattern-located call site, no address or UUID"}
