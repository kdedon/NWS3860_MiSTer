// r3k_iss: deterministic instruction-level MIPS R3000A + R3010 reference model.
// Little- or big-endian (Config). One step() = one retired (or faulting)
// instruction.
#pragma once
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

namespace r3k {

using u8 = uint8_t; using u16 = uint16_t; using u32 = uint32_t; using u64 = uint64_t;
using s32 = int32_t; using s64 = int64_t;

// Physical bus seen by the CPU (after kseg/TLB translation and caches).
struct Bus {
	virtual ~Bus() = default;
	// Returns false on bus error. Reads are always whole aligned words.
	virtual bool read32(u32 paddr, u32 &data, bool ifetch) = 0;
	// be: byte enables, bit i = byte lane i = data bits 8i+7..8i. Little-endian:
	// lane i is the byte at word address + i; big-endian: + 3 - i.
	virtual bool write32(u32 paddr, u32 data, u8 be) = 0;
	// Hardware interrupt lines Int0..Int5 (bit 0 = Int0 = Cause.IP2).
	virtual u8 irq_lines() { return 0; }
};

enum Exc : int {
	EXC_INT = 0, EXC_MOD = 1, EXC_TLBL = 2, EXC_TLBS = 3, EXC_ADEL = 4, EXC_ADES = 5,
	EXC_IBE = 6, EXC_DBE = 7, EXC_SYS = 8, EXC_BP = 9, EXC_RI = 10, EXC_CPU = 11, EXC_OV = 12,
	EXC_NONE = -1
};

struct Config {
	u32 prid = 0x0230;          // R3000A; KN01 R2000A reports 0x0120/0x0215 depending on part
	u32 icache_bytes = 64 * 1024;
	u32 dcache_bytes = 64 * 1024;
	u32 irefill = 1, drefill = 1;   // refill block, words (power of two)
	bool load_delay = true;     // model the R3000 load/MFC0/MFC1/CFC1 delay slot (no interlock)
	bool fpu = true;            // R3010 present
	u32 fcr0 = 0x0340;          // R3010A
	int fpu_irq = 5;            // FpInt wired to Int5 on DECstations
	bool cmp_nan_traps = true;  // any NaN compare operand raises E
	bool random_per_insn = true;// Random decrements once per step (lockstep may override)
	bool irq_external = false;  // interrupts only via force_interrupt_next(), lines via set_ip()
	bool big_endian = false;    // byte lanes reversed (the reset-time BigEndian setting)
	bool pws_invalidate = false;// R2000: a cached partial-word store invalidates the line it indexes
};

struct MemOp { u32 vaddr, paddr, data; u8 be; bool write; bool uncached; };

// One line of the golden trace.
struct Retire {
	u64 n = 0;            // step number
	u32 pc = 0, insn = 0;
	int exc = EXC_NONE;   // exception taken by this step (insn did not complete)
	bool irq = false;     // exception was an interrupt taken before insn executed
	bool fptrap = false;  // ... or on this FP instruction, which trapped (precise FpInt)
	int gpr = -1; u32 gpr_val = 0;       // destination written by this insn (load: loaded value)
	bool hi_w = false, lo_w = false; u32 hi = 0, lo = 0;
	std::vector<MemOp> mem;
	std::vector<std::pair<int, u32>> cp0; // cp0 registers changed by this step (incl. exception entry)
	std::vector<std::pair<int, u32>> fpr; // FPR words / FCR31 (index 32) changed
	std::string str() const;
};

class Cpu {
public:
	Cpu(Bus &bus, const Config &cfg = Config());
	void reset();
	Retire step();
	// Lockstep hooks: force state the DUT legitimately chose.
	void set_random(u32 idx) { random_ = idx & 63; }
	// fp: the interrupt comes from an FP trap of that instruction, so an FP
	// operation executes first and must trap
	void force_interrupt_next(bool fp = false) { force_irq_ = true; force_fp_ = fp; }
	void set_ip(u8 lines) { ext_ip_ = lines & 0x3f; }
	void set_cpcond0(bool c) { cpcond0_ = c; }   // DEC: write buffer empty
	// CP0 registers reset leaves undefined (EPC, BadVAddr, TLB registers)
	void set_cp0(int r, u32 v) { cp0_[r & 31] = v; }
	void tlb_get(int i, u32 &hi, u32 &lo) const { hi = tlb_hi_[i & 63]; lo = tlb_lo_[i & 63]; }
	void tlb_set(int i, u32 hi, u32 lo) { tlb_hi_[i & 63] = hi; tlb_lo_[i & 63] = lo; }

	u32 pc() const { return pc_; }
	u32 gpr(int i) const { return r_[i]; }
	u32 cp0(int i) const { return cp0_[i]; }
	u32 hi() const { return hi_; }
	u32 fpr(int i) const { return fpr_[i & 31]; }
	u32 fcr31() const { return fcr31_; }
	void set_fpr(int i, u32 v) { fpr_[i & 31] = v; }   // FGRs power up undefined
	u32 lo() const { return lo_; }
	u64 steps() const { return n_; }

	// Cache inspection for the trace / tests.
	struct Line { u32 tag; u32 data; bool valid; };
	const std::vector<Line> &icache() const { return ic_; }
	const std::vector<Line> &dcache() const { return dc_; }

private:
	enum Tr { TR_READ, TR_WRITE, TR_FETCH };
	enum Seg { SEG_ERR, SEG_UNCACHED, SEG_CACHED };
	struct Fault {};

	Bus &bus_;
	Config cfg_;
	u32 r_[32] = {}, hi_ = 0, lo_ = 0, pc_ = 0;
	u32 cp0_[32] = {};
	u32 tlb_hi_[64] = {}, tlb_lo_[64] = {};
	u32 random_ = 63;
	u32 fpr_[32] = {}, fcr31_ = 0;
	std::vector<Line> ic_, dc_;
	u64 n_ = 0;

	// branch state
	bool in_delay_ = false;      // current insn is a branch delay slot
	bool branch_pending_ = false; u32 branch_target_ = 0;
	// load delay state: value becomes visible after the next instruction
	int ld_reg_ = 0; u32 ld_val_ = 0;
	int ld_prev_reg_ = 0; u32 ld_prev_val_ = 0; // in flight during this insn (LWL/LWR merge)
	bool force_irq_ = false, force_fp_ = false, fp_defer_ = false;
	u8 ext_ip_ = 0;
	bool cpcond0_ = true;

	Retire *rec_ = nullptr;
	u32 cur_pc_ = 0;

	// helpers
	[[noreturn]] void raise(int exc, bool refill = false, int ce = 0);
	void enter_exception(int exc, bool refill, int ce);
	Seg translate(u32 &addr, int tr);
	int tlb_match(u32 key);
	u32 lane(u32 va) const { return cfg_.big_endian ? va ^ 3 : va; }   // little-endian lane address
	std::vector<Line> &cache_for(bool ifetch) { return (ifetch ^ bool(cp0_[12] & (1u << 17))) ? ic_ : dc_; }
	bool refill(std::vector<Line> &c, u32 pa, u32 words, bool ifetch);
	u32 fetch(u32 va);
	u32 load(u32 va, int size, bool aligned = true);
	void store(u32 va, u32 data, u8 be, int size, bool aligned = true);
	void wr(int rd, u32 v);
	void wr_delayed(int rt, u32 v);
	u32 rd_cp0(int r);
	void wr_cp0(int r, u32 v);
	void note_cp0(int r);
	void exec(u32 op);
	void cop0(u32 op);
	void cop1(u32 op);
	void cpu_check(int cop);
	u8 irq_lines();
	bool fp_op(u32 op);
	void fp_trap(u32 cause);
	u64 fd(int r) const { return u64(fpr_[r & 30]) | (u64(fpr_[(r & 30) | 1]) << 32); }
};

} // namespace r3k
