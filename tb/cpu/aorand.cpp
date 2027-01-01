// SPDX-License-Identifier: BSD-2-Clause
/*
 * Generators ported from the aoR3000 tester (sim/tester/test_*.cpp).
 *
 * Copyright (c) 2014, Aleksander Osman
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * * Redistributions of source code must retain the above copyright notice, this
 *   list of conditions and the following disclaimer.
 *
 * * Redistributions in binary form must reproduce the above copyright notice,
 *   this list of conditions and the following disclaimer in the documentation
 *   and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
 * FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
 * CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * Changes: own RNG, HI/LO randomised, caches never isolated or swapped.
 * TLB entries left zero by the originals hold unique kseg0 VPNs instead, so
 * they never match and never make a multiple match. Added: opsweep, every
 * primary/SPECIAL/REGIMM/COPz encoding in turn; fpu, COP1 streams.
 */
#include "aorand.h"

namespace {

struct Gen {
	std::mt19937 &rng;
	uint32_t r() { return rng(); }
	uint32_t r31() { return rng() & 0x7fffffff; }
};

void state(Gen &g, RandTest &t)
{
	for (int i = 1; i < 32; i++) t.reg[i] = g.r();
	t.hi = g.r();
	t.lo = g.r();
	// CU, RE, BEV, TS, PE, CM, PZ, IM, KUo/IEo/KUp/IEp, IEc random; KUc, IsC, SwC 0
	t.sr = g.r() & 0xf27cff3d;
}

// aoR3000 initial CP0 state: everything software can write, random.
void cp0_state(Gen &g, RandTest &t)
{
	for (int i = 1; i < 32; i++) t.reg[i] = g.r();
	t.hi = g.r();
	t.lo = g.r();
	t.cp0 = true;
	t.index   = ((g.r() & 1) << 31) | ((g.r() & 0x3f) << 8);
	t.entrylo = g.r() & 0xffffff00;
	t.context = g.r() & 0xffe00000;
	t.entryhi = g.r() & 0xffffffc0;
	t.sr      = g.r() & 0xf27cff3f;          // SwC, IsC 0
	for (int i = 0; i < 64; i++) { t.tlb_hi[i] = 0x80000000u + (uint32_t(i) << 12); t.tlb_lo[i] = 0; }
}

void arith(Gen &g, RandTest &t)
{
	static const uint32_t special[] = {
		0x00, 0x02, 0x03, 0x04, 0x06, 0x07, 0x10, 0x11, 0x12, 0x13, 0x18, 0x19,
		0x1a, 0x1b, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2a, 0x2b };
	static const uint32_t imm[] = { 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f };
	const uint32_t ns = sizeof special / 4, n = ns + sizeof imm / 4;
	bool was_mul = false, was_div = false;
	for (int k = 0; k < 5; k++) {
		for (;;) {
			uint32_t in = g.r() & 0x03ffffff;
			uint32_t idx = g.r31() % n;
			// not generated: mul -> mt/div, div -> mt/mul, mul/div unfinished before mf
			if (!was_div && (idx == 10 || idx == 11)) was_mul = true;
			if (!was_mul && (idx == 12 || idx == 13)) was_div = true;
			if (was_div && (idx == 10 || idx == 11)) continue;
			if (was_mul && (idx == 12 || idx == 13)) continue;
			if ((was_div || was_mul) && (idx == 7 || idx == 9)) continue;
			if (idx == 6 || idx == 8) was_div = was_mul = false;
			if (idx >= ns) {
				idx -= ns;
				in |= imm[idx] << 26;
				if ((idx == 7 || idx == 9 || idx == 10 || idx == 11) && g.r31() % 3) in &= 0xffff07ff;
			} else {
				in = (in & 0xffffffc0) | special[idx];
			}
			t.code.push_back(in);
			break;
		}
	}
	t.code.push_back((g.r() & 0x03ffffc0) | ((g.r31() & 1) ? 0x0c : 0x0d));
}

void branch(Gen &g, RandTest &t)
{
	uint32_t type = g.r31() % 12, after = g.r31() % 3;
	uint32_t off = 1 + g.r31() % 10;
	uint32_t &r1 = t.reg[1], &r2 = t.reg[2];
	switch (type) {
	case 0: r1 = 1; r2 = after == 1 ? 2 : 1; t.code.push_back((0x04u << 26) | (1 << 21) | (2 << 16) | off); break;
	case 1: r1 = after == 1 ? 0x80000000 : 1; t.code.push_back((0x01u << 26) | (1 << 21) | (0x01 << 16) | off); break;
	case 2: r1 = after == 0 ? 0 : after == 1 ? 0x80000000 : 1; t.code.push_back((0x01u << 26) | (1 << 21) | (0x11 << 16) | off); break;
	case 3:
		r1 = after == 1 ? ((g.r31() & 1) ? 0 : 0x80000000) : 1;
		t.code.push_back((0x07u << 26) | (1 << 21) | ((g.r31() % 3 == 0 ? g.r() & 0x1f : 0) << 16) | off);
		break;
	case 4:
		r1 = after == 0 ? 0x80000000 : after == 1 ? 1 : 0;
		t.code.push_back((0x06u << 26) | (1 << 21) | ((g.r31() % 3 == 0 ? g.r() & 0x1f : 0) << 16) | off);
		break;
	case 5: r1 = after == 0 ? 0x80000000 : after == 1 ? ((g.r31() & 1) ? 0 : 1) : 0xffffffff;
		t.code.push_back((0x01u << 26) | (1 << 21) | off); break;
	case 6: r1 = after == 0 ? 0x80000000 : after == 1 ? ((g.r31() & 1) ? 0 : 1) : 0xffffffff;
		t.code.push_back((0x01u << 26) | (1 << 21) | (0x10 << 16) | off); break;
	case 7: r1 = 1; r2 = after == 0 ? 2 : after == 1 ? 1 : 3; t.code.push_back((0x05u << 26) | (1 << 21) | (2 << 16) | off); break;
	case 8: t.code.push_back((0x02u << 26) | (((RandTest::BLOCK >> 2) & 0x3ffffff) | off)); break;
	case 9: t.code.push_back((0x03u << 26) | (((RandTest::BLOCK >> 2) & 0x3ffffff) | off)); break;
	case 10:
		r1 = RandTest::BLOCK | (off << 2) | ((g.r31() & 1) ? 0 : 1);
		t.code.push_back((1 << 21) | ((g.r() & 0x1f) << 16) | ((g.r() & 0x1f) << 11) | ((g.r() & 0x1f) << 6) | 0x09);
		break;
	default:
		r1 = RandTest::BLOCK | (off << 2) | (g.r31() % 3 == 0 ? 1 : 0);
		r2 = after == 1 ? 1 : 0;
		t.code.push_back((1 << 21) | ((g.r() & 0x1f) << 16) | (2 << 11) | ((g.r() & 0x1f) << 6) | 0x08);
		break;
	}
	t.code.push_back(after == 2 ? 0x0c : 0);       // delay slot: SYSCALL or NOP
	for (int i = 0; i < 10; i++) t.code.push_back((g.r() & 0x03ffffc0) | 0x0c);
}

void data(Gen &g, RandTest &t)
{
	bool cacheable = g.r31() & 1;
	uint32_t base = cacheable ? 0x81000000 : 0xa1000000;
	uint32_t scope = cacheable ? 10 : 65536;
	uint32_t loading = 0;
	t.reg[1] = base;
	auto mis = [&](uint32_t n) { return g.r31() % 5 == 0 ? n : 0u; };
	for (int k = 0; k < 100; k++) {
		uint32_t type = g.r31() % 12;
		uint32_t st = 2 + g.r31() % 30;
		while (st == loading) st = 2 + g.r31() % 30;
		uint32_t ld = 2 + g.r31() % 30;
		uint32_t o = g.r31() % scope, w;
		switch (type) {
		case 0:  w = (0x20u << 26) | (ld << 16) | o; loading = ld; break;                                  // LB
		case 1:  w = (0x24u << 26) | (ld << 16) | o; loading = ld; break;                                  // LBU
		case 2:  w = (0x21u << 26) | (ld << 16) | ((o & 0xfffe) | mis(1)); loading = ld; break;            // LH
		case 3:  w = (0x25u << 26) | (ld << 16) | ((o & 0xfffe) | mis(1)); loading = ld; break;            // LHU
		case 4:  w = (0x23u << 26) | (ld << 16) | ((o & 0xfffc) | mis(1 + g.r31() % 3)); loading = ld; break; // LW
		case 5:  w = (0x22u << 26) | (ld << 16) | o; loading = ld; break;                                  // LWL
		case 6:  w = (0x26u << 26) | (ld << 16) | o; loading = ld; break;                                  // LWR
		case 7:  w = (0x28u << 26) | (st << 16) | o; loading = 0; break;                                   // SB
		case 8:  w = (0x29u << 26) | (st << 16) | ((o & 0xfffe) | mis(1)); loading = 0; break;            // SH
		case 9:  w = (0x2bu << 26) | (st << 16) | ((o & 0xfffc) | mis(1 + g.r31() % 3)); loading = 0; break; // SW
		case 10: w = (0x2au << 26) | (st << 16) | o; loading = 0; break;                                   // SWL
		default: w = (0x2eu << 26) | (st << 16) | o; loading = 0; break;                                   // SWR
		}
		t.code.push_back(w | (1 << 21));
	}
	t.data_base = base & 0x1fffffff;
	t.data.resize(65536 / 4);
	for (auto &d : t.data) d = g.r();
	t.code.push_back((g.r() & 0x03ffffc0) | 0x0c);
}

uint32_t syscall(Gen &g) { return (g.r() & 0x03ffffc0) | 0x0c; }

void exception(Gen &g, RandTest &t, bool no_tlb_ops)
{
	cp0_state(g, t);
	uint32_t w = 0;
	for (;;) {
		switch (g.r31() % 14) {
		case 0:  w = syscall(g); break;
		case 1:  w = (g.r() & 0x03ffffc0) | 0x0d; break;                    // BREAK
		case 2:  w = (g.r() & 0x0c1fffff) | (0x4u << 28) | (0x02 << 21); break; // CFCz
		case 3:  w = (g.r() & 0x0c1fffff) | (0x4u << 28) | (0x06 << 21); break; // CTCz
		case 4:  w = (g.r() & 0x0fffffff) | (0xcu << 28); break;            // LWCz
		case 5:  w = (g.r() & 0x0fffffff) | (0xeu << 28); break;            // SWCz
		case 6:  w = (g.r() & 0x001f07ff) | (0x4u << 28) | (1 << 26) | (0x02 << 21); break; // CFC1 $0
		case 7:  w = (g.r() & 0x0c1fffff) | (0x4u << 28); break;            // MFCz
		case 8:  w = (g.r() & 0x001fffff) | (0x4u << 28); break;            // MFC0
		case 9:  w = (g.r() & 0x0c1fffff) | (0x4u << 28) | (0x04 << 21); break; // MTCz
		case 10: w = (g.r() & 0x001fffff) | (0x4u << 28) | (0x04 << 21); break; // MTC0
		case 11: w = (g.r() & 0x0dffffff) | (0x4u << 28) | (1 << 25); break;    // COPz
		case 12: w = (g.r() & 0x01ffffff) | (0x4u << 28) | (1 << 25); break;    // COP0
		default: w = (g.r() & 0x01ffffc0) | (0x4u << 28) | (1 << 25) | 0x10; break; // RFE
		}
		bool tlbop = (w >> 26) == 0x10 && (w & (1 << 25)) && ((w & 0x3f) == 1 || (w & 0x3f) == 2 ||
		             (w & 0x3f) == 6 || (w & 0x3f) == 8);
		if (!(no_tlb_ops && tlbop)) break;
	}
	// isolated or swapped caches would hide the remaining stores
	if ((w >> 21) == 0x204 && ((w >> 11) & 31) == 12) t.reg[(w >> 16) & 31] &= ~0x30000u;
	t.code.push_back(w);
	for (int i = 0; i < 5; i++) t.code.push_back(syscall(g));
}

void interrupt(Gen &g, RandTest &t)
{
	cp0_state(g, t);
	t.code = { 0, 0, 0, syscall(g) };
	t.irq_line = g.r31() % 2;
	t.irq_at = 1;
}

void tlbcmd(Gen &g, RandTest &t)
{
	cp0_state(g, t);
	t.tlb = true;
	for (int i = 0; i < 64; i++) t.tlb_hi[i] = (g.r() & 0xfffff) << 12;
	for (int i = 0; i < 100; i++) {
		static const uint32_t fn[] = { 0x10, 0x06, 0x02, 0x01, 0x08 };   // RFE TLBWR TLBWI TLBR TLBP
		uint32_t k = g.r31() % 5;
		t.code.push_back((g.r() & 0x01ffffc0) | (0x4u << 28) | (1 << 25) | fn[k]);
		if (k == 1 || k == 2) t.code.push_back(syscall(g));
	}
	for (int i = 0; i < 5; i++) t.code.push_back(syscall(g));
}

// one mapped entry: vpn, pfn, ASID mostly matching EntryHi, random N D V G
void map(Gen &g, RandTest &t, int i, uint32_t va, uint32_t pa)
{
	uint32_t asid = (g.r31() % 5 == 0) ? g.r31() % 0x1f : (t.entryhi >> 6) & 0x3f;
	t.tlb_hi[i] = (va & 0xfffff000) | (asid << 6);
	t.tlb_lo[i] = (pa & 0xfffff000) | ((g.r() & 0xf) << 8);
}

void tlbmapped(Gen &g, RandTest &t)
{
	cp0_state(g, t);
	t.tlb = true;
	t.pc = (g.r31() % 2) ? 0x00091000 : 0xf0001000;
	t.code_pa = 0x5000;
	map(g, t, 55, t.pc, t.code_pa);
}

void tlbdata(Gen &g, RandTest &t)
{
	tlbmapped(g, t);
	uint32_t vdata = (g.r31() % 2) ? 0x000c1000 : 0xf01c1000, pdata = 0x000a0000;
	for (uint32_t i = 0; i < 14; i++)
		map(g, t, 5 + i, vdata - (8 - i) * 4096, pdata - (8 - i) * 4096);
	t.reg[1] = vdata;
	uint32_t loading = 0;
	for (int k = 0; k < 100; k++) {
		uint32_t type = g.r31() % 12;
		uint32_t st = 2 + g.r31() % 30;
		while (st == loading) st = 2 + g.r31() % 30;
		uint32_t ld = 2 + g.r31() % 30;
		uint32_t o = g.r31() % 65536, w;
		auto mis = [&](uint32_t n) { return g.r31() % 5 == 0 ? n : 0u; };
		switch (type) {
		case 0:  w = (0x20u << 26) | (ld << 16) | o; loading = ld; break;
		case 1:  w = (0x24u << 26) | (ld << 16) | o; loading = ld; break;
		case 2:  w = (0x21u << 26) | (ld << 16) | ((o & 0xfffe) | mis(1)); loading = ld; break;
		case 3:  w = (0x25u << 26) | (ld << 16) | ((o & 0xfffe) | mis(1)); loading = ld; break;
		case 4:  w = (0x23u << 26) | (ld << 16) | ((o & 0xfffc) | mis(1 + g.r31() % 3)); loading = ld; break;
		case 5:  w = (0x22u << 26) | (ld << 16) | o; loading = ld; break;
		case 6:  w = (0x26u << 26) | (ld << 16) | o; loading = ld; break;
		case 7:  w = (0x28u << 26) | (st << 16) | o; loading = 0; break;
		case 8:  w = (0x29u << 26) | (st << 16) | ((o & 0xfffe) | mis(1)); loading = 0; break;
		case 9:  w = (0x2bu << 26) | (st << 16) | ((o & 0xfffc) | mis(1 + g.r31() % 3)); loading = 0; break;
		case 10: w = (0x2au << 26) | (st << 16) | o; loading = 0; break;
		default: w = (0x2eu << 26) | (st << 16) | o; loading = 0; break;
		}
		t.code.push_back(w | (1 << 21));
	}
	t.data_base = pdata;
	t.data.resize(65536 / 4);
	for (auto &d : t.data) d = g.r();
	t.code.push_back(syscall(g));
}

void tlbfetch(Gen &g, RandTest &t)
{
	tlbmapped(g, t);
	t.reg[1] = 5;
	for (int i = 0; i < 10; i++) t.code.push_back(0);
	t.code.push_back((0x08u << 26) | (1 << 21) | (1 << 16) | 0xffff);      // addi r1, r1, -1
	t.code.push_back((0x04u << 26) | (1 << 16) | 2);                       // beq r0, r1, +2
	t.code.push_back(0);
	t.code.push_back((0x02u << 26) | ((t.pc >> 2) & 0x3ffffff));          // j pc
	t.code.push_back(0);
	t.code.push_back(syscall(g));
}

// Every encoding that selects an operation, in turn: primary opcodes,
// SPECIAL functions, REGIMM rt, COPz rs, BCz rt and COPz functions. Other
// fields random; branch offsets and register values keep targets near the
// block.
void opsweep(Gen &g, RandTest &t, bool no_tlb_ops)
{
	static uint32_t n = 0;
	cp0_state(g, t);
	uint32_t w;
	for (;;) {
		uint32_t k = n++ % (64 + 64 + 32 + 4 * (32 + 32 + 64));
		uint32_t f = g.r() & 0x03ffffff;
		if (k < 64)       w = (k << 26) | f;
		else if (k < 128) w = (f & ~0x3fu) | (k - 64);
		else if (k < 160) w = (1u << 26) | (f & ~(0x1fu << 16)) | ((k - 128) << 16);
		else {
			k -= 160;
			uint32_t z = k / 128, s = k % 128;
			w = ((0x10u + z) << 26);
			if (s < 32)      w |= (f & ~(0x1fu << 21)) | (s << 21);
			else if (s < 64) w |= (f & 0xffff) | (0x08u << 21) | ((s - 32) << 16);
			else             w |= (f & 0x01ffffc0) | (1u << 25) | (s - 64);
		}
		uint32_t op = w >> 26, fn = w & 0x3f;
		bool tlbop = op == 0x10 && (w & (1 << 25)) && (fn == 1 || fn == 2 || fn == 6 || fn == 8);
		if (!(no_tlb_ops && tlbop)) break;
	}
	uint32_t op = w >> 26;
	if (op == 0x02 || op == 0x03) w = (w & 0xfc000000) | ((RandTest::BLOCK >> 2) & 0x3ffffff) | (1 + g.r31() % 6);
	else if (op == 0x01 || (op >= 0x04 && op <= 0x07) || ((op >> 2) == 0x04 && ((w >> 21) & 31) == 0x08))
		w = (w & 0xffff0000) | (1 + g.r31() % 6);
	for (int i = 1; i < 32; i++)
		t.reg[i] = RandTest::BLOCK + 4 * (1 + g.r31() % 6) + (g.r31() % 8 == 0 ? g.r31() % 4 : 0);
	t.code.push_back(w);
	for (int i = 0; i < 8; i++) t.code.push_back(syscall(g));
}


// FP bit patterns: specials, near the overflow/underflow edges, small
// integers, plain normals.
uint32_t fp32(Gen &g)
{
	static const uint32_t sp[] = { 0x00000000, 0x80000000, 0x7f800000, 0xff800000, 0x7fc00000,
		0x7fbfffff, 0x7f800001, 0x00000001, 0x807fffff, 0x00800000, 0x3f800000, 0xbf800000,
		0x7f7fffff, 0x4f000000, 0xcf000000, 0x40000000 };
	uint32_t const s = g.r() & 0x80000000, m = g.r() & 0x7fffff;
	switch (g.r31() % 8) {
	case 0:  return sp[g.r31() % 16];
	case 1:  return g.r31() % 2 ? g.r() % 64 : uint32_t(-int32_t(g.r() % 64));   // integers for CVT.S.W
	case 2:  return s | ((1 + g.r31() % 30) << 23) | m;                         // tiny
	case 3:  return s | ((225 + g.r31() % 29) << 23) | m;                       // huge
	case 4:  return g.r();
	default: return s | ((112 + g.r31() % 32) << 23) | m;                       // ordinary
	}
}

void fp64(Gen &g, uint32_t &lo, uint32_t &hi)
{
	uint32_t const s = g.r() & 0x80000000, m = g.r() & 0xfffff;
	lo = g.r31() % 4 ? g.r() : 0;
	switch (g.r31() % 8) {
	case 0:  hi = s | (g.r31() % 2 ? 0x7ff00000 : 0) | (g.r31() % 2 ? m : 0); break;  // zero, inf, NaN, denormal
	case 1:  hi = s | ((1 + g.r31() % 60) << 20) | m; break;                         // tiny
	case 2:  hi = s | ((1990 + g.r31() % 57) << 20) | m; break;                      // huge
	case 3:  hi = s | ((1000 + g.r31() % 48) << 20) | m; lo &= 0xffff0000; break;
	case 4:  hi = g.r(); break;
	default: hi = s | ((1008 + g.r31() % 32) << 20) | m; break;
	}
}

// COP1 streams: FGRs loaded by MTC1/LWC1, random FCR31, then arithmetic,
// converts, compares with BC1T/BC1F (often straight after the compare),
// MFC1/MTC1/CFC1/CTC1 and LWC1/SWC1, mixed with integer instructions.
void fpu(Gen &g, RandTest &t)
{
	auto cop1 = [](uint32_t rs, uint32_t rt, uint32_t rd, uint32_t sa, uint32_t fn) {
		return (0x11u << 26) | (rs << 21) | (rt << 16) | (rd << 11) | (sa << 6) | fn;
	};
	bool const cacheable = g.r31() & 1;
	uint32_t const base = cacheable ? 0x81000000 : 0xa1000000;
	auto mem_off = [&]() { return (cacheable ? g.r31() % 64 : g.r31() % 16384) * 4 - (g.r31() % 2 ? 0 : 32768) + (g.r31() % 40 == 0 ? 2 : 0); };
	if (g.r31() % 16) t.sr |= 0x20000000;                     // CU1
	t.reg[1] = base;
	for (int i = 2; i < 26; i++) t.reg[i] = fp32(g);
	t.data_base = base & 0x1fffffff;
	t.data.resize(65536 / 4);
	for (size_t i = 0; i < t.data.size(); i += 2) fp64(g, t.data[i], t.data[i + 1]);
	if (g.r31() % 2) for (auto &d : t.data) if (g.r31() % 2) d = fp32(g);

	// FCR31: RM, flags, enables (none, some or all), C; rarely a cause
	uint32_t en = g.r31() % 2 ? 0 : g.r31() % 2 ? g.r() & 0x1f : 0x1f;
	t.reg[28] = (g.r() & 0x7f) | (en << 7) | (g.r31() % 16 == 0 ? g.r() & 0x3f000 : 0) | (g.r() & 0x800000);
	t.code.push_back(cop1(6, 28, 31, 0, 0));                  // ctc1 r28, $31
	for (uint32_t f = 0; f < 32; f += 2) {
		uint32_t lo, hi;
		fp64(g, lo, hi);
		uint32_t const k = g.r31() % 3;
		for (uint32_t h = 0; h < 2; h++) {
			uint32_t const r = f + h;
			if (k == 0) t.code.push_back(cop1(4, 2 + g.r31() % 24, r, 0, 0));      // mtc1
			else {
				uint32_t const o = (g.r31() % 2048) * 4;
				t.data[o / 4 + 8192] = h ? hi : lo;
				if (k == 2 && g.r31() % 2) t.data[o / 4 + 8192] = fp32(g);
				t.code.push_back((0x31u << 26) | (1 << 21) | (r << 16) | o);      // lwc1
			}
		}
	}

	bool prev_br = false;
	for (int k = 0; k < 60; k++) {
		uint32_t const fs = g.r31() % 32, ft = g.r31() % 32, fd = g.r31() % 32, gr = 2 + g.r31() % 24;
		uint32_t w, sel = g.r31() % 100;
		if (prev_br && sel >= 28 && sel < 40) sel = 0;           // no branch in a delay slot
		if (sel < 28) {
			static const uint32_t fn[] = { 0, 1, 2, 3, 5, 6, 7, 0x20, 0x21, 0x24 };
			uint32_t const fmt = g.r31() % 8 == 0 ? 20 : 16 + g.r31() % 2;
			w = cop1(fmt, ft, fs, fd, fmt == 20 ? 0x20 + g.r31() % 2 : fn[g.r31() % 10]);
		} else if (sel < 36) {
			w = cop1(16 + g.r31() % 2, ft, fs, 0, 0x30 + g.r31() % 16);         // c.cond
		} else if (sel < 40) {
			w = cop1(8, g.r31() % 2, 0, 0, 0) | (1 + g.r31() % 3);             // bc1f/bc1t
		} else if (sel < 50) {
			w = cop1(0, gr, fs, 0, 0);                                         // mfc1
		} else if (sel < 56) {
			w = cop1(4, gr, fs, 0, 0);                                         // mtc1
		} else if (sel < 62) {
			w = cop1(2, gr, g.r31() % 4 ? 31 : g.r31() % 32, 0, 0);           // cfc1
		} else if (sel < 63) {
			w = cop1(6, gr, g.r31() % 8 ? 31 : g.r31() % 32, 0, 0);           // ctc1
		} else if (sel < 71) {
			w = (0x31u << 26) | (1 << 21) | (ft << 16) | (mem_off() & 0xffff);  // lwc1
		} else if (sel < 79) {
			w = (0x39u << 26) | (1 << 21) | (ft << 16) | (mem_off() & 0xffff);  // swc1
		} else if (sel < 80) {
			w = cop1(g.r31() % 32, g.r31() % 32, fs, fd, g.r31() % 64);       // any COP1 encoding
			if (((w >> 21) & 31) == 8) w &= ~0xffffu;
		} else if (sel < 92) {
			w = (gr << 21) | ((2 + g.r31() % 24) << 16) | ((2 + g.r31() % 24) << 11) | 0x21;  // addu
		} else {
			w = 0;
		}
		prev_br = ((w >> 26) == 0x11 && ((w >> 21) & 31) == 8);
		t.code.push_back(w);
	}
	for (int i = 0; i < 4; i++) t.code.push_back(syscall(g));
}

} // namespace

bool aorand_gen(const std::string &kind, std::mt19937 &rng, RandTest &t, bool no_tlb_ops)
{
	Gen g{rng};
	t = RandTest();
	state(g, t);
	if (kind == "arith") arith(g, t);
	else if (kind == "branch") branch(g, t);
	else if (kind == "data") data(g, t);
	else if (kind == "exception") exception(g, t, no_tlb_ops);
	else if (kind == "interrupt") interrupt(g, t);
	else if (kind == "tlbcmd") tlbcmd(g, t);
	else if (kind == "tlbdata") tlbdata(g, t);
	else if (kind == "tlbfetch") tlbfetch(g, t);
	else if (kind == "opsweep") opsweep(g, t, no_tlb_ops);
	else if (kind == "fpu") fpu(g, t);
	else return false;
	return true;
}
