#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Recalculate serialized SAVE v1 fields using the versioned formation tables.
bool WikiRefreshParty(uint8_t *save, size_t saveSize, const uint8_t *tables, size_t tablesSize,
                      const uint8_t *clearedSquads, uint64_t *failureAddress);

bool WikiHasPartyProgram(void);
