"""Exercise the shape-based offline lyrics cache patch on a synthetic Mach-O."""
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "NativeDownloads/tools"))
import patch_lyrics_offline_cache as patcher

# The 15 instructions of Spotify 9.2.0's offline branch at 0x100813f20.
SHAPE = bytes.fromhex(
    "88c24039c2fa44f91f05007101050054"
    "d3420091e80313aa08ff7394e00313aa17cdd1951f040071c1060054"
    "c80645f9084942391f050071a10a0054"
)
BASE = 0x100000000


def macho(code, uuid=b"\x11" * 16, base=BASE):
    header, segment, uuid_cmd = 32, 72 + 80, 24
    text_offset = header + segment + uuid_cmd
    size = text_offset + len(code)
    data = bytearray(size)
    struct.pack_into("<8I", data, 0, 0xFEEDFACF, 0x100000C, 0, 2, 2, segment + uuid_cmd, 0, 0)
    struct.pack_into("<II16sQQQQiiII", data, 32, 0x19, segment, b"__TEXT", base, size, 0, size, 5, 5, 1, 0)
    struct.pack_into("<16s16sQQIIIIIIII", data, 32 + 72, b"__text", b"__TEXT",
                     base + text_offset, len(code), text_offset, 2, 0, 0, 0x80000400, 0, 0, 0)
    struct.pack_into("<II16s", data, 32 + segment, 0x1B, uuid_cmd, uuid)
    data[text_offset:] = code
    return bytes(data), text_offset


filler = struct.pack("<I", 0xD503201F) * 7  # nop
before, text_offset = macho(filler + SHAPE + filler)
after, report = patcher.patch(before, "test")
assert report["applied"], report
entry = BASE + text_offset + len(filler) + 4 * 4
assert report["entry"] == hex(entry) and report["destination"] == hex(entry + 7 * 4)
at = report["file_offset"]
flag = report["viewer_flag_file_offset"]
assert flag == at + 8 * 4 and struct.unpack_from("<I", after, flag)[0] == 0x52800028
assert before[:at] == after[:at] and before[at+4:flag] == after[at+4:flag] and before[flag+4:] == after[flag+4:]
legacy = before[:at] + after[at:at+4] + before[at+4:]
assert patcher.patch(legacy)[0] == after
word = struct.unpack_from("<I", after, at)[0]
assert word >> 26 == 5 and (word & 0x3FFFFFF) * 4 == 7 * 4, "branch does not reach the offline-enabled check"
assert report["network_state_offset"] == "0x30" and report["offline_flag_offset"] == "0x92"

# Already patched: refuse (the builder must start from a clean executable).
try:
    patcher.patch(after)
except ValueError:
    pass
else:
    raise AssertionError("an already patched executable was accepted")

# Unknown or changed code: unchanged, with a reason. Never raises.
for changed in (0, 4 * 4, 9 * 4, 12 * 4):
    code = bytearray(SHAPE); code[changed + 3] ^= 0x80
    data, _ = macho(filler + bytes(code) + filler)
    result, report = patcher.patch(data)
    assert result == data and not report["applied"] and "not found" in report["reason"], (changed, report)

# Two candidates: ambiguous, unchanged.
twice, _ = macho(SHAPE + filler + SHAPE)
result, report = patcher.patch(twice)
assert result == twice and not report["applied"] and "ambiguous" in report["reason"]

# Not a Mach-O.
result, report = patcher.patch(b"not a binary" * 4)
assert not report["applied"] and "Mach-O" in report["reason"]

# Spotify 9.2.4 recomputed form with non-0x10 cache slot offset (#0x818).
SHAPE_924 = bytes.fromhex(
    "88c24039c24246f91f05007181040054"
    "c8622091cfeb6794c0622091911ea994"
    "1f04007141060054c84e46f908494239"
    "1f050071610f0054"
)
before_924, off_924 = macho(filler + SHAPE_924 + filler)
after_924, rep_924 = patcher.patch(before_924, "9.2.4")
assert rep_924["applied"], rep_924
assert rep_924["network_state_offset"] == "0x30" and rep_924["offline_flag_offset"] == "0x92"
assert struct.unpack_from("<I", after_924, rep_924["viewer_flag_file_offset"])[0] == 0x52800028

# Spotify 9.2.10 preloaded optional unpack form (0x105660af0..0x105660b48).
SHAPE_9210 = bytes.fromhex(
    "c8ba52f90ac14039280a8352c902088b281083525f05007161050054"
    "d92e0c91d7fe4bf9dcee0e91420e0094d82e4cf9b10e0094e00319aa8b0e0094"
    "c002158b281bfd971f040071e1060054"
    "c8ba52f9086942391f050071a1110054"
)
before_9210, off_9210 = macho(filler + SHAPE_9210 + filler)
after_9210, rep_9210 = patcher.patch(before_9210, "9.2.10")
assert rep_9210["applied"], rep_9210
entry_9210 = BASE + off_9210 + len(filler) + 7 * 4
assert rep_9210["entry"] == hex(entry_9210) and rep_9210["destination"] == hex(entry_9210 + 12 * 4), rep_9210
at_9210 = rep_9210["file_offset"]
flag_9210 = rep_9210["viewer_flag_file_offset"]
assert flag_9210 == at_9210 + 13 * 4 and struct.unpack_from("<I", after_9210, flag_9210)[0] == 0x52800028
assert before_9210[:at_9210] == after_9210[:at_9210]
assert before_9210[at_9210+4:flag_9210] == after_9210[at_9210+4:flag_9210]
assert before_9210[flag_9210+4:] == after_9210[flag_9210+4:]
word_9210 = struct.unpack_from("<I", after_9210, at_9210)[0]
assert word_9210 >> 26 == 5 and (word_9210 & 0x3FFFFFF) * 4 == 12 * 4
assert rep_9210["network_state_offset"] == "0x30" and rep_9210["offline_flag_offset"] == "0x9a"
legacy_9210 = before_9210[:at_9210] + after_9210[at_9210:at_9210+4] + before_9210[at_9210+4:]
assert patcher.patch(legacy_9210)[0] == after_9210
try:
    patcher.patch(after_9210)
except ValueError:
    pass
else:
    raise AssertionError("already-patched 9.2.10 binary was accepted")
twice_9210, _ = macho(SHAPE_9210 + filler + SHAPE_9210)
res_twice, rep_twice = patcher.patch(twice_9210)
assert res_twice == twice_9210 and not rep_twice["applied"] and "ambiguous" in rep_twice["reason"]
print("Native offline lyrics cache patch: shape match, viewer-only changes, refusals and skips passed")
