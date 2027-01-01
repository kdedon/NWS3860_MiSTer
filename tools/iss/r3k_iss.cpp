// r3k_iss: MIPS R3000A + R3010 reference model. Cache, TLB and exception
// semantics follow MAME's mips1.cpp unless noted "R3000:"; for those parts:
//
// Copyright Aaron Giles, Patrick Mackinlay
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder nor the names of its
//    contributors may be used to endorse or promote products derived from
//    this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
// IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
// TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
// PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
// TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
// LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
// NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
// SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
#include "r3k_iss.h"
#include <cstring>
extern "C" {
#include "softfloat.h"
}

namespace r3k {

enum : u32 {
	SR_IEc = 1u << 0, SR_KUc = 1u << 1, SR_KUIE = 0x3f, SR_IM = 0xff00,
	SR_IsC = 1u << 16, SR_SwC = 1u << 17, SR_PZ = 1u << 18, SR_CM = 1u << 19, SR_PE = 1u << 20,
	SR_TS = 1u << 21, SR_BEV = 1u << 22, SR_RE = 1u << 25,
	SR_CU0 = 1u << 28,
	CAUSE_BD = 1u << 31, CAUSE_IP = 0xff00, CAUSE_SWIP = 0x300,
	EH_VPN = 0xfffff000, EH_ASID = 0x00000fc0,
	EL_PFN = 0xfffff000, EL_N = 1u << 11, EL_D = 1u << 10, EL_V = 1u << 9, EL_G = 1u << 8,
	// FCR31
	FCR_RM = 3, FCR_FLAGS = 0x7c, FCR_EN = 0xf80, FCR_CAUSE = 0x3f000, FCR_CE = 1u << 17, FCR_C = 1u << 23,
};
enum { C0_INDEX = 0, C0_RANDOM = 1, C0_ENTRYLO = 2, C0_CONTEXT = 4, C0_BADVADDR = 8,
	C0_ENTRYHI = 10, C0_SR = 12, C0_CAUSE = 13, C0_EPC = 14, C0_PRID = 15 };

static inline u32 sext16(u32 v) { return u32(s32(int16_t(v))); }

std::string Retire::str() const
{
	char b[160];
	std::string s;
	snprintf(b, sizeof b, "%8llu %08x %08x", (unsigned long long)n, pc, insn);
	s = b;
	if (exc != EXC_NONE) { snprintf(b, sizeof b, " %s=%d", irq ? "IRQ" : "EXC", exc); s += b; }
	if (gpr > 0) { snprintf(b, sizeof b, " r%d=%08x", gpr, gpr_val); s += b; }
	if (hi_w) { snprintf(b, sizeof b, " hi=%08x", hi); s += b; }
	if (lo_w) { snprintf(b, sizeof b, " lo=%08x", lo); s += b; }
	for (auto &m : mem) {
		snprintf(b, sizeof b, " %s[%08x%s]=%08x/%x", m.write ? "st" : "ld", m.paddr, m.uncached ? "u" : "", m.data, m.be);
		s += b;
	}
	for (auto &c : cp0) { snprintf(b, sizeof b, " c0r%d=%08x", c.first, c.second); s += b; }
	for (auto &f : fpr) {
		if (f.first == 32) snprintf(b, sizeof b, " fcr31=%08x", f.second);
		else snprintf(b, sizeof b, " f%d=%08x", f.first, f.second);
		s += b;
	}
	return s;
}

Cpu::Cpu(Bus &bus, const Config &cfg) : bus_(bus), cfg_(cfg)
{
	ic_.assign(cfg_.icache_bytes / 4, Line{0, 0, false});
	dc_.assign(cfg_.dcache_bytes / 4, Line{0, 0, false});
	reset();
}

void Cpu::reset()
{
	memset(r_, 0, sizeof r_);
	memset(cp0_, 0, sizeof cp0_);
	hi_ = lo_ = 0;
	pc_ = 0xbfc00000;
	cp0_[C0_SR] = SR_BEV;          // R3000: TS, SwC, KUc, IEc cleared; rest undefined
	cp0_[C0_PRID] = cfg_.prid;
	random_ = 63;
	in_delay_ = branch_pending_ = false;
	ld_reg_ = 0;
	fcr31_ = 0;
	softfloat_detectTininess = softfloat_tininess_beforeRounding;
}

// ---------------------------------------------------------------- exceptions

void Cpu::enter_exception(int exc, bool refill, int ce)
{
	u32 &sr = cp0_[C0_SR], &cause = cp0_[C0_CAUSE];
	cp0_[C0_EPC] = in_delay_ ? cur_pc_ - 4 : cur_pc_;
	cause = (cause & CAUSE_IP) | (u32(exc) << 2) | (u32(ce & 3) << 28) | (in_delay_ ? CAUSE_BD : 0);
	sr = (sr & ~SR_KUIE) | ((sr << 2) & 0x3c);
	if (refill) pc_ = (sr & SR_BEV) ? 0xbfc00100 : 0x80000000;
	else pc_ = (sr & SR_BEV) ? 0xbfc00180 : 0x80000080;
	branch_pending_ = false;
	note_cp0(C0_EPC); note_cp0(C0_CAUSE); note_cp0(C0_SR);
	if (rec_) rec_->exc = exc;
}

void Cpu::raise(int exc, bool refill, int ce)
{
	enter_exception(exc, refill, ce);
	throw Fault{};
}

void Cpu::note_cp0(int r)
{
	if (!rec_) return;
	u32 v = rd_cp0(r);
	for (auto &c : rec_->cp0) if (c.first == r) { c.second = v; return; }
	rec_->cp0.push_back({r, v});
}

// ---------------------------------------------------------------- translation

Cpu::Seg Cpu::translate(u32 &addr, int tr)
{
	u32 const va = addr;
	u32 &sr = cp0_[C0_SR];
	if (va & 0x80000000) {
		if (sr & SR_KUc) {
			cp0_[C0_BADVADDR] = va; note_cp0(C0_BADVADDR);
			raise(tr == TR_WRITE ? EXC_ADES : EXC_ADEL);
		}
		if ((va & 0xe0000000) == 0x80000000) { addr = va & 0x1fffffff; return SEG_CACHED; }
		if ((va & 0xe0000000) == 0xa0000000) { addr = va & 0x1fffffff; return SEG_UNCACHED; }
	}
	// kuseg or kseg2: TLB (fully associative, 64 entries). R3000: a multiple
	// match sets SR.TS; the translation is then undefined (lowest entry used).
	u32 const ehi = cp0_[C0_ENTRYHI];
	bool const refill = !(va & 0x80000000);
	int i = tlb_match((va & EH_VPN) | (ehi & EH_ASID));
	if (i >= 0) {
		int exc = EXC_NONE;
		if (!(tlb_lo_[i] & EL_V)) exc = tr == TR_WRITE ? EXC_TLBS : EXC_TLBL;
		else if (tr == TR_WRITE && !(tlb_lo_[i] & EL_D)) exc = EXC_MOD;
		if (exc != EXC_NONE) {
			cp0_[C0_BADVADDR] = va;
			cp0_[C0_ENTRYHI] = (va & EH_VPN) | (ehi & EH_ASID);
			cp0_[C0_CONTEXT] = (cp0_[C0_CONTEXT] & 0xffe00000) | ((va >> 10) & 0x001ffffc);
			note_cp0(C0_BADVADDR); note_cp0(C0_ENTRYHI); note_cp0(C0_CONTEXT);
			raise(exc, false);
		}
		addr = (tlb_lo_[i] & EL_PFN) | (va & 0xfff);
		return (tlb_lo_[i] & EL_N) ? SEG_UNCACHED : SEG_CACHED;
	}
	cp0_[C0_BADVADDR] = va;
	cp0_[C0_ENTRYHI] = (va & EH_VPN) | (ehi & EH_ASID);
	cp0_[C0_CONTEXT] = (cp0_[C0_CONTEXT] & 0xffe00000) | ((va >> 10) & 0x001ffffc);
	note_cp0(C0_BADVADDR); note_cp0(C0_ENTRYHI); note_cp0(C0_CONTEXT);
	raise(tr == TR_WRITE ? EXC_TLBS : EXC_TLBL, refill);
}

int Cpu::tlb_match(u32 key)
{
	int first = -1, n = 0;
	for (int i = 0; i < 64; i++) {
		u32 const mask = (tlb_lo_[i] & EL_G) ? EH_VPN : (EH_VPN | EH_ASID);
		if ((tlb_hi_[i] & mask) != (key & mask)) continue;
		if (first < 0) first = i;
		n++;
	}
	if (n > 1 && !(cp0_[C0_SR] & SR_TS)) { cp0_[C0_SR] |= SR_TS; note_cp0(C0_SR); }
	return first;
}

// ---------------------------------------------------------------- memory

// Reads the aligned block around pa into c, in order. A bus error ends the
// block; the words before it stay.
bool Cpu::refill(std::vector<Line> &c, u32 pa, u32 words, bool ifetch)
{
	u32 const mask = ~(u32(c.size() * 4) - 1);
	u32 const base = pa & ~(4 * words - 1);
	for (u32 i = 0; i < words; i++) {
		u32 a = base + 4 * i, d;
		if (!bus_.read32(a, d, ifetch)) return false;
		c[(a >> 2) & (c.size() - 1)] = Line{a & mask, d, true};
	}
	return true;
}

u32 Cpu::fetch(u32 va)
{
	if (va & 3) { cp0_[C0_BADVADDR] = va; note_cp0(C0_BADVADDR); raise(EXC_ADEL); }
	u32 pa = va;
	Seg s = translate(pa, TR_FETCH);
	u32 data;
	if (s == SEG_CACHED) {
		auto &c = cache_for(true);
		Line &l = c[(pa >> 2) & (c.size() - 1)];
		if ((!l.valid || l.tag != (pa & ~(u32(c.size() * 4) - 1))) && !refill(c, pa, cfg_.irefill, true))
			raise(EXC_IBE);
		data = l.data;
	} else if (!bus_.read32(pa, data, true)) raise(EXC_IBE);
	return data;
}

u32 Cpu::load(u32 va, int size, bool aligned)
{
	if (aligned && (va & (size - 1))) { cp0_[C0_BADVADDR] = va; note_cp0(C0_BADVADDR); raise(EXC_ADEL); }
	u32 &sr = cp0_[C0_SR];
	u32 word;
	MemOp m{va, 0, 0, 0, false, false};
	if (sr & SR_IsC) {
		// isolated: loads always come from the data cache; CM reports the miss
		u32 pa = va & 0x1ffffffc;
		auto &c = cache_for(false);
		Line &l = c[(pa >> 2) & (c.size() - 1)];
		bool miss = !l.valid || l.tag != (pa & ~(u32(c.size() * 4) - 1));
		sr = miss ? (sr | SR_CM) : (sr & ~SR_CM);
		note_cp0(C0_SR);
		word = l.data;
		m.paddr = pa; m.uncached = false;
	} else {
		u32 pa = va;
		Seg s = translate(pa, TR_READ);
		pa &= ~3u;
		m.paddr = pa;
		if (s == SEG_CACHED) {
			auto &c = cache_for(false);
			Line &l = c[(pa >> 2) & (c.size() - 1)];
			if ((!l.valid || l.tag != (pa & ~(u32(c.size() * 4) - 1))) && !refill(c, pa, cfg_.drefill, false))
				raise(EXC_DBE);
			word = l.data;
		} else {
			m.uncached = true;
			if (!bus_.read32(pa, word, false)) raise(EXC_DBE);
		}
	}
	m.data = word; m.be = 0xf;
	if (rec_) rec_->mem.push_back(m);
	return word;
}

void Cpu::store(u32 va, u32 data, u8 be, int size, bool aligned)
{
	if (aligned && (va & (size - 1))) { cp0_[C0_BADVADDR] = va; note_cp0(C0_BADVADDR); raise(EXC_ADES); }
	u32 &sr = cp0_[C0_SR];
	u32 bmask = 0;
	for (int i = 0; i < 4; i++) if (be & (1 << i)) bmask |= 0xffu << (8 * i);
	MemOp m{va, 0, data & bmask, be, true, false};
	if (sr & SR_IsC) {
		// isolated: word stores write the cache line, partial stores invalidate it
		u32 pa = va & 0x1ffffffc;
		auto &c = cache_for(false);
		Line &l = c[(pa >> 2) & (c.size() - 1)];
		u32 tag = pa & ~(u32(c.size() * 4) - 1);
		if (be == 0xf && aligned) l = Line{tag, data, true};
		else { l.tag = tag; l.valid = false; }
		m.paddr = pa;
	} else {
		u32 pa = va;
		Seg s = translate(pa, TR_WRITE);
		pa &= ~3u;
		m.paddr = pa;
		if (s == SEG_CACHED) {
			auto &c = cache_for(false);
			Line &l = c[(pa >> 2) & (c.size() - 1)];
			u32 tag = pa & ~(u32(c.size() * 4) - 1);
			bool hit = l.valid && l.tag == tag;
			if (be == 0xf) l = Line{tag, data, true};          // write-allocate full words
			else if (cfg_.pws_invalidate)                      // R2000: hit or miss
				l = Line{tag, (l.data & ~bmask) | (data & bmask), false};
			else if (hit) l.data = (l.data & ~bmask) | (data & bmask);
			// R3000: partial-store miss leaves the line alone (MAME); a real
			// R3000 does a read-modify-write of the line. Open question.
		} else m.uncached = true;
		// write-through; R3000: store bus errors arrive asynchronously (DEC: interrupt), so no DBE here
		bus_.write32(pa, data, be);
	}
	if (rec_) rec_->mem.push_back(m);
}

// ---------------------------------------------------------------- registers

void Cpu::wr(int rd, u32 v)
{
	if (rd == 0) return;
	r_[rd] = v;
	if (rec_) { rec_->gpr = rd; rec_->gpr_val = v; }
}

void Cpu::wr_delayed(int rt, u32 v)
{
	if (rt == 0) return;
	if (rec_) { rec_->gpr = rt; rec_->gpr_val = v; }
	if (!cfg_.load_delay) { r_[rt] = v; return; }
	ld_reg_ = rt; ld_val_ = v;
}

u32 Cpu::rd_cp0(int r)
{
	switch (r) {
	case C0_RANDOM: return random_ << 8;
	case C0_INDEX: case C0_ENTRYLO: case C0_CONTEXT: case C0_BADVADDR: case C0_ENTRYHI:
	case C0_SR: case C0_CAUSE: case C0_EPC: case C0_PRID: return cp0_[r];
	default: return 0;     // reserved
	}
}

void Cpu::wr_cp0(int r, u32 v)
{
	switch (r) {
	case C0_INDEX: cp0_[r] = v & 0x80003f00; break;      // P is writable (IDT: read-write register)
	case C0_ENTRYLO: cp0_[r] = v & 0xffffff00; break;
	case C0_CONTEXT: cp0_[r] = (cp0_[r] & 0x001ffffc) | (v & 0xffe00000); break;
	case C0_ENTRYHI: cp0_[r] = v & 0xffffffc0; break;
	// CU, RE, BEV, CM, PZ, SwC, IsC, IM, KU/IE. TS is read-only; PE is
	// write-one-to-clear and never set (IDT R3081 manual, Status register).
	case C0_SR: cp0_[r] = (v & 0xf24fff3f) | (cp0_[r] & SR_TS); break;
	case C0_CAUSE: cp0_[r] = (cp0_[r] & ~CAUSE_SWIP) | (v & CAUSE_SWIP); break;
	case C0_RANDOM: case C0_BADVADDR: case C0_PRID: case C0_EPC: return; // read-only (R3000: EPC is RO)
	default: return;      // reserved
	}
	note_cp0(r);
}

void Cpu::cpu_check(int cop)
{
	u32 sr = cp0_[C0_SR];
	bool usable = cop == 0 ? (!(sr & SR_KUc) || (sr & SR_CU0)) : bool(sr & (SR_CU0 << cop));
	if (!usable) raise(EXC_CPU, false, cop);
}

// ---------------------------------------------------------------- step


u8 Cpu::irq_lines()
{
	u8 l = cfg_.irq_external ? ext_ip_ : bus_.irq_lines();
	if (!cfg_.irq_external && cfg_.fpu && ((fcr31_ & FCR_CE) || ((fcr31_ >> 12) & (fcr31_ >> 7) & 0x1f)))
		l |= u8(1u << cfg_.fpu_irq);
	return l & 0x3f;
}

Retire Cpu::step()
{
	Retire rec;
	rec.n = n_++;
	rec_ = &rec;
	cur_pc_ = pc_;
	rec.pc = pc_;

	// load issued by the previous instruction, visible after this one
	int const prev_reg = ld_reg_; u32 const prev_val = ld_val_;
	ld_reg_ = 0;
	in_delay_ = branch_pending_;
	branch_pending_ = false;
	u32 const next_pc = in_delay_ ? branch_target_ : pc_ + 4;

	// hardware interrupt lines -> Cause.IP7..2 (FpInt from the FPU)
	u32 &cause = cp0_[C0_CAUSE];
	cause = (cause & ~0xfc00u) | (u32(irq_lines()) << 10);

	int direct = -1;
	try {
		u32 const sr = cp0_[C0_SR];
		// an FP operation that traps takes its own interrupt in cop1()
		fp_defer_ = false;
		if (force_irq_ && force_fp_ && cfg_.fpu && (sr & (SR_CU0 << 1))) {
			u32 const w = fetch(pc_);
			unsigned const rs = (w >> 21) & 31;
			fp_defer_ = (w >> 26) == 0x11 && rs != 0 && rs != 2 && rs != 4 && rs != 6 &&
			            !(rs == 8 && ((w >> 17) & 15) == 0);
		}
		if (fp_defer_) force_irq_ = force_fp_ = false;
		else if (force_irq_ || (!cfg_.irq_external && (cause & sr & CAUSE_IP) && (sr & SR_IEc))) {
			force_irq_ = force_fp_ = false;
			rec.irq = true;
			raise(EXC_INT);
		}
		u32 const op = fetch(pc_);
		rec.insn = op;
		ld_prev_reg_ = prev_reg; ld_prev_val_ = prev_val;
		exec(op);
		direct = rec.gpr;
		pc_ = next_pc;
	} catch (Fault &) {
		direct = -1;
	}
	// Retire the in-flight load unless this instruction wrote the same register
	// directly. A second load to it does not cancel the first: the first value
	// is "available to the second instruction after the load" (IDT R3081
	// manual, Load and Store Instructions).
	if (prev_reg && !(direct == prev_reg && ld_reg_ != prev_reg))
		r_[prev_reg] = prev_val;
	if (ld_reg_ && rec.exc != EXC_NONE) { ld_reg_ = 0; }
	r_[0] = 0;
	{	// Cause.IP follows the lines at the end of the step too
		u32 nc = (cause & ~0xfc00u) | (u32(irq_lines()) << 10);
		if (nc != cause) { cause = nc; note_cp0(C0_CAUSE); }
	}
	if (cfg_.random_per_insn) random_ = random_ <= 8 ? 63 : random_ - 1;
	rec_ = nullptr;
	return rec;
}

void Cpu::exec(u32 op)
{
	int const rs = (op >> 21) & 31, rt = (op >> 16) & 31, rd = (op >> 11) & 31, sa = (op >> 6) & 31;
	u32 const imm = sext16(op), uimm = op & 0xffff;
	u32 const a = r_[rs], b = r_[rt];
	// a not-taken branch still has a delay slot (Cause.BD)
	auto branch = [&](bool take) { branch_pending_ = true; branch_target_ = take ? pc_ + 4 + (imm << 2) : pc_ + 8; };
	auto rtval = [&]() { return (ld_prev_reg_ == rt && rt) ? ld_prev_val_ : r_[rt]; };

	switch (op >> 26) {
	case 0x00:
		switch (op & 63) {
		case 0x00: wr(rd, b << sa); break;
		case 0x02: wr(rd, b >> sa); break;
		case 0x03: wr(rd, u32(s32(b) >> sa)); break;
		case 0x04: wr(rd, b << (a & 31)); break;
		case 0x06: wr(rd, b >> (a & 31)); break;
		case 0x07: wr(rd, u32(s32(b) >> (a & 31))); break;
		case 0x08: branch_pending_ = true; branch_target_ = a; break;
		case 0x09: branch_pending_ = true; branch_target_ = a; wr(rd, pc_ + 8); break;
		case 0x0c: raise(EXC_SYS);
		case 0x0d: raise(EXC_BP);
		case 0x10: wr(rd, hi_); break;
		case 0x11: hi_ = a; rec_->hi_w = true; rec_->hi = hi_; break;
		case 0x12: wr(rd, lo_); break;
		case 0x13: lo_ = a; rec_->lo_w = true; rec_->lo = lo_; break;
		case 0x18: case 0x19: {
			u64 p = (op & 1) ? u64(a) * u64(b) : u64(s64(s32(a)) * s64(s32(b)));
			lo_ = u32(p); hi_ = u32(p >> 32);
			rec_->hi_w = rec_->lo_w = true; rec_->hi = hi_; rec_->lo = lo_;
			break;
		}
		case 0x1a: // R3000: x/0 -> lo = (x<0 ? 1 : -1), hi = x; 0x80000000/-1 -> lo = 0x80000000, hi = 0
			if (b == 0) { lo_ = s32(a) < 0 ? 1 : 0xffffffff; hi_ = a; }
			else if (a == 0x80000000 && b == 0xffffffff) { lo_ = 0x80000000; hi_ = 0; }
			else { lo_ = u32(s32(a) / s32(b)); hi_ = u32(s32(a) % s32(b)); }
			rec_->hi_w = rec_->lo_w = true; rec_->hi = hi_; rec_->lo = lo_;
			break;
		case 0x1b:
			if (b == 0) { lo_ = 0xffffffff; hi_ = a; } else { lo_ = a / b; hi_ = a % b; }
			rec_->hi_w = rec_->lo_w = true; rec_->hi = hi_; rec_->lo = lo_;
			break;
		case 0x20: { u32 s = a + b; if (~(a ^ b) & (a ^ s) & 0x80000000) raise(EXC_OV); wr(rd, s); break; }
		case 0x21: wr(rd, a + b); break;
		case 0x22: { u32 s = a - b; if ((a ^ b) & (a ^ s) & 0x80000000) raise(EXC_OV); wr(rd, s); break; }
		case 0x23: wr(rd, a - b); break;
		case 0x24: wr(rd, a & b); break;
		case 0x25: wr(rd, a | b); break;
		case 0x26: wr(rd, a ^ b); break;
		case 0x27: wr(rd, ~(a | b)); break;
		case 0x2a: wr(rd, s32(a) < s32(b)); break;
		case 0x2b: wr(rd, a < b); break;
		default: raise(EXC_RI);
		}
		break;
	case 0x01: // REGIMM; MIPS I ignores bit 17 (MAME hardware note)
		switch (rt & 0x1d) {
		case 0x00: branch(s32(a) < 0); break;
		case 0x01: branch(s32(a) >= 0); break;
		case 0x10: wr(31, pc_ + 8); branch(s32(a) < 0); break;
		case 0x11: wr(31, pc_ + 8); branch(s32(a) >= 0); break;
		default: raise(EXC_RI);
		}
		break;
	case 0x02: branch_pending_ = true; branch_target_ = ((pc_ + 4) & 0xf0000000) | ((op & 0x03ffffff) << 2); break;
	case 0x03: wr(31, pc_ + 8); branch_pending_ = true; branch_target_ = ((pc_ + 4) & 0xf0000000) | ((op & 0x03ffffff) << 2); break;
	case 0x04: branch(a == b); break;
	case 0x05: branch(a != b); break;
	case 0x06: branch(s32(a) <= 0); break;
	case 0x07: branch(s32(a) > 0); break;
	case 0x08: { u32 s = a + imm; if (~(a ^ imm) & (a ^ s) & 0x80000000) raise(EXC_OV); wr(rt, s); break; }
	case 0x09: wr(rt, a + imm); break;
	case 0x0a: wr(rt, s32(a) < s32(imm)); break;
	case 0x0b: wr(rt, a < imm); break;
	case 0x0c: wr(rt, a & uimm); break;
	case 0x0d: wr(rt, a | uimm); break;
	case 0x0e: wr(rt, a ^ uimm); break;
	case 0x0f: wr(rt, uimm << 16); break;
	case 0x10: cpu_check(0); cop0(op); break;
	case 0x11: cpu_check(1); cop1(op); break;              // no FPU: CpCond1 = 0
	case 0x12: cpu_check(2); break;
	case 0x13: cpu_check(3); break;
	case 0x20: { u32 va = a + imm; u32 w = load(va, 1); wr_delayed(rt, u32(s32(int8_t(w >> (8 * (lane(va) & 3)))))); break; }
	case 0x21: { u32 va = a + imm; u32 w = load(va, 2); wr_delayed(rt, u32(s32(int16_t(w >> (8 * (lane(va) & 2)))))); break; }
	case 0x22: { // LWL
		u32 va = a + imm; u32 w = load(va, 4, false);
		unsigned sh = ((lane(va) & 3) ^ 3) << 3;
		wr_delayed(rt, (rtval() & ~(0xffffffffu << sh)) | (w << sh));
		break;
	}
	case 0x23: { u32 va = a + imm; wr_delayed(rt, load(va, 4)); break; }
	case 0x24: { u32 va = a + imm; u32 w = load(va, 1); wr_delayed(rt, (w >> (8 * (lane(va) & 3))) & 0xff); break; }
	case 0x25: { u32 va = a + imm; u32 w = load(va, 2); wr_delayed(rt, (w >> (8 * (lane(va) & 2))) & 0xffff); break; }
	case 0x26: { // LWR
		u32 va = a + imm; u32 w = load(va, 4, false);
		unsigned sh = (lane(va) & 3) << 3;
		wr_delayed(rt, (rtval() & ~(0xffffffffu >> sh)) | (w >> sh));
		break;
	}
	case 0x28: { u32 va = a + imm, l = lane(va); store(va, b << (8 * (l & 3)), u8(1u << (l & 3)), 1); break; }
	case 0x29: { u32 va = a + imm, l = lane(va); store(va, b << (8 * (l & 2)), u8(3u << (l & 2)), 2); break; }
	case 0x2a: { // SWL
		u32 va = a + imm; unsigned sh = ((lane(va) & 3) ^ 3) << 3;
		store(va, b >> sh, u8(0xf >> (sh / 8)), 4, false);
		break;
	}
	case 0x2b: { u32 va = a + imm; store(va, b, 0xf, 4); break; }
	case 0x2e: { // SWR
		u32 va = a + imm; unsigned sh = (lane(va) & 3) << 3;
		store(va, b << sh, u8((0xf << (sh / 8)) & 0xf), 4, false);
		break;
	}
	case 0x31: { // LWC1 (R3010: no delay-slot use allowed; written immediately here)
		cpu_check(1);
		u32 va = a + imm; u32 w = load(va, 4);
		if (cfg_.fpu) { fpr_[rt] = w; rec_->fpr.push_back({rt, w}); }
		break;
	}
	case 0x39: { cpu_check(1); u32 va = a + imm; store(va, fpr_[rt], 0xf, 4); break; }
	case 0x30: case 0x38: raise(EXC_RI);       // LWC0/SWC0: not defined on R3000
	case 0x32: case 0x3a: cpu_check(2); break;
	case 0x33: case 0x3b: cpu_check(3); break;
	default: raise(EXC_RI);
	}
}

void Cpu::cop0(u32 op)
{
	int const rt = (op >> 16) & 31, rd = (op >> 11) & 31;
	switch ((op >> 21) & 31) {
	case 0x00: case 0x02: wr_delayed(rt, rd_cp0(rd)); break;        // MFC0, CFC0 (delay slot like loads)
	case 0x04: wr_cp0(rd, r_[rt]); break;                             // MTC0
	case 0x08: {                                                      // BC0F/BC0T
		int const tf = (op >> 16) & 31;
		if (tf > 1) { raise(EXC_RI); break; }
		branch_pending_ = true;
		branch_target_ = (tf == 1) == cpcond0_ ? pc_ + 4 + (sext16(op) << 2) : pc_ + 8;
		}
		break;
	case 0x10: case 0x11: case 0x12: case 0x13: case 0x14: case 0x15: case 0x16: case 0x17:
	case 0x18: case 0x19: case 0x1a: case 0x1b: case 0x1c: case 0x1d: case 0x1e: case 0x1f:
		switch (op & 0x3f) {
		case 0x01: { u32 i = (cp0_[C0_INDEX] >> 8) & 63; cp0_[C0_ENTRYHI] = tlb_hi_[i]; cp0_[C0_ENTRYLO] = tlb_lo_[i];
			note_cp0(C0_ENTRYHI); note_cp0(C0_ENTRYLO); break; }
		case 0x02: { u32 i = (cp0_[C0_INDEX] >> 8) & 63; tlb_hi_[i] = cp0_[C0_ENTRYHI]; tlb_lo_[i] = cp0_[C0_ENTRYLO]; break; }
		case 0x06: { u32 i = random_; tlb_hi_[i] = cp0_[C0_ENTRYHI]; tlb_lo_[i] = cp0_[C0_ENTRYLO]; break; }
		case 0x08: {
			int i = tlb_match(cp0_[C0_ENTRYHI]);
			cp0_[C0_INDEX] = i < 0 ? 0x80000000 : u32(i) << 8; note_cp0(C0_INDEX);
			break;
		}
		case 0x10: { u32 &sr = cp0_[C0_SR]; sr = (sr & ~0xfu) | ((sr >> 2) & 0xf); note_cp0(C0_SR); break; }
		default: raise(EXC_RI);
		}
		break;
	default: raise(EXC_RI);
	}
}

// ---------------------------------------------------------------- R3010
// Trap table of the IDT 79R3081 manual (R3010-compatible FPA), Table 6.9:
// the FPA never makes a NaN or a denormal. Reserved encodings, denormal or
// NaN operands and tiny results (before rounding) raise Unimplemented (E);
// invalid operations, sNaN operands and CVT.W overflow raise V when it is
// enabled, else E. A trap leaves everything but Cause unchanged; FpInt then
// interrupts on the FP instruction itself (EPC, BD).

static bool denorm_s(u32 v) { return ((v >> 23) & 0xff) == 0 && (v & 0x7fffff); }
static bool infnan_s(u32 v) { return ((v >> 23) & 0xff) == 0xff; }
static bool nan_s(u32 v) { return infnan_s(v) && (v & 0x7fffff); }
static bool denorm_d(u64 v) { return ((v >> 52) & 0x7ff) == 0 && (v & 0xfffffffffffffull); }
static bool infnan_d(u64 v) { return ((v >> 52) & 0x7ff) == 0x7ff; }
static bool nan_d(u64 v) { return infnan_d(v) && (v & 0xfffffffffffffull); }

enum : u32 { FC_I = 1, FC_O = 4, FC_Z = 8, FC_V = 16, FC_E = 32 };

void Cpu::fp_trap(u32 c)
{
	fcr31_ = (fcr31_ & ~FCR_CAUSE) | (c << 12);
	rec_->fpr.push_back({32, fcr31_});
	u32 const sr = cp0_[C0_SR];
	if (!(sr & SR_IEc) || !(sr & (0x400u << cfg_.fpu_irq))) return;
	u32 &cause = cp0_[C0_CAUSE];
	cause |= 0x400u << cfg_.fpu_irq;
	rec_->irq = rec_->fptrap = true;
	raise(EXC_INT);
}

// Arithmetic, convert, compare and reserved encodings. Returns true on a trap.
bool Cpu::fp_op(u32 op)
{
	unsigned const fmt = (op >> 21) & 31, ft = (op >> 16) & 31, fs = (op >> 11) & 31, fd = (op >> 6) & 31;
	unsigned const fn = op & 63;
	u32 const en = (fcr31_ >> 7) & 31, inval = (en & FC_V) ? FC_V : FC_E;
	static const uint_fast8_t rmode[4] = { softfloat_round_near_even, softfloat_round_minMag, softfloat_round_max, softfloat_round_min };
	softfloat_roundingMode = rmode[fcr31_ & FCR_RM];
	softfloat_exceptionFlags = 0;
	auto trap = [&](u32 c) { fp_trap(c); return true; };
	// untrapped: Cause shows what happened, Flags collect it
	auto put = [&](bool dbl, u64 v) {
		u32 c = 0, f = softfloat_exceptionFlags;
		if (f & softfloat_flag_inexact) c |= FC_I;
		if (f & softfloat_flag_overflow) c |= FC_O;
		if (f & softfloat_flag_infinite) c |= FC_Z;
		if (c & en) return trap(c);
		fcr31_ = (fcr31_ & ~FCR_CAUSE) | (c << 12) | (c << 2);
		rec_->fpr.push_back({32, fcr31_});
		if (dbl) {
			fpr_[fd & 30] = u32(v); fpr_[fd | 1] = u32(v >> 32);
			rec_->fpr.push_back({int(fd & 30), fpr_[fd & 30]}); rec_->fpr.push_back({int(fd | 1), fpr_[fd | 1]});
		} else {
			fpr_[fd] = u32(v); rec_->fpr.push_back({int(fd), fpr_[fd]});
		}
		return false;
	};
	// tiny before rounding: an inexact one flags underflow, an exact one is denormal
	auto tiny = [&](bool dbl, u64 v) {
		return (softfloat_exceptionFlags & softfloat_flag_underflow) || (dbl ? denorm_d(v) : denorm_s(u32(v)));
	};

	if (fmt == 20) {                                   // CVT.S.W, CVT.D.W
		s32 const w = s32(fpr_[fs]);
		if (fn == 0x20) return put(false, i32_to_f32(w).v);
		if (fn == 0x21) return put(true, i32_to_f64(w).v);
		return trap(FC_E);
	}
	if (fmt != 16 && fmt != 17) return trap(FC_E);
	bool const dbl = fmt == 17;
	bool const two = fn <= 3 || fn >= 0x30;
	bool const valid = fn <= 3 || fn == 5 || fn == 6 || fn == 7 || fn == 0x24 || fn >= 0x30 ||
	                   (fn == 0x20 && dbl) || (fn == 0x21 && !dbl);
	if (!valid) return trap(FC_E);

	u64 const x = dbl ? (u64(fpr_[fs | 1]) << 32 | fpr_[fs & 30]) : fpr_[fs];
	u64 const y = dbl ? (u64(fpr_[ft | 1]) << 32 | fpr_[ft & 30]) : fpr_[ft];
	if (fn == 6) {                                     // MOV copies anything, Cause untouched
		if (dbl) {
			fpr_[fd & 30] = u32(x); fpr_[fd | 1] = u32(x >> 32);
			rec_->fpr.push_back({int(fd & 30), u32(x)}); rec_->fpr.push_back({int(fd | 1), u32(x >> 32)});
		} else {
			fpr_[fd] = u32(x); rec_->fpr.push_back({int(fd), u32(x)});
		}
		return false;
	}
	auto dn = [&](u64 v) { return dbl ? denorm_d(v) : denorm_s(u32(v)); };
	auto nan = [&](u64 v) { return dbl ? nan_d(v) : nan_s(u32(v)); };
	auto snan = [&](u64 v) { return nan(v) && (dbl ? (v >> 51) & 1 : (v >> 22) & 1); };
	if (dn(x) || (two && dn(y))) return trap(FC_E);
	bool const anynan = nan(x) || (two && nan(y));
	bool const anysnan = snan(x) || (two && snan(y));

	if (fn >= 0x30) {                                  // C.cond
		bool c;
		if (anynan) {
			if (cfg_.cmp_nan_traps) return trap(FC_E);
			if ((fn & 8) || anysnan) return trap(inval);
			c = fn & 1;
		} else {
			bool eq, lt;
			if (dbl) { eq = f64_eq(float64_t{x}, float64_t{y}); lt = f64_lt(float64_t{x}, float64_t{y}); }
			else { eq = f32_eq(float32_t{u32(x)}, float32_t{u32(y)}); lt = f32_lt(float32_t{u32(x)}, float32_t{u32(y)}); }
			c = ((fn & 2) && eq) || ((fn & 4) && lt);
		}
		fcr31_ = (fcr31_ & ~(FCR_CAUSE | FCR_C)) | (c ? u32(FCR_C) : 0u);
		rec_->fpr.push_back({32, fcr31_});
		return false;
	}
	if (fn == 0x24) {                                  // CVT.W: inf, NaN or out of range
		if (dbl ? infnan_d(x) : infnan_s(u32(x))) return trap(inval);
		s32 const r = dbl ? f64_to_i32(float64_t{x}, softfloat_roundingMode, true)
		                  : f32_to_i32(float32_t{u32(x)}, softfloat_roundingMode, true);
		if (softfloat_exceptionFlags & softfloat_flag_invalid) return trap(inval);
		return put(false, u32(r));
	}
	if (anynan) return trap(anysnan ? inval : FC_E);
	if (fn == 5) return put(dbl, dbl ? x & ~(1ull << 63) : x & 0x7fffffffu);
	if (fn == 7) return put(dbl, dbl ? x ^ (1ull << 63) : x ^ 0x80000000u);

	u64 r;
	bool rd = dbl;
	if (dbl) {
		float64_t const X{x}, Y{y};
		switch (fn) {
		case 0:  r = f64_add(X, Y).v; break;
		case 1:  r = f64_sub(X, Y).v; break;
		case 2:  r = f64_mul(X, Y).v; break;
		case 3:  r = f64_div(X, Y).v; break;
		default: r = f64_to_f32(X).v; rd = false; break;   // CVT.S.D
		}
	} else {
		float32_t const X{u32(x)}, Y{u32(y)};
		switch (fn) {
		case 0:  r = f32_add(X, Y).v; break;
		case 1:  r = f32_sub(X, Y).v; break;
		case 2:  r = f32_mul(X, Y).v; break;
		case 3:  r = f32_div(X, Y).v; break;
		default: r = f32_to_f64(X).v; rd = true; break;    // CVT.D.S
		}
	}
	// no NaN operand is left, so invalid means inf-inf, 0*inf, 0/0 or inf/inf
	if (softfloat_exceptionFlags & softfloat_flag_invalid) return trap(inval);
	if (tiny(rd, r)) return trap(FC_E);
	return put(rd, r);
}

void Cpu::cop1(u32 op)
{
	int const rt = (op >> 16) & 31, fs = (op >> 11) & 31;
	switch ((op >> 21) & 31) {
	case 0x00: wr_delayed(rt, fpr_[fs]); return;                      // MFC1
	case 0x02: wr_delayed(rt, fs == 0 ? cfg_.fcr0 : fs == 31 ? fcr31_ : 0); return; // CFC1
	case 0x04: fpr_[fs] = r_[rt]; rec_->fpr.push_back({fs, fpr_[fs]}); return;      // MTC1
	case 0x06:                                                        // CTC1
		if (fs == 31) { fcr31_ = r_[rt] & 0x0083ffff; rec_->fpr.push_back({32, fcr31_}); }
		return;
	case 0x08:                                                        // BC1F/BC1T
		if ((rt >> 1) == 0) {
			bool c = cfg_.fpu && (fcr31_ & FCR_C);
			branch_pending_ = true;
			branch_target_ = ((rt & 1) != 0) == c ? pc_ + 4 + (sext16(op) << 2) : pc_ + 8;
			return;
		}
		break;
	}
	if (cfg_.fpu) fp_op(op);
}

} // namespace r3k
