// Random single-block tests after the aoR3000 tester (BSD, Aleksander Osman):
// random register and CP0 state, a short random instruction block ending in
// an exception, optional TLB contents, data region and interrupt.
#pragma once
#include <cstdint>
#include <random>
#include <string>
#include <vector>

struct RandTest {
	static constexpr uint32_t BLOCK = 0xa0001000;
	uint32_t reg[32] = {};          // r1..r31 initial values (r26/r27 are used to enter the block)
	uint32_t hi = 0, lo = 0, sr = 0;
	bool cp0 = false;               // load Index, EntryLo, EntryHi, Context
	uint32_t index = 0, entrylo = 0, entryhi = 0, context = 0;
	bool tlb = false;               // load all 64 TLB entries
	uint32_t tlb_hi[64] = {}, tlb_lo[64] = {};
	uint32_t pc = BLOCK;            // first block instruction (virtual)
	uint32_t code_pa = BLOCK & 0x1fffffff;
	std::vector<uint32_t> code;
	uint32_t data_base = 0;         // physical; 0 = no data region
	std::vector<uint32_t> data;     // data_base - 32 KiB .. + 32 KiB
	int irq_line = -1;              // assert Int<irq_line> after irq_at block retires
	uint32_t irq_at = 0;
};

// kind: arith, branch, data, exception, interrupt, tlbcmd, tlbdata, tlbfetch, opsweep, fpu.
// no_tlb_ops: exception and opsweep leave out TLBR/TLBWI/TLBWR/TLBP.
bool aorand_gen(const std::string &kind, std::mt19937 &rng, RandTest &t, bool no_tlb_ops = false);
