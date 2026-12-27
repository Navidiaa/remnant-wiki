#include "PartyNative.h"
#include <stdlib.h>
#include <string.h>

#if __has_include("PartyNativeProgram.inc")
bool WikiHasPartyProgram(void) { return true; }

enum { ARENA_BASE = 0x8000000, ARENA_SIZE = 0x3000000, RETURN_PC = 0xafe0000 };
typedef struct {
    uint8_t *arena;
    const uint8_t *constants;
    uint64_t r[32];
    bool tablesPresent[1024];
    uint8_t flags;
    bool failed;
} FormationCPU;

static uint8_t *arena_at(FormationCPU *cpu, uint64_t address, size_t width) {
    if (address >= ARENA_BASE && address - ARENA_BASE <= ARENA_SIZE - width)
        return cpu->arena + (address - ARENA_BASE);
    cpu->failed = true;
    return NULL;
}

static uint64_t get(FormationCPU *cpu, uint64_t address, size_t width) {
    uint64_t value = 0;
    if (address == 0x6b66db0 && width == 8) return ARENA_BASE;
    if (address >= 0x5268000 && address - 0x5268000 <= 32768 - width) {
        memcpy(&value, cpu->constants + address - 0x5268000, width);
        return value;
    }
    if (address >= 0x8010000 && address < 0x8020000 &&
        !cpu->tablesPresent[(address - 0x8010000) / 64]) {
        cpu->failed = true;
        return 0;
    }
    const uint8_t *ptr = arena_at(cpu, address, width);
    if (ptr) memcpy(&value, ptr, width);
    return value;
}

static void put(FormationCPU *cpu, uint64_t address, uint64_t value, size_t width) {
    uint8_t *dest = arena_at(cpu, address, width);
    if (dest) memcpy(dest, &value, width);
}

static void compare(FormationCPU *cpu, uint64_t a, uint64_t b, int width, bool add) {
    uint64_t mask = width == 32 ? UINT32_MAX : UINT64_MAX;
    uint64_t sign = UINT64_C(1) << (width - 1);
    a &= mask; b &= mask;
    uint64_t result = (add ? a + b : a - b) & mask;
    bool carry = add ? result < a : a >= b;
    bool overflow = ((add ? ~(a ^ b) : (a ^ b)) & (a ^ result) & sign) != 0;
    cpu->flags = (result & sign ? 8 : 0) | (!result ? 4 : 0) | (carry ? 2 : 0) | overflow;
}

static bool condition(FormationCPU *cpu, unsigned code) {
    bool n = cpu->flags & 8, z = cpu->flags & 4, c = cpu->flags & 2, v = cpu->flags & 1;
    bool base[] = {z, c, n, v, c && !z, n == v, !z && n == v, true};
    return base[code >> 1] != (bool)(code & 1);
}

static uint64_t signed_divide(int32_t a, int32_t b) {
    return b ? (uint64_t)((int64_t)a / b) : 0;
}

static bool execute(FormationCPU *cpu, uint32_t pc, unsigned argument, uint64_t *failureAddress) {
    memset(cpu->r, 0, sizeof cpu->r);
    cpu->r[0] = argument;
    cpu->r[30] = RETURN_PC;
    cpu->r[31] = 0xaff0000;
    cpu->flags = 0;
    for (unsigned budget = 0; budget < 1500000 && !cpu->failed; ++budget) {
        if (pc == RETURN_PC) return true;
        uint64_t address;
        switch (pc) {
#include "PartyNativeProgram.inc"
            default:
                *failureAddress = pc;
                return false;
        }
    }
    *failureAddress = pc;
    return false;
}

typedef struct { uint32_t address, stride, rows, start, packed, count; const uint8_t *mapping; } SavedTable;

static bool take(const uint8_t **cursor, size_t *remaining, void *dest, size_t length) {
    if (length > *remaining) return false;
    if (dest) memcpy(dest, *cursor, length);
    *cursor += length; *remaining -= length;
    return true;
}

static void copy_row(FormationCPU *cpu, SavedTable t, uint8_t *save, uint32_t row, bool output) {
    if (row >= t.rows) { cpu->failed = true; return; }
    for (unsigned i = 0; i < t.count; ++i) {
        uint16_t field[3];
        memcpy(field, t.mapping + i * sizeof field, sizeof field);
        uint8_t *serialized = save + t.start + row * t.packed + field[0];
        uint8_t *native = arena_at(cpu, t.address + row * t.stride + field[1], field[2]);
        if (!native) return;
        if (output) memcpy(serialized, native, field[2]);
        else memcpy(native, serialized, field[2]);
    }
}

bool WikiRefreshParty(uint8_t *save, size_t saveSize, const uint8_t *tables, size_t remaining,
                      const uint8_t *clearedSquads, uint64_t *failureAddress) {
    if (saveSize != 1736320 || remaining < 32768) return false;
    FormationCPU cpu = {.arena = calloc(1, ARENA_SIZE), .constants = tables};
    if (!cpu.arena) return false;
    const uint8_t *cursor = tables + 32768;
    remaining -= 32768;
    SavedTable layouts[246] = {0};
    bool success = false;
    put(&cpu, 0x8000000, 0x8000100, 8);
    put(&cpu, 0x8000128, 0x8000200, 8);
    put(&cpu, 0x8000228, 0x8010000, 8);
    while (remaining) {
        uint32_t h[8];
        if (!take(&cursor, &remaining, h, sizeof h)) goto end;
        uint32_t id=h[0], address=h[1], stride=h[2], rows=h[3], start=h[4], packed=h[5], count=h[6], length=h[7];
        if (id >= 1024 || !length || length > remaining || length > ARENA_SIZE) goto end;
        uint8_t *mem = arena_at(&cpu, address, length);
        if (!mem || !take(&cursor, &remaining, mem, length)) goto end;
        cpu.tablesPresent[id] = true;
        uint32_t descriptor = 0x8010000 + id * 64;
        put(&cpu, descriptor + 8, stride, 4);
        put(&cpu, descriptor + 12, rows, 4);
        put(&cpu, descriptor + 48, address, 8);
        if (count) {
            if (id >= 246 || !stride || !packed || (uint64_t)start + (uint64_t)packed * rows > saveSize ||
                (uint64_t)rows * stride > length || count > remaining / 6) goto end;
            SavedTable entry = {address, stride, rows, start, packed, count, cursor};
            for (uint32_t i = 0; i < count; ++i) {
                uint16_t field[3];
                memcpy(field, cursor + i * sizeof field, sizeof field);
                if (field[0] + field[2] > packed || field[1] + field[2] > stride) goto end;
            }
            if (!take(&cursor, &remaining, NULL, count * 6)) goto end;
            layouts[id] = entry;
            for (uint32_t row = 0; row < rows; ++row) copy_row(&cpu, entry, save, row, false);
        }
    }
    if (!layouts[237].count || !layouts[245].count) goto end;
    for (unsigned i = 0; i < 5; ++i) {
        uint16_t positions[5];
        memcpy(positions, save + 0x29c78 + i*84, sizeof positions);
        bool active = false;
        for (unsigned p = 0; p < 5; ++p) active |= positions[p] != UINT16_MAX;
        if (active) {
            if (!execute(&cpu, 0x274d280, i, failureAddress)) goto end;
            for (unsigned p = 0; p < 5; ++p)
                if (positions[p] != UINT16_MAX) copy_row(&cpu, layouts[245], save, positions[p], true);
        } else if (clearedSquads[i]) {
            if (!execute(&cpu, 0x274c8c0, i, failureAddress) ||
                !execute(&cpu, 0x274c900, i, failureAddress)) goto end;
        } else continue;
        copy_row(&cpu, layouts[237], save, i, true);
    }
    success = !cpu.failed;
end:
    free(cpu.arena);
    return success;
}

#else
// The optional local program is never distributed with this source tree.
bool WikiHasPartyProgram(void) { return false; }
bool WikiRefreshParty(uint8_t *save, size_t saveSize, const uint8_t *tables, size_t tablesSize,
                      const uint8_t *clearedSquads, uint64_t *failureAddress) {
    if (failureAddress) *failureAddress = 0;
    return false;
}
#endif
