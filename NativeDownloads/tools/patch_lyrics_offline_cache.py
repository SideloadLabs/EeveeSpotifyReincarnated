"""Read SQLite afresh on Spotify's native offline lyrics fetch path, any version.

The native LyricsRepository consults its in-memory cache *before* the offline
data source; external SQLite commits do not invalidate that cache. In the
already selected offline branch, skip only that cache lookup and fall through
to the native SQLite reader. Select this reader locally so audio synchronization
continues to receive the original Spotify configuration.

The branch is located by its instruction shape, not by address or UUID:

    ldrb wA, [xB, #net]      ; repository network state (1 = offline)
    <any>
    cmp  wA, #1
    b.ne online
    add  xC, xD, #imm        ; <- ENTRY: cache lookup starts here
    mov  x8, xC
    bl   cache getter
    mov  x0, xC
    bl   optional check
    cmp  w0, #1

  or, with the cache address computed twice instead of kept (Spotify 9.2.4/9.2.6):

    add  x8, xD, #imm        ; <- ENTRY
    bl   cache getter
    add  x0, xD, #imm
    bl   optional check
    cmp  w0, #1

  or, with the optional cached value loaded before the network-state branch and
  unpacked into locals before the optional check (Spotify 9.2.8/9.2.10):

    ldr  xS, [xF, #slot]     ; self
    ldrb wA, [xS, #net]      ; repository network state (1 = offline)
    <setup>
    cmp  wA, #1
    b.ne online
    <unpack/helper calls>    ; <- ENTRY: unpack starts here
    add  x0, xF, xIdx
    bl   optional check
    cmp  w0, #1

  followed in all forms by
    b.ne ...
    ldr  x8, [xE, #slot]     ; <- DESTINATION: isLyricsOfflineEnabled check
    ldrb w8, [x8, #flag]
    cmp  w8, #1
    b.ne ...

Verified unique on Spotify 9.1.90, 9.1.92, 9.1.98, 9.2.0 (9.2.0: 0x100813f30,
the address previously patched by hand), 9.2.2, 9.2.4, 9.2.6 (0x1036277b0,
second form), 9.2.8 (0x10a86a198) and 9.2.10 (0x105660b0c, third form). Not
present in 9.1.76/9.1.86, where the patch is skipped. Exactly one match is
required; otherwise nothing changes and the report says why. Only the cache
jump and the viewer's feature-flag load are changed.
"""
import argparse
import json
import struct
from pathlib import Path

MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_UUID = 0x1B
SHAPE_LENGTH = 15  # the longer form; the second form is one instruction shorter
ENTRY_INDEX = 4


def _commands(data):
    ncmds = struct.unpack_from("<I", data, 16)[0]
    offset = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, offset)
        yield cmd, offset
        offset += size


def _text_section(data):
    """(vmaddr, size, fileoff) of __TEXT,__text in a thin arm64 Mach-O, or None."""
    if len(data) < 32 or struct.unpack_from("<I", data, 0)[0] != MH_MAGIC_64:
        return None
    for cmd, offset in _commands(data):
        if cmd == LC_SEGMENT_64 and data[offset+8:offset+24].rstrip(b"\0") == b"__TEXT":
            nsects = struct.unpack_from("<I", data, offset + 64)[0]
            for index in range(nsects):
                section = offset + 72 + index * 80
                if data[section:section+16].rstrip(b"\0") == b"__text":
                    address, length, fileoff = struct.unpack_from("<QQI", data, section + 32)
                    if fileoff + length <= len(data):
                        return address, length, fileoff
    return None


def _uuid(data):
    for cmd, offset in _commands(data):
        if cmd == LC_UUID:
            return data[offset+8:offset+24].hex()
    return None


# Each decoder returns its operands, or None when the word is another instruction.
def _ldrb(word):
    return ((word >> 10) & 0xFFF, (word >> 5) & 31, word & 31) if (word & 0xFFC00000) == 0x39400000 else None


def _ldr_x(word):
    return (((word >> 10) & 0xFFF) * 8, (word >> 5) & 31, word & 31) if (word & 0xFFC00000) == 0xF9400000 else None


def _cmp_one(word):
    return (word >> 5) & 31 if (word & 0xFFFFFC1F) == 0x7100041F else None


def _b_ne(word):
    return (word & 0xFF00001F) == 0x54000001


def _add_imm(word):
    """(imm12, rn, rd) for unshifted 64-bit `add xd, xn, #imm12`, or None."""
    return ((word >> 10) & 0xFFF, (word >> 5) & 31, word & 31) if (word & 0xFFC00000) == 0x91000000 else None


def _add_reg(word):
    """(rn, rm, rd) for unshifted 64-bit `add xd, xn, xm`, or None."""
    return ((word >> 5) & 31, (word >> 16) & 31, word & 31) if (word & 0xFFE0FC00) == 0x8B000000 else None


def _mov_x(word):
    return ((word >> 16) & 31, word & 31) if (word & 0xFFE0FFE0) == 0xAA0003E0 else None


def _bl(word):
    return (word & 0xFC000000) == 0x94000000


def branch(source, destination):
    delta = destination - source
    if delta % 4 or not -(1 << 27) <= delta < (1 << 27):
        raise ValueError("Branch target out of range")
    return 0x14000000 | ((delta >> 2) & 0x3FFFFFF)


VIEWER_ENABLED = 0x52800028  # mov w8, #1, followed by the original cmp/b.ne


def _jump(destination_index):
    return branch(0, (destination_index - ENTRY_INDEX) * 4)


def _lookup(words, patched):
    """Index of the `cmp w0, #1` after the cache lookup, or None. `patched`: words[4] is our jump, so the
    entry instruction is gone and only the rest of the lookup can be checked."""
    entry = None if patched else _add_imm(words[ENTRY_INDEX])
    # Kept form: add xC, xD, #imm ; mov x8, xC ; bl ; mov x0, xC ; bl
    kept = _mov_x(words[5])
    if kept and kept[1] == 8 and (patched or (entry and entry[2] == kept[0])) and _bl(words[6]) \
            and _mov_x(words[7]) == (kept[0], 0) and _bl(words[8]):
        return 9
    # Recomputed form: add x8, xD, #imm ; bl ; add x0, xD, #imm ; bl
    again = _add_imm(words[6])
    if again and again[2] == 0 and (patched or (entry and entry[:2] == again[:2] and entry[2] == 8)) \
            and _bl(words[5]) and _bl(words[7]):
        return 8
    return None


def _shape(words, patched=False):
    """Match the classic offline branch at words[0]. Returns (fields, destination_index) or None."""
    first = _ldrb(words[0])
    if first is None or _cmp_one(words[2]) != first[2] or not _b_ne(words[3]):
        return None
    if not patched and _add_imm(words[ENTRY_INDEX]) is None:
        return None
    check = _lookup(words, patched)
    if check is None or _cmp_one(words[check]) != 0 or not _b_ne(words[check + 1]):
        return None
    destination = check + 2
    if patched and words[ENTRY_INDEX] != _jump(destination):
        return None
    slot, flag = _ldr_x(words[destination]), _ldrb(words[destination + 1])
    viewer_patched = patched and words[destination + 1] == VIEWER_ENABLED
    if slot is None or slot[2] != 8 or not (viewer_patched or (flag and flag[1:] == (8, 8))):
        return None
    if _cmp_one(words[destination + 2]) != 8 or not _b_ne(words[destination + 3]):
        return None
    return {"network_state_offset": hex(first[0]), "offline_flag_offset": hex(flag[0]) if flag else None}, destination


def _is_unpack_op(word):
    """True for the register/stack unpack and helper-call instructions between `b.ne online` and `add x0, xF, xIdx`."""
    return (_add_imm(word) is not None or _add_reg(word) is not None
            or _ldr_x(word) is not None or _mov_x(word) is not None or _bl(word))


def _preloaded_shape(words, destination_idx):
    """Match the pre-loaded optional unpack offline branch (Spotify 9.2.8+) whose `ldr x8, [xF, #slot]`
    sits at `destination_idx`. Returns (entry_idx, fields, already_patched) or None."""
    if destination_idx < 16:
        return None
    if words[destination_idx - 2] != 0x7100041F or not _b_ne(words[destination_idx - 1]):
        return None
    slot = _ldr_x(words[destination_idx])
    if slot is None or slot[2] != 8:
        return None
    flag = _ldrb(words[destination_idx + 1])
    viewer_patched = words[destination_idx + 1] == VIEWER_ENABLED
    if not (viewer_patched or (flag and flag[1:] == (8, 8))):
        return None
    if not _bl(words[destination_idx - 3]):
        return None
    add_opt = _add_reg(words[destination_idx - 4])
    if add_opt is None or add_opt[0] != slot[1] or add_opt[2] != 0:
        return None
    for cmp_idx in range(destination_idx - 6, max(destination_idx - 16, 2), -1):
        net_reg = _cmp_one(words[cmp_idx])
        if net_reg is None or not _b_ne(words[cmp_idx + 1]):
            continue
        entry_idx = cmp_idx + 2
        if entry_idx >= destination_idx - 4:
            continue
        expected_jump = branch(0, (destination_idx - entry_idx) * 4)
        entry_patched = words[entry_idx] == expected_jump
        if viewer_patched and not entry_patched:
            continue
        unpack_start = entry_idx + 1 if entry_patched else entry_idx
        unpack_slice = words[unpack_start:destination_idx - 4]
        if not unpack_slice or not any(_bl(w) for w in unpack_slice) or not all(_is_unpack_op(w) for w in unpack_slice):
            continue
        net_off = None
        for k in range(cmp_idx - 1, max(cmp_idx - 8, 0), -1):
            ldrb_net = _ldrb(words[k])
            if ldrb_net and ldrb_net[2] == net_reg:
                prev_ldr = _ldr_x(words[k - 1])
                if prev_ldr and prev_ldr[0] == slot[0] and prev_ldr[1] == slot[1] and prev_ldr[2] == ldrb_net[1]:
                    net_off = ldrb_net[0]
                    break
        if net_off is None:
            continue
        fields = {"network_state_offset": hex(net_off), "offline_flag_offset": hex(flag[0]) if flag else None}
        return entry_idx, fields, (entry_patched and viewer_patched)
    return None


def find(data):
    """Return (matches, already_patched_entries); (None, None) if not arm64 Mach-O.
    Each match: (entry, file_offset, fields, destination_index)."""
    section = _text_section(data)
    if section is None:
        return None, None
    address, length, fileoff = section
    count = length // 4
    words = struct.unpack_from("<%dI" % count, data, fileoff)
    matches, patched = [], []
    seen = set()
    for index in range(count - SHAPE_LENGTH + 1):
        if _b_ne(words[index + 3]):  # cheap filter before decoding the classic window
            window = words[index:index + SHAPE_LENGTH]
            entry = address + (index + ENTRY_INDEX) * 4
            found = _shape(window)
            if found:
                seen.add(entry)
                matches.append((entry, fileoff + (index + ENTRY_INDEX) * 4, *found))
                continue
            found = _shape(window, patched=True)
            if found and window[found[1] + 1] == VIEWER_ENABLED:
                seen.add(entry)
                patched.append(entry)
                continue
            elif found:
                seen.add(entry)
                matches.append((entry, fileoff + (index + ENTRY_INDEX) * 4, *found))
                continue
    for dest in range(16, count - 3):
        if words[dest + 2] != 0x7100051F or not _b_ne(words[dest + 3]):
            continue
        found = _preloaded_shape(words, dest)
        if not found:
            continue
        entry_idx, fields, is_patched = found
        entry = address + entry_idx * 4
        if entry in seen:
            continue
        seen.add(entry)
        if is_patched:
            patched.append(entry)
        else:
            matches.append((entry, fileoff + entry_idx * 4, fields, ENTRY_INDEX + (dest - entry_idx)))
    return matches, patched


def patch(data, spotify_version=None):
    """Patch the unique offline cache lookup. An unknown shape never raises: the
    executable is returned unchanged with the reason. Raises only for an
    executable that already carries this patch (the builder must start clean)."""
    report = {"applied": False, "spotify_version": spotify_version}
    matches, patched = find(data)
    if matches is None:
        report["reason"] = "not a thin arm64 Mach-O with __TEXT,__text"
        return data, report
    report["uuid"] = _uuid(data)
    if patched:
        raise ValueError("Native offline lyrics cache branch is already patched")
    if len(matches) != 1:
        report["reason"] = ("offline lyrics cache branch not found in this Spotify version" if not matches
                            else "offline lyrics cache branch is ambiguous (%d matches)" % len(matches))
        report["candidates"] = [hex(entry) for entry, _, _, _ in matches]
        return data, report
    entry, offset, fields, destination_index = matches[0]
    destination = entry + (destination_index - ENTRY_INDEX) * 4
    word = struct.pack("<I", branch(entry, destination))
    result = bytearray(data)
    old = bytes(result[offset:offset + 4])
    result[offset:offset + 4] = word
    flag_offset = offset + (destination_index + 1 - ENTRY_INDEX) * 4
    struct.pack_into("<I", result, flag_offset, VIEWER_ENABLED)
    report.update({"applied": True, "entry": hex(entry), "destination": hex(destination),
                   "file_offset": offset, "viewer_flag_file_offset": flag_offset, "old_bytes": old.hex(), "new_bytes": word.hex(), **fields,
                   "scope": "offline native lyrics fetch skips memory cache and reads native SQLite"})
    return bytes(result), report


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("executable", type=Path, help="decrypted Spotify executable")
    parser.add_argument("--output", type=Path, help="write the patched executable here")
    args = parser.parse_args()
    patched, report = patch(args.executable.read_bytes())
    if args.output and report["applied"]:
        args.output.write_bytes(patched)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
