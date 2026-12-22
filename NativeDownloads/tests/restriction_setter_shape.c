// The runtime recognises the setter, Pixie's guard and the limit fields from code bytes alone.
#include <assert.h>
#include <stdio.h>
#include "RestrictionSetterShape.h"

static uint32_t ldr64(unsigned rt, unsigned offset) { return 0xf9400000u | ((offset / 8) << 10) | rt; }   // ldr xT,[x0,#offset]
static uint32_t ldr32(unsigned rt, unsigned offset) { return 0xb9400000u | ((offset / 4) << 10) | rt; }   // ldr wT,[x0,#offset]

int main(void) {
    // Spotify 9.2.8 at 0x10999f300: mov x6,x30 ; bl ... ; mov x30,x6 ; stp x29,x30,[sp,#0x110]
    uint8_t code[16] = {0xe6,0x03,0x1e,0xaa, 0x12,0x34,0x56,0x94, 0xfe,0x03,0x06,0xaa, 0xfd,0x7b,0x11,0xa9};
    assert(SAPRestrictionSetterOriginal(code));
    uint8_t other[16]; memcpy(other, code, 16); other[12] ^= 1;
    assert(!SAPRestrictionSetterOriginal(other));

    // Pixie's guard: setter's first word branches to the stub, the stub ends with a branch to setter+4.
    const uintptr_t setter = 0x10999f300, stub = 0x10d5d6a00;
    uint8_t guarded[16]; memcpy(guarded, code, 16);
    uint32_t head = SAPBranchWord(setter, stub); memcpy(guarded, &head, 4);
    uint8_t guard[SAPRestrictionGuardBytes];
    memcpy(guard, SAPRestrictionGuardPrefix, sizeof(SAPRestrictionGuardPrefix));
    uint32_t back = SAPBranchWord(stub + sizeof(SAPRestrictionGuardPrefix), setter + 4);
    memcpy(guard + sizeof(SAPRestrictionGuardPrefix), &back, 4);
    uintptr_t target = 0;
    assert(SAPBranchTarget(head, setter, &target) && target == stub);
    assert(!SAPRestrictionSetterOriginal(guarded));
    assert(SAPRestrictionSetterGuarded(guarded, setter, guard, sizeof(guard), stub));
    // A backward branch (stub in the header padding, below the setter) decodes too.
    uint32_t down = SAPBranchWord(setter, setter - 0x7000000);
    assert(SAPBranchTarget(down, setter, &target) && target == setter - 0x7000000);
    // Any other stub, a stub that returns elsewhere, a changed prologue or a short read is not the guard.
    uint8_t bad[SAPRestrictionGuardBytes]; memcpy(bad, guard, sizeof(bad)); bad[0] ^= 1;
    assert(!SAPRestrictionSetterGuarded(guarded, setter, bad, sizeof(bad), stub));
    memcpy(bad, guard, sizeof(bad)); uint32_t wrong = SAPBranchWord(stub + sizeof(SAPRestrictionGuardPrefix), setter + 8);
    memcpy(bad + sizeof(SAPRestrictionGuardPrefix), &wrong, 4);
    assert(!SAPRestrictionSetterGuarded(guarded, setter, bad, sizeof(bad), stub));
    assert(!SAPRestrictionSetterGuarded(guarded, setter, guard, sizeof(guard), stub + 4));
    assert(!SAPRestrictionSetterGuarded(guarded, setter, guard, sizeof(guard) - 1, stub));
    memcpy(other, guarded, 16); other[15] ^= 1;
    assert(!SAPRestrictionSetterGuarded(other, setter, guard, sizeof(guard), stub));
    assert(!SAPBranchTarget(0x94000000u, setter, &target));   // bl is not b

    // Limit fields: ldr x,[x0,#L+8] immediately followed by ldr w,[x0,#L]; counters start at L-8.
    static const unsigned limits[] = {0x2c0, 0x340, 0x350};   // Spotify 9.2.0, 9.2.2, 9.2.6/9.2.8
    for (unsigned i = 0; i < 3; i++) {
        uint32_t words[8] = {0xd503201f, 0xaa0003f3, ldr64(8, limits[i] + 8), ldr32(25, limits[i]), 0xd503201f};
        uint32_t base = 0;
        assert(SAPRestrictionFieldBase(words, 8, &base) && base == limits[i] - 8);
    }
    uint32_t base = 0;
    uint32_t apart[4] = {ldr64(8, 0x358), 0xd503201f, ldr32(25, 0x350), 0};
    assert(!SAPRestrictionFieldBase(apart, 4, &base));        // not adjacent
    uint32_t mismatch[2] = {ldr64(8, 0x360), ldr32(25, 0x350)};
    assert(!SAPRestrictionFieldBase(mismatch, 2, &base));     // not L+8
    uint32_t otherBase[2] = {ldr64(8, 0x358) | (1u << 5), ldr32(25, 0x350) | (1u << 5)};
    assert(!SAPRestrictionFieldBase(otherBase, 2, &base));    // not x0
    puts("PASS: setter prologue, guard (forward/backward, wrong stub/return/prologue rejected) and limit fields decoded by shape");
    return 0;
}
