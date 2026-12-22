#pragma once
// Recognise Spotify's offline restriction setter and Pixie's guard in front of it from code bytes alone,
// with no target profile. Pure functions over bytes the caller has already read; nothing here touches memory.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "NativeRestrictionsPatch.h"

enum { SAPRestrictionGuardBytes = (int)sizeof(SAPRestrictionGuardPrefix) + 4 };

// Destination of an unconditional `b` at pc.
static inline bool SAPBranchTarget(uint32_t word, uintptr_t pc, uintptr_t *target) {
    if((word & 0xfc000000u) != 0x14000000u) return false;
    int64_t delta = (int64_t)(word & 0x3ffffffu);
    if(delta & 0x2000000) delta -= 0x4000000;
    *target = (uintptr_t)((int64_t)pc + delta * 4);
    return true;
}
static inline uint32_t SAPBranchWord(uintptr_t from, uintptr_t to) {
    int64_t delta = ((int64_t)to - (int64_t)from) / 4;
    return 0x14000000u | ((uint32_t)delta & 0x3ffffffu);
}
// The setter's own prologue: mov x6,x30 ; <call> ; mov x30,x6 ; stp x29,x30,[sp,#0x110].
static inline bool SAPRestrictionSetterOriginal(const uint8_t code[16]) {
    return !memcmp(code, SAPRestrictionSetterHead, sizeof(SAPRestrictionSetterHead)) &&
           !memcmp(code + 8, SAPRestrictionSetterTail, sizeof(SAPRestrictionSetterTail));
}
// The setter with Pixie's guard: its first instruction branches to `stub`, which holds the guard and
// branches back to setter+4; the rest of the prologue is unchanged.
static inline bool SAPRestrictionSetterGuarded(const uint8_t code[16], uintptr_t setter,
                                               const uint8_t *stub, size_t stubSize, uintptr_t stubAddress) {
    uint32_t head, back; uintptr_t target = 0;
    memcpy(&head, code, 4);
    if(!SAPBranchTarget(head, setter, &target) || target != stubAddress) return false;
    if(memcmp(code + 8, SAPRestrictionSetterTail, sizeof(SAPRestrictionSetterTail))) return false;
    if(stubSize < (size_t)SAPRestrictionGuardBytes) return false;
    if(memcmp(stub, SAPRestrictionGuardPrefix, sizeof(SAPRestrictionGuardPrefix))) return false;
    memcpy(&back, stub + sizeof(SAPRestrictionGuardPrefix), 4);
    return back == SAPBranchWord(stubAddress + sizeof(SAPRestrictionGuardPrefix), setter + 4);
}
// The setter compares against the stored limits before writing them: `ldr xA,[x0,#L+8]` (music duration)
// immediately followed by `ldr wB,[x0,#L]` (music track limit). The manager's counters start 8 bytes before
// the track limit: current tracks, current episodes, track limit, duration, episode limit, episode
// duration, ABP duration (Spotify 9.2.0: L=0x2c0, 9.2.2: 0x340, 9.2.6/9.2.8: 0x350).
static inline bool SAPRestrictionFieldBase(const uint32_t *words, size_t count, uint32_t *base) {
    for(size_t i = 0; i + 1 < count; i++) {
        uint32_t a = words[i], b = words[i + 1];
        if((a & 0xffc003e0u) != 0xf9400000u || (b & 0xffc003e0u) != 0xb9400000u) continue;
        uint32_t duration = ((a >> 10) & 0xfffu) * 8, tracks = ((b >> 10) & 0xfffu) * 4;
        if(duration != tracks + 8 || tracks < 8) continue;
        *base = tracks - 8;
        return true;
    }
    return false;
}
