"""Make the core's automatic Offline access default an explicit on, any version.

At launch, while Offline Backup is on and enough keys are cached, the core fills in Offline access the user never set:
it copies core-offline.offline_playable_cache_allow_default (the server sends false) and marks it automatic. Whether
the core keeps the offline device token then depends on that switch only, not on the downloads: off means it returns
the token and removes every download (seen updating 9.2.2 -> 9.2.6). Turning the default on does not help either: an
automatic request is refused by the server (7028) with the same result. Spotify's own switch, turned on by hand, is
granted. This patch makes the core's default exactly that: on, not automatic, before any token decision. A switch the
user turned off is not automatic, so the core leaves it alone.

The block is located by shape, not by address or field offset (S = the object, T = a scratch register):

    A: ldrb wT, [xS, #DEFAULT]          set but automatic and off: copy the default again
       strb wT, [xS, #VALUE]
       b    C
    B: ldrb wT, [xS, #DEFAULT]          never set: value = default, automatic = 1
       orr  wT, wT, #0x100
       [ldr xP, [sp, #...]]             (9.2.2 reloads the field's address)
       strh wT, [xP]                    value and automatic
       mov  wT, #1
       strb wT, [xS, #VALUE + 2]        set
    C: mov  wT, #2
       str  wT, [xS, #VALUE + 3]        reason (9.2.10: str wT, [xQ], with add xQ, xS, #VALUE + 3 earlier)

A becomes `b B`; in B the ldrb becomes `mov wT, #1` and the orr a nop, so both paths store value 1, automatic 0.
Exactly one block must match, otherwise nothing changes and the report says why. Verified on Spotify 9.2.2, 9.2.6
and 9.2.10.
"""
import argparse
import json
import struct
from array import array
from pathlib import Path

from patch_lyrics_offline_cache import _text_section, _uuid

NOP = 0xD503201F
# How far back the add that 9.2.10 uses for the reason's address may be: 0x780 bytes before the block there.
FIELD_ADDRESS_WINDOW = 4096


def _ldrb(word):
    return ((word >> 10) & 0xFFF, (word >> 5) & 31, word & 31) if (word & 0xFFC00000) == 0x39400000 else None


def _strb(word):
    return ((word >> 10) & 0xFFF, (word >> 5) & 31, word & 31) if (word & 0xFFC00000) == 0x39000000 else None


def _str_w(word):
    return (((word >> 10) & 0xFFF) * 4, (word >> 5) & 31, word & 31) if (word & 0xFFC00000) == 0xB9000000 else None


def _movz_w(word):
    """(value, register) of movz wD, #imm16 without a shift, or None."""
    return ((word >> 5) & 0xFFFF, word & 31) if (word & 0xFFE00000) == 0x52800000 else None


def _branch(word, pc):
    if (word & 0xFC000000) != 0x14000000:
        return None
    delta = word & 0x3FFFFFF
    if delta & (1 << 25):
        delta -= 1 << 26
    return pc + delta * 4


def _b(source, destination):
    delta = destination - source
    if delta % 4 or not -(1 << 27) <= delta < (1 << 27):
        raise ValueError("Branch target out of range")
    return 0x14000000 | ((delta >> 2) & 0x3FFFFFF)


def _stores_reason(words, index, field, obj, register):
    """str wT, [xS, #field], or str wT, [xQ] with add xQ, xS, #field shortly before (Spotify 9.2.10)."""
    store = _str_w(words[index])
    if not store or store[2] != register:
        return False
    if store[:2] == (field, obj):
        return True
    address = store[1]
    if store[0] or address in (obj, register, 31):
        return False
    add = 0x91000000 | field << 10 | obj << 5 | address
    return field < 0x1000 and add in words[max(0, index - FIELD_ADDRESS_WINDOW):index]


def _match(words, index, base):
    """Patch words for the block whose B path has its orr at index, or None. Each: (word index, new word)."""
    orr = words[index]
    register = orr & 31
    if (orr & 0xFFFFFC00) != 0x32180000 or (orr >> 5) & 31 != register or index < 4:
        return None
    load = _ldrb(words[index - 1])
    if not load or load[2] != register:
        return None
    default, obj, _ = load
    if obj == register:
        return None
    position = index + 1
    pointer = None
    if (words[position] & 0xFFC003E0) == 0xF94003E0:  # ldr xP, [sp, #...]
        pointer = words[position] & 31
        position += 1
    store = words[position]
    if (store & 0xFFFFFC00) != 0x79000000 or store & 31 != register or (pointer is not None and (store >> 5) & 31 != pointer):
        return None
    if _movz_w(words[position + 1]) != (1, register):
        return None
    has = _strb(words[position + 2])
    if not has or has[1:] != (obj, register):
        return None
    value = has[0] - 2
    joined = position + 3
    if _movz_w(words[joined]) != (2, register) or not _stores_reason(words, joined + 1, value + 3, obj, register):
        return None
    # Path A, just before B: ldrb the default, strb it into the value, b C.
    if _branch(words[index - 2], base + (index - 2) * 4) != base + joined * 4:
        return None
    if _strb(words[index - 3]) != (value, obj, register) or _ldrb(words[index - 4]) != (default, obj, register):
        return None
    return [(index - 4, _b(base + (index - 4) * 4, base + (index - 1) * 4)),
            (index - 1, 0x52800020 | register),
            (index, NOP)]


def find(data):
    """Returns (changes, reason). Each change: (word index, old word, new word); indexes count from __text."""
    text = _text_section(data)
    if not text:
        return None, "not a thin arm64 Mach-O with __TEXT,__text"
    base, length, fileoff = text
    words = array("I", data[fileoff:fileoff + length - length % 4])
    matches = []
    for index, word in enumerate(words):
        if (word & 0xFFFFFC00) == 0x32180000:
            changes = _match(words, index, base)
            if changes:
                matches.append([(i, words[i], new) for i, new in changes])
    if len(matches) != 1:
        return [], "the automatic Offline access default is missing or ambiguous (%d)" % len(matches)
    return matches[0], None


def patch(data):
    """Store an explicit on wherever the core fills in Offline access by itself. An unknown shape never raises: the
    executable is returned unchanged with the reason."""
    report = {"applied": False}
    changes, reason = find(data)
    if not changes:
        report["reason"] = reason
        return data, report
    base, _, fileoff = _text_section(data)
    report["uuid"] = _uuid(data)
    result = bytearray(data)
    sites = []
    for index, old, new in changes:
        offset = fileoff + index * 4
        result[offset:offset + 4] = struct.pack("<I", new)
        sites.append({"file_offset": offset, "address": hex(base + index * 4),
                      "old_bytes": struct.pack("<I", old).hex(), "new_bytes": struct.pack("<I", new).hex()})
    report.update({"applied": True, "sites": sites,
                   "scope": "the core's automatic Offline access default is an explicit on"})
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
