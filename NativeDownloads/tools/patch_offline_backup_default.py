"""Turn the core's Offline Backup switch on by default, any version.

Eevee sets core-offline.offline_playable_cache in the remote configuration, but the core reads a fetched
configuration only at its next launch: the first launch of a fresh install runs on the built-in default (off),
so Offline access cannot be turned on until a relaunch. This patch makes the built-in default on.

The default is located by shape, not by address or UUID:

    "core-offline\\0offline_playable_cache\\0"      the flag's scope and name strings (9.2.10: no NUL before them)
    fragment:  adrp x3 ; add x3, x3, name ...     an outlined fragment that loads the name (and the scope) and returns
    call site: bl fragment ; bl H                 H = movz w5, #0 ; b T   (T registers or reads a bool flag)
    twin:      H1 = movz w5, #1 ; b T             an existing default-true twin of H for the same T

Every call site's `bl H` becomes `bl H1`. Every call site must have that shape and a twin, otherwise nothing
changes and the report says why. The nearest twin in branch range is used. Verified on Spotify 9.2.2, 9.2.4, 9.2.6
and 9.2.8 (two call sites: registration and read).

Spotify 9.2.10 has no such call site. Each of the two name loads ends in a tail branch to the default:

    fragment:  adrp x1 ; add x1, scope ; adrp x3 ; add x3, x3, name ; b H
    H:         movz w2, #12 ; movz w4, #22 ; movz w5, #0 ; b T     (the scope's and the name's lengths)

No default-true twin with those lengths exists, so `b H` goes to a copy of H with movz w5, #1 in zero-filled
__TEXT padding, found as the restriction guard finds its own. Every name load must have that shape, otherwise
nothing changes.
"""
import argparse
import json
import re
import struct
from array import array
from pathlib import Path

from patch_lyrics_offline_cache import _commands, _text_section, _uuid

LC_SEGMENT_64 = 0x19
NAME = b"core-offline\0offline_playable_cache\0"
NAME_OFFSET = len(b"core-offline\0")
MOVZ_W5_0 = 0x52800005
MOVZ_W5_1 = 0x52800025
MOVZ_MASK = 0xFFE0001F  # movz wD, #imm16 without a shift, any immediate
MOVZ_W2 = 0x52800002
MOVZ_W4 = 0x52800004
RET = 0xD65F03C0
STUB_SIZE = 16


def _segments(data):
    for cmd, offset in _commands(data):
        if cmd == LC_SEGMENT_64:
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", data, offset + 24)
            if filesize:
                yield vmaddr, fileoff, filesize


def _address(data, fileoff):
    for vmaddr, start, size in _segments(data):
        if start <= fileoff < start + size:
            return vmaddr + fileoff - start
    return None


def _branch_target(word, pc):
    """Destination of b/bl at pc, or None for another instruction."""
    if (word & 0x7C000000) != 0x14000000:
        return None
    delta = word & 0x3FFFFFF
    if delta & (1 << 25):
        delta -= 1 << 26
    return pc + delta * 4


def _bl(source, destination):
    return 0x80000000 | _b(source, destination)


def _b(source, destination):
    delta = destination - source
    if delta % 4 or not -(1 << 27) <= delta < (1 << 27):
        raise ValueError("Branch target out of range")
    return 0x14000000 | ((delta >> 2) & 0x3FFFFFF)


def _offset(data, address):
    for vmaddr, start, size in _segments(data):
        if vmaddr <= address < vmaddr + size:
            return start + address - vmaddr
    return None


def _adrp_page(word, pc):
    """(register, page) of an adrp, or None."""
    if (word & 0x9F000000) != 0x90000000:
        return None
    imm = ((word >> 5) & 0x7FFFF) << 2 | (word >> 29) & 3
    if imm & (1 << 20):
        imm -= 1 << 21
    return word & 31, (pc & ~0xFFF) + (imm << 12)


def find(data):
    """Returns (sites, reason). Each site is a dict: kind "call" (bl H at address goes to the twin) or "tail"
    (b H at address goes to a stub, movz w5, #1 in place of H's movz w5, #0, then b target)."""
    text = _text_section(data)
    if not text:
        return None, "not a thin arm64 Mach-O with __TEXT,__text"
    base, length, fileoff = text
    words = array("I", data[fileoff:fileoff + length - length % 4])
    def word_at(address):
        index = (address - base) // 4
        return words[index] if 0 <= index < len(words) else None

    position = data.find(NAME)
    if position < 0 or data.find(NAME, position + 1) >= 0:
        return [], "the flag's name is missing or not unique"
    name = _address(data, position + NAME_OFFSET)
    # add x3, x3, #lo12(name), preceded within the fragment by adrp x3, page(name).
    add = struct.pack("<I", 0x91000063 | ((name & 0xFFF) << 10))
    loads = []
    for match in re.finditer(re.escape(add), data[fileoff:fileoff + length]):
        if match.start() % 4:
            continue
        index = match.start() // 4
        for back in range(1, 4):
            page = _adrp_page(words[index - back], base + (index - back) * 4) if index >= back else None
            if page == (3, name & ~0xFFF):
                loads.append(index)
                break
    if not loads:
        return [], "the flag's name is never loaded"
    tails = [_tail_site(words, base, word_at, index) for index in loads]
    if all(tails):
        return [dict(site, file_offset=fileoff + (site["address"] - base)) for site in tails], None
    if any(tails):
        return [], "the flag's name loads have mixed shapes"
    return _call_sites(words, base, fileoff, word_at, loads)


def _tail_site(words, base, word_at, index):
    """Spotify 9.2.10: the name load followed by b H, H = movz w2 ; movz w4 ; movz w5, #0 ; b T. Or None."""
    address = base + (index + 1) * 4
    word = words[index + 1] if index + 1 < len(words) else 0
    if (word & 0xFC000000) != 0x14000000:
        return None
    helper = _branch_target(word, address)
    body = [word_at(helper + 4 * i) for i in range(4)]
    if None in body or (body[0] & MOVZ_MASK) != MOVZ_W2 or (body[1] & MOVZ_MASK) != MOVZ_W4 or body[2] != MOVZ_W5_0 \
            or (body[3] & 0xFC000000) != 0x14000000:
        return None
    return {"kind": "tail", "address": address, "helper": helper, "stub": body[:2] + [MOVZ_W5_1],
            "target": _branch_target(body[3], helper + 12)}


def _call_sites(words, base, fileoff, word_at, loads):
    """Spotify 9.2.2 to 9.2.8: bl fragment ; bl H at every call of the one fragment that loads the name."""
    fragments = []
    for index in loads:
        start = index
        while start > 0 and index - start < 8 and words[start - 1] != RET:
            start -= 1
        if words[start - 1] == RET:
            fragments.append(base + start * 4)
    if len(fragments) != 1:
        return [], "the flag's fragment is missing or ambiguous (%d)" % len(fragments)
    fragment = fragments[0]

    calls = [i for i, word in enumerate(words) if (word & 0xFC000000) == 0x94000000 and _branch_target(word, base + i * 4) == fragment]
    if not calls:
        return [], "the flag's fragment is never called"
    twins = {}
    sites = []
    for index in calls:
        address = base + (index + 1) * 4
        helper = _branch_target(words[index + 1], address)
        if helper is None or (words[index + 1] & 0xFC000000) != 0x94000000 or word_at(helper) != MOVZ_W5_0:
            return [], "a call site at %s has another shape" % hex(address)
        target = _branch_target(word_at(helper + 4), helper + 4)
        if target is None or (word_at(helper + 4) & 0xFC000000) != 0x14000000:
            return [], "the default helper at %s has another shape" % hex(helper)
        if target not in twins:
            twins[target] = [base + i * 4 for i in range(len(words) - 1)
                             if words[i] == MOVZ_W5_1 and (words[i + 1] & 0xFC000000) == 0x14000000
                             and _branch_target(words[i + 1], base + (i + 1) * 4) == target]
        # Any twin does the same; the nearest one keeps the bl in range (Spotify 9.2.6's first twin is 149 MiB away).
        reachable = [twin for twin in twins[target] if -(1 << 27) <= twin - address < (1 << 27)]
        if not reachable:
            return [], "no default-true twin for %s within branch range" % hex(target)
        sites.append({"kind": "call", "file_offset": fileoff + (index + 1) * 4, "address": address, "helper": helper,
                      "twin": min(reachable, key=lambda twin: abs(twin - address))})
    return sites, None


def patch(data):
    """Point every call site of the flag's default at its default-true twin. An unknown shape never raises: the
    executable is returned unchanged with the reason."""
    report = {"applied": False}
    sites, reason = find(data)
    if sites is None or not sites:
        report["reason"] = reason
        return data, report
    from patch_native_restrictions import find_cave  # imported late: it loads the Pixie target profile
    report["uuid"] = _uuid(data)
    result = bytearray(data)
    patched = []
    for site in sites:
        offset, address = site["file_offset"], site["address"]
        old = bytes(result[offset:offset + 4])
        entry = {"file_offset": offset, "address": hex(address), "from": hex(site["helper"])}
        if site["kind"] == "call":
            to = site["twin"]
            result[offset:offset + 4] = struct.pack("<I", _bl(address, to))
        else:
            # Each stub is written before the next cave is looked for, so the next one takes other padding.
            to = find_cave(bytes(result), address, STUB_SIZE)
            stub_at = _offset(data, to) if to is not None else None
            if stub_at is None or not -(1 << 27) <= site["target"] - (to + 12) < (1 << 27):
                return data, {"applied": False, "reason": "no reachable zero-filled __TEXT padding for the default"}
            stub = site["stub"] + [_b(to + 12, site["target"])]
            result[stub_at:stub_at + STUB_SIZE] = struct.pack("<4I", *stub)
            result[offset:offset + 4] = struct.pack("<I", _b(address, to))
            entry["stub_bytes"] = bytes(result[stub_at:stub_at + STUB_SIZE]).hex()
        entry.update({"to": hex(to), "old_bytes": old.hex(), "new_bytes": result[offset:offset + 4].hex()})
        patched.append(entry)
    report.update({"applied": True, "sites": patched, "scope": "core-offline.offline_playable_cache defaults to on"})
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
