"""Write targets/spotify-9.2.6.json from the 9.2.2 profile and the sites located in the 9.2.6 binary.

Every site was found by structure against the 9.2.2 binary (tools/port/run_match.py, then whole-function
similarity and disassembly checks). The original bytes are read from the 9.2.6 binary itself, so the build
guards compare against real code.
usage: make_profile_926.py <9.2.6 Spotify binary> <out.json>
"""
import json, struct, sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from macho import Macho

SITES = {
    "setter": 0x109de6074, "manager_vtable": 0x10deacc48, "window": 0x104b384d0, "call_site": 0x104b384dc,
    "provider": 0x105f00330, "mapping": 0x105f00394, "dlsym_stub": 0x10abe6eb4, "render_callback": 0x103ef7584,
    "trace": {"Request": 0x104b384dc, "Success": 0x1008b59e4, "Failure": 0x1088dd694},
    "points": {"CacheKey": 0x10732ab3c, "StreamKey": 0x10211fb8c, "CacheCipher": 0x107fe823c,
               "CacheCipherApple": 0x107601458, "MediaKeyPath": 0x104b38340, "MediaKeyBlob": 0x1003841c4,
               "MediaContext": 0x109fc2d90, "MediaRecord": 0x100384254, "UnsealedMediaKey": 0x106053588},
    "windows": {"layout0": 0x1008b59f4, "layout1": 0x1083a4d10, "layout2": 0x10ab873cc, "layout3": 0x10ab8752c,
                "cache_storage_owner": 0x10a9e6bc0, "unseal_guard": 0x106053580, "unseal_caller": 0x100384224,
                "share_wrapper_guard": 0x1013e0318, "share_constructor_guard": 0x106945858,
                "cache_key_body": 0x10732ab4c},
}
# 9.2.6 outlines the owner descriptor load of layout1 into a helper: bl helper; ldr x9,[x9,#0x10]; add x2,x8,#4.
# The helper (ldr x1,[x19,#0x28]; ldr x8,[x19,#0x120]; ldr x9,[x0]; ret) is guarded as its own window.
LAYOUT1_HELPER = (0x10ab0aca8, 16)
CAVES = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "caves_9.2.6.json")))

def h(v): return "0x%x" % v

def main(new_path, out_path):
    new = Macho(new_path)
    p = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../targets/spotify-9.2.2.json")))
    uuid = None
    d, off = new.data, 32
    for _ in range(struct.unpack_from("<I", d, 16)[0]):
        cmd, size = struct.unpack_from("<II", d, off)
        if cmd == 0x1b: uuid = d[off+8:off+24].hex()
        off += size
    p["id"] = "eevee-spotify-9.2.6-pixie-1.4"; p["spotify_version"] = "9.2.6"; p["spotify_build"] = "920602785"
    p["uuid"] = uuid
    p["minimum_ios"] = "16.1"
    n = p["native"]
    sz = {k: len(bytes.fromhex(n[k])) for k in ("setter_original", "window_original", "provider_head", "mapping_original", "dlsym_stub_head")}
    n["setter"] = h(SITES["setter"]); n["setter_original"] = new.read(SITES["setter"], sz["setter_original"]).hex()
    n["setter_cave"] = CAVES["setter_cave"]
    n["manager_vtable"] = h(SITES["manager_vtable"])
    n["window"] = h(SITES["window"]); n["window_original"] = new.read(SITES["window"], sz["window_original"]).hex()
    n["call_site"] = h(SITES["call_site"])
    n["provider"] = h(SITES["provider"]); n["provider_head"] = new.read(SITES["provider"], sz["provider_head"]).hex()
    n["mapping"] = h(SITES["mapping"]); n["mapping_original"] = new.read(SITES["mapping"], sz["mapping_original"]).hex()
    n["dlsym_stub"] = h(SITES["dlsym_stub"]); n["dlsym_stub_head"] = new.read(SITES["dlsym_stub"], sz["dlsym_stub_head"]).hex()
    n["render_callback"] = h(SITES["render_callback"])
    n["render_callback_head"] = new.read(SITES["render_callback"], 16).hex()
    n["selector_cave"] = CAVES["selector_cave"]
    # The quota counters moved another +0x10 over 9.2.2: +0x98 over 9.2.0.
    n["manager_field_shift"] = 8 + 0x90
    n["manager_setter_slot"] = 69
    for t in p["trace_points"]:
        t["address"] = h(SITES["trace"][t["name"]])
        # The Request boundary is the call site the key-mode patch has already rewritten to "mov w2, #0".
        if t["name"] != "Request": t["original"] = new.read(SITES["trace"][t["name"]], len(bytes.fromhex(t["original"]))).hex()
        t["cave"] = CAVES["trace"][t["name"]]
    for k, v in p["export"]["points"].items():
        v["address"] = h(SITES["points"][k]); v["original"] = new.read(SITES["points"][k], len(bytes.fromhex(v["original"]))).hex()
        v["cave"] = CAVES["points"][k]
    for k, v in p["export"]["windows"].items():
        v["address"] = h(SITES["windows"][k]); v["bytes"] = new.read(SITES["windows"][k], len(bytes.fromhex(v["bytes"]))).hex()
    p["export"]["windows"]["layout1_helper"] = {"address": h(LAYOUT1_HELPER[0]), "bytes": new.read(*LAYOUT1_HELPER).hex()}
    p["export"]["cave_base"] = CAVES["cave_base"]
    p["export"]["comment"] = ("Spotify 9.2.6 sites located by structure against the 9.2.2 binary "
                              "(normalised ARM64 matching, then whole-function similarity and disassembly checks); "
                              "caves below 0x108000000 are in the header padding, the rest after the last __TEXT section.")
    json.dump(p, open(out_path, "w"), indent=2); open(out_path, "a").write("\n")
    print("wrote", out_path, "uuid", uuid)

if __name__ == "__main__":
    main(*sys.argv[1:3])
