// Architectural reference for the R3010 FPU: SoftFloat arithmetic plus the
// R3010 trap table (denormal/NaN operands, tiny results, invalid operations
// with the trap off and CVT.W overflow raise Unimplemented).
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  uint32_t fgr[32];
  uint32_t fcr31;
} r3010_state;

#define R3010_FCR31_MASK 0x0083ffffu

void r3010_ref_init(void);

// Executes one COP1 instruction that is not MFC1/MTC1/CFC1/CTC1/BC1x
// (arithmetic, convert, compare or a reserved encoding). Returns 1 when it
// traps: Cause is set, nothing else changes.
int r3010_ref_exec(r3010_state *s, uint32_t instr, int cmp_nan_traps);

// Cause.E | (Cause & Enables)
int r3010_ref_int(uint32_t fcr31);

#ifdef __cplusplus
}
#endif
