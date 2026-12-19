"""Guard Spotify's native offline restriction setter, located by its code shape on any version.

The offline manager's restriction setter (a virtual method taking the manager and five int32 limits) keeps
the same prologue across Spotify 9.2.x:

    mov x6, x30 ; <one instruction> ; mov x30, x6 ; stp x29, x30, [sp, #0x110]

Exactly one function in the executable has it. A small leaf trampoline in verified zero-filled __TEXT padding
(the end of the header padding, or the start of the space after the last section, whichever a branch can
reach) clamps the two nonnegative music limits before the original setter runs, so Spotify can never lower
the track quota below Pixie's. No address, UUID or version is needed. No runtime code writes, extra imports,
polling, key material or episode changes.
"""
import struct

from pixie_target import PROFILE

# Identity of the profiled executable, used by the profile-only patches (trace, export) that import it here.
UUID = bytes.fromhex(PROFILE["uuid"])
MINIMUM_TRACKS = 10_000
# The setter accepts signed int32 seconds even though its stored field is int64.
MINIMUM_MUSIC_DURATION_SECONDS = (1 << 31) - 1
# Prologue of the setter: bytes 0-3 and 8-15; bytes 4-7 (a call) differ between builds.
SETTER_HEAD = bytes.fromhex("e6031eaa")
SETTER_TAIL = bytes.fromhex("fe0306aafd7b11a9")
TRAMPOLINE_WORDS = 12
BRANCH_RANGE = 1 << 27


def branch(source, destination):
    delta = destination - source
    if delta % 4 or not -BRANCH_RANGE <= delta < BRANCH_RANGE:
        raise ValueError('Branch out of range')
    return 0x14000000 | ((delta // 4) & 0x3ffffff)


def branch_target(word, pc):
    """Destination of an unconditional `b` at pc, or None for any other instruction."""
    if word & 0xfc000000 != 0x14000000:
        return None
    delta = word & 0x3ffffff
    if delta & 0x2000000:
        delta -= 0x4000000
    return pc + delta * 4


def trampoline(cave, setter):
    # Negative/sentinel pairs remain unchanged. All six public arguments except
    # the two clamped nonnegative music arguments retain their original values.
    # Only the final branch depends on where the cave and the setter are.
    words = []
    original_index = 10
    for register in (1, 2):
        pc = cave + 4 * len(words)
        delta = (cave + 4 * original_index - pc) // 4
        words.append(0x37000000 | (31 << 19) | ((delta & 0x3fff) << 5) | register)  # tbnz wN,#31,original
    words += [
        0x52800000 | ((MINIMUM_MUSIC_DURATION_SECONDS & 0xffff) << 5) | 7,
        0x72a00000 | ((MINIMUM_MUSIC_DURATION_SECONDS >> 16) << 5) | 7,
        0x6b00001f | (7 << 16) | (1 << 5),
        0x1a800000 | (7 << 16) | (0xa << 12) | (1 << 5) | 1,
        0x52800000 | ((MINIMUM_TRACKS & 0xffff) << 5) | 7,
        0x72a00000 | ((MINIMUM_TRACKS >> 16) << 5) | 7,
        0x6b00001f | (7 << 16) | (2 << 5),
        0x2a0703e2,                      # mov w2,w7: exact native-sized 10k track quota
        0xaa1e03e6,                      # original mov x6,x30
    ]
    words.append(branch(cave + len(words) * 4, setter + 4))
    assert len(words) == TRAMPOLINE_WORDS
    return struct.pack('<' + 'I' * len(words), *words)


def layout(data):
    magic, cpu, _, _, count, size = struct.unpack_from('<6I', data)
    if magic != 0xfeedfacf or cpu != 0x100000c:
        raise ValueError('Expected thin arm64 Mach-O')
    cursor = 32
    segments = []
    first_section = len(data)
    uuid = None
    for _ in range(count):
        command, length = struct.unpack_from('<II', data, cursor)
        if length < 8 or cursor + length > 32 + size:
            raise ValueError('Invalid load command')
        if command == 0x19:
            name = data[cursor+8:cursor+24].split(b'\0')[0]
            vm, vmsize, fileoff, filesize = struct.unpack_from('<QQQQ', data, cursor+24)
            maxprot, initprot, nsections = struct.unpack_from('<III', data, cursor+56)
            segments.append((name, vm, vmsize, fileoff, filesize, initprot))
            for i in range(nsections):
                section = cursor + 72 + i * 80
                offset = struct.unpack_from('<I', data, section + 48)[0]
                if offset:
                    first_section = min(first_section, offset)
        elif command == 0x1b:
            uuid = data[cursor+8:cursor+24]
        cursor += length
    if cursor != 32 + size:
        raise ValueError('Invalid load command size')
    return cursor, first_section, segments, uuid


def _text(data):
    commands_end, first_section, segments, _ = layout(data)
    text = next(s for s in segments if s[0] == b'__TEXT')
    return commands_end, first_section, text


def patch_at(data, setter, cave, expected):
    commands_end, first_section, text = _text(data)
    _, vm, _, fileoff, filesize, protection = text
    def offset(address, size):
        if not vm <= address or address + size > vm + filesize:
            raise ValueError('Patch outside file-backed __TEXT')
        return fileoff + address - vm
    stub = trampoline(cave, setter)
    start, target = offset(setter, len(expected)), offset(cave, len(stub))
    # A branch reaches +-128 MiB. Where the setter is further than that from the header padding
    # (Spotify 9.2.2 and later), the trampoline lives in the unused __TEXT space after the last section.
    from patch_native_trace import text_tail_padding  # imported late: that module imports this one
    tail_start, tail_end = text_tail_padding(data)
    in_header = commands_end <= target and target + len(stub) <= first_section
    in_tail = tail_start <= target and target + len(stub) <= tail_end
    if protection & 5 != 5 or not (in_header or in_tail):
        raise ValueError('No executable header or tail padding')
    if any(data[target:target+len(stub)]):
        raise ValueError('Trampoline padding occupied')
    if data[start:start+len(expected)] != expected:
        raise ValueError('Native setter bytes differ')
    result = bytearray(data)
    result[target:target+len(stub)] = stub
    struct.pack_into('<I', result, start, branch(setter, cave))
    return bytes(result), {'setter': hex(setter), 'trampoline': hex(cave), 'trampoline_bytes': len(stub),
        'original_instruction': expected[:4].hex(), 'minimum_tracks': MINIMUM_TRACKS,
        'minimum_music_duration_seconds': MINIMUM_MUSIC_DURATION_SECONDS, 'negative_sentinels_unchanged': True}


def find_setter(data):
    """Locate the restriction setter by its prologue in file-backed __TEXT.

    Returns (address, state, reason): state is 'original', 'guarded' (this tool's trampoline is already in
    front of it) or None with a reason when the shape is missing or not unique."""
    _, _, text = _text(data)
    _, vm, _, fileoff, filesize, _ = text
    end = fileoff + filesize
    originals, guarded = [], []
    at = data.find(SETTER_TAIL, fileoff, end)
    while at >= 0:
        start = at - 8
        if start >= fileoff and start % 4 == 0:
            address = vm + start - fileoff
            if data[start:start + 4] == SETTER_HEAD:
                originals.append(address)
            else:
                cave = branch_target(struct.unpack_from('<I', data, start)[0], address)
                if cave is not None and vm <= cave and cave + 4 * TRAMPOLINE_WORDS <= vm + filesize:
                    stub_at = fileoff + cave - vm
                    if data[stub_at:stub_at + 4 * TRAMPOLINE_WORDS] == trampoline(cave, address):
                        guarded.append(address)
        at = data.find(SETTER_TAIL, at + 1, end)
    if len(originals) + len(guarded) != 1:
        return None, None, f'restriction setter shape found {len(originals)} times unguarded and {len(guarded)} guarded'
    return (originals or guarded)[0], 'original' if originals else 'guarded', None


def find_cave(data, setter, size=4 * TRAMPOLINE_WORDS):
    """A zero-filled, 16-byte aligned window a branch from the setter (and back) can reach.

    The header padding is used from its end, so load commands added later still fit; the space after the
    last section is used from its start. Occupied bytes (trace and export caves, other patches) are skipped."""
    from patch_native_trace import text_tail_padding  # imported late: that module imports this one
    commands_end, first_section, text = _text(data)
    _, vm, _, fileoff, _, _ = text
    tail_start, tail_end = text_tail_padding(data)
    def reachable(cave):
        return abs(cave - setter) < BRANCH_RANGE and abs(setter + 4 - (cave + size - 4)) < BRANCH_RANGE
    header = range((first_section - size) & ~15, commands_end - 1, -16)
    tail = range((tail_start + 15) & ~15, tail_end - size + 1, 16)
    for region in (header, tail):
        for start in region:
            cave = vm + start - fileoff
            if not reachable(cave):
                break
            if not any(data[start:start + size]):
                return cave
    return None


def patch(data):
    """Guard the setter found by shape. An unknown shape never raises: the build continues without it."""
    setter, state, reason = find_setter(data)
    if setter is None:
        return data, {'applied': False, 'reason': reason}
    if state == 'guarded':
        return data, {'applied': True, 'already_applied': True, 'setter': hex(setter)}
    cave = find_cave(data, setter)
    if cave is None:
        return data, {'applied': False, 'setter': hex(setter), 'reason': 'no reachable zero-filled __TEXT padding'}
    result, report = patch_at(data, setter, cave, SETTER_HEAD)
    report.update({'applied': True, 'located_by': 'code shape, no address or UUID'})
    return result, report


def guard_header():
    # Everything but the last word (the branch back into the setter) is the same wherever the cave is.
    prefix = trampoline(0x100004000, 0x100100000)[:4 * (TRAMPOLINE_WORDS - 1)]
    assert prefix == trampoline(0x10d000000, 0x109000000)[:len(prefix)]
    as_bytes = lambda b: ','.join(f'0x{x:02x}' for x in b)
    return ('// Generated by tools/patch_native_restrictions.py; checked by the build.\n'
        '#pragma once\n#include <stdint.h>\n'
        f'static const uint8_t SAPRestrictionSetterHead[]={{{as_bytes(SETTER_HEAD)}}};\n'
        f'static const uint8_t SAPRestrictionSetterTail[]={{{as_bytes(SETTER_TAIL)}}};\n'
        f'// The guard trampoline without its final branch back to the setter (+4).\n'
        f'static const uint8_t SAPRestrictionGuardPrefix[]={{{as_bytes(prefix)}}};\n')


def limits_header():
    return ('// Generated by tools/patch_native_restrictions.py; checked by the build.\n'
        '#pragma once\n'
        f'#define SAPMinimumTrackLimit {MINIMUM_TRACKS}\n'
        f'#define SAPMinimumMusicDurationSeconds {MINIMUM_MUSIC_DURATION_SECONDS}\n')
