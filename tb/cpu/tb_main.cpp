// Verilator bench for r3000_r3010: memory model with random latency and the
// bus-error window, in-process lockstep against r3kiss on every retire, and
// an optional trace in the r3kiss/gxemul text format.
//
//   tb_cpu [opts] test.elf             directed test, ends on TOHOST
//   tb_cpu [opts] --rand KIND          aoR3000-style random blocks (see aorand.h)
// opts: --seed N  --lat N (max extra wait states)  --trace FILE  --instrs N
//       --max-cycles N  --no-lockstep  --mdlat (check MULT/DIV latency)
//       --irq-rand N (random interrupt pulses, mean gap N cycles)
//       --no-tlb-ops (random kinds leave out TLB instructions)
//       --kseg0 (random blocks placed in kseg1 run through kseg0, cached)
//       --ce N (clock enable high on N% of cycles)
//       --cyc-trace FILE (each retire and each bus request, with its cycle)
// CPU configuration (the cfg_* inputs, mirrored in the ISS and the test
// device): --pws-inval (R2000 partial stores), --refill1, --icache-bits N,
// --dcache-bits N (from *CACHE_MIN_BITS of the build), --wb-depth N,
// --prid N, --fcr0 N, --wb-order; --wb-fill fails a test that never fills
// the buffer. The write buffer must never hold more than its depth. A read
// may start with writes queued only if it is cached, without --wb-order,
// and no queued write lies in its block; the test device counts those
// (RDPASS).
// Built with TB_SYS (top tb_sys), RAM is the SDRAM path on one 100 MHz clock
// and the CPU steps on its clock enable at --cpu-mhz (12.5, 16.67, 25, 33,
// 40 or 48, the default); a bench cycle is one CPU clock.
//
// FGRs and FCR31 are compared with the ISS at the end of a test or block.
// ISS_TRACE=1 in the environment prints the ISS records on stderr.
// Interrupts are the DUT's choice: the ISS takes one when the DUT does, sees
// the DUT's Cause.IP, and the bench checks that a pending enabled interrupt
// is taken within PEND_MAX instructions and that a taken one was enabled.
#include "Vr3000_cpu.h"
#include "Vr3000_cpu___024root.h"
#include "verilated.h"
#ifdef TB_SYS
#include "Vr3000_cpu__Dpi.h"
#define TB_PFX tb_sys__DOT__u_r3k__DOT__
#else
#define TB_PFX r3000_r3010__DOT__
#endif
#define TB_CAT(a, b) a##b
#define TB_XCAT(a, b) TB_CAT(a, b)
#define RPN(x) rp->TB_XCAT(TB_PFX, x)
// FGR write port p (a, b, c), one copy: read port r, bank b; and its write in progress
#define FGR(p, r, b) RPN(u_fpu__DOT__u_fgr__DOT__u_##p##__DOT__g_read__BRA__##r##__KET____DOT__g_bank__BRA__##b##__KET____DOT__mem)
#define FGW(p, x) RPN(u_fpu__DOT__u_fgr__DOT__u_##p##__DOT__w_##x)
#include "aorand.h"
#include "sysbus.h"
#include <algorithm>
#include <cinttypes>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <memory>
#include <random>
#include <string>

using namespace r3k;

namespace {

constexpr u32 RAM_BYTES = 32u << 20;
#ifndef ICACHE_BITS
#define ICACHE_BITS 16
#endif
#ifndef DCACHE_BITS
#define DCACHE_BITS 16
#endif
#ifndef REFILL_WORDS
#define REFILL_WORDS 1
#endif
#ifndef WB_DEPTH
#define WB_DEPTH 4
#endif
#ifndef ICACHE_MIN_BITS
#define ICACHE_MIN_BITS ICACHE_BITS
#endif
#ifndef DCACHE_MIN_BITS
#define DCACHE_MIN_BITS DCACHE_BITS
#endif
#ifndef TB_FPU_INT
#define TB_FPU_INT 5
#endif
#ifndef TB_BIG_ENDIAN
#define TB_BIG_ENDIAN 0
#endif
constexpr u32 ICACHE_BYTES = 1u << ICACHE_BITS, DCACHE_BYTES = 1u << DCACHE_BITS;

// Bus slave: one transaction at a time. The first word is acked after 1 +
// random wait states, burst words after up to 2 more; a bus error ends a
// burst. Notes the byte enables of the last uncached data read, and any
// instruction fetch from the test device (none is ever legitimate).
struct MemModel {
	SysBus &bus;
	std::mt19937 rng;
	unsigned max_extra;
	bool busy = false;
	unsigned wait = 0, beat = 0, words = 1;
	bool urd = false, tdev_fetch = false;
	u8 urd_be = 0;

	MemModel(SysBus &b, unsigned seed, unsigned lat) : bus(b), rng(seed), max_extra(lat) {}
	void reset() { busy = false; }

	// Called with the clock low; drives the slave inputs for this cycle.
	void drive(Vr3000_cpu *t) {
		t->bus_ack = 0; t->bus_last = 0; t->bus_berr = 0; t->bus_rdata = 0xdeadbeef;
		if (!busy && t->bus_req) {
			u32 pa0 = u32(t->bus_paddr) << 2;
			if (t->bus_ifetch && (pa0 >> 12) == (SysBus::TDEV >> 12)) tdev_fetch = true;
			if (!t->bus_we && !t->bus_ifetch && !t->bus_cached) { urd = true; urd_be = u8(t->bus_be); }
			busy = true;
			beat = 0;
			words = t->bus_we || !t->bus_burst ? 1 : t->bus_burst;
			wait = max_extra ? rng() % (max_extra + 1) : 0;
			return;
		}
		if (!busy) return;
		if (wait) { wait--; return; }
		u32 pa = (u32(t->bus_paddr) << 2) + 4 * beat;
		bool ok;
		if (t->bus_we) ok = bus.write32(pa, t->bus_wdata, t->bus_be);
		else { u32 d = 0; ok = bus.read32(pa, d, t->bus_ifetch); t->bus_rdata = d; }
		bool end = !ok || ++beat == words;
		t->bus_ack = 1; t->bus_last = end; t->bus_berr = !ok;
		busy = !end;
		wait = max_extra ? rng() % (std::min(max_extra, 2u) + 1) : 0;
	}
};

// Random interrupt source: pulses on one of Int0..5, 4..60 cycles long.
struct IrqInjector {
	std::mt19937 rng;
	unsigned mean_gap;
	u8 lines = 0;
	unsigned left = 0;

	IrqInjector(unsigned seed, unsigned gap) : rng(seed), mean_gap(gap) { left = next_gap(); }
	unsigned next_gap() { return mean_gap ? 1 + rng() % (2 * mean_gap) : ~0u; }
	void tick() {
		if (!mean_gap || --left) return;
		if (lines) { lines = 0; left = next_gap(); }
		else { lines = u8(1u << (rng() % 6)); left = 4 + rng() % 57; }
	}
};

struct Opts {
	const char *elf = nullptr, *trace = nullptr, *rand_kind = nullptr, *cyc_trace = nullptr;
	unsigned seed = 1, lat = 3, irq_gap = 0, ce = 100;
	double cpu_mhz = 48.0;
	u64 instrs = 100000, max_cycles = 50'000'000;
	bool lockstep = true, mdlat = false, no_tlb_ops = false, kseg0 = false;
	bool pws_inval = false, refill1 = false, wb_fill = false, wb_order = false;
	unsigned icb = ICACHE_BITS, dcb = DCACHE_BITS, wb_depth = WB_DEPTH;
	u32 prid = 0x0230, fcr0 = 0x0340;
};

constexpr int PEND_MAX = 8;

#ifdef TB_SYS
// The SDRAM models' data is the bench RAM. A model key is {bank, row, col}
// with the controller's map of the halfword address h = pa[26:1]: chip
// h[25], col {h[24], h[8:0]}, bank h[23:22], row h[21:9].
SysBus *g_ram;

static u32 sdram_pa(int chip, u64 k)
{
	u32 b = (k >> 23) & 3, r = (k >> 10) & 0x1fff, c = k & 0x3ff;
	return u32(chip) << 26 | (c >> 9) << 25 | b << 23 | r << 10 | (c & 0x1ff) << 1;
}

extern "C" unsigned short sdram_model_rd(int chip, unsigned long long k)
{
	u32 pa = sdram_pa(chip, k);
	if (pa + 1 >= g_ram->ram.size()) return 0;
	return u16(g_ram->ram[pa] | g_ram->ram[pa + 1] << 8);
}

extern "C" void sdram_model_wr(int chip, unsigned long long k, unsigned short d)
{
	u32 pa = sdram_pa(chip, k);
	if (pa + 1 >= g_ram->ram.size()) return;
	g_ram->ram[pa] = u8(d);
	g_ram->ram[pa + 1] = u8(d >> 8);
}
#endif

struct Fail { std::string msg; };

struct Bench {
	Opts o;
	std::unique_ptr<Vr3000_cpu> top{new Vr3000_cpu};
	SysBus dbus{RAM_BYTES}, ibus{RAM_BYTES};
	MemModel mem;
	IrqInjector inj;
	std::mt19937 ce_rng;
	u8 test_lines = 0;                   // random test's interrupt line
	std::unique_ptr<Cpu> iss;
	FILE *tf = nullptr, *cf = nullptr;
	bool req_q = false, breq_q = false;
	unsigned wb_max = 0;                 // write buffer, most entries held
	u64 cycles = 0, ce_cycles = 0, retires = 0, block_retires = 0, md_start = 0, wb_berrs = 0;
	u64 fp_irqs = 0;
	std::vector<std::pair<u64, u64>> marks;   // cycles, retires at each MARK write
	std::vector<std::vector<u64>> mcnt;

	// MULT/DIV results arrive after the record; the ISS values wait here.
	bool md_pend = false; u32 md_hi = 0, md_lo = 0; bool md_div = false;
	bool md_fin = false; u32 fin_hi = 0, fin_lo = 0;     // unit finished since its last start
	std::deque<std::string> held;        // trace lines held while md_pend
	size_t md_line = 0;
	u32 prev_cp0[16] = {};
	u8 ip_acc = 0, ip_prev = 0, ip_prev2 = 0;   // Cause.IP seen since each of the last three retires
	int pend = 0;                        // retires with an enabled interrupt pending
	u32 blk_lo = 0, blk_hi = 0;          // random block address range
	bool rnd_ok = false; u32 rnd_prev = 0; u64 rnd_cyc = 0;   // Random at the previous retire
	bool drain = false;                  // clock enable held low

	explicit Bench(const Opts &op)
		: o(op), mem(dbus, op.seed * 7919u + 1, op.lat), inj(op.seed * 104729u + 7, op.irq_gap),
		  ce_rng(op.seed * 31337u + 3) {
#ifndef TB_SYS
		top->en = 1;
#endif
		top->ce = 1; top->cfg_prid = o.prid; top->int_req = 0;
		top->cfg_fcr0 = o.fcr0; top->cfg_pws_inval = o.pws_inval; top->cfg_refill1 = o.refill1;
		top->cfg_icache_bits = o.icb; top->cfg_dcache_bits = o.dcb; top->cfg_wb_depth = o.wb_depth;
		top->cfg_wb_order = o.wb_order;
		if (o.trace) tf = fopen(o.trace, "w");
		if (o.cyc_trace) cf = fopen(o.cyc_trace, "w");
		dbus.caches = ibus.caches = ((1u << o.icb) >> 10) << 16 | ((1u << o.dcb) >> 10);
		dbus.refill = ibus.refill = o.refill1 ? 1 : REFILL_WORDS;
		dbus.cpucfg = ibus.cpucfg = u32(o.pws_inval) | u32(TB_BIG_ENDIAN) << 1 | u32(o.wb_order) << 2 | o.wb_depth << 8;
		dbus.prid = ibus.prid = o.prid;
		dbus.fcr0 = ibus.fcr0 = o.fcr0;
#ifdef TB_SYS
		g_ram = &dbus;
		static const struct { double mhz; unsigned num, den; } sp[] = {
			{12.5, 1, 8}, {16.67, 1, 6}, {20, 1, 5}, {25, 1, 4}, {33, 1, 3}, {40, 2, 5}, {50, 1, 2}};
		bool ok = false;
		for (auto &e : sp)
			if (o.cpu_mhz == e.mhz) { top->num = e.num; top->den = e.den; ok = true; }
		if (!ok) { fprintf(stderr, "bad --cpu-mhz\n"); exit(3); }
		top->rst_board_n = 0; top->rst_n = 0;
		for (int i = 0; i < 8; i++) tick();
		top->rst_board_n = 1;
#endif
	}
	~Bench() { flush_held(); if (tf) fclose(tf); if (cf) fclose(cf); top->final(); }

#ifdef TB_SYS
	// Time in ps: a 100 MHz clock. half(v) runs the timed events up to the
	// next half period and sets the clock to v there.
	static constexpr u64 HALF = 5000;
	u64 t_now = 0;

	void half(bool v) {
		VerilatedContext *ctx = Verilated::threadContextp();
		t_now += HALF;
		while (top->eventsPending() && top->nextTimeSlot() < t_now) {
			ctx->time(top->nextTimeSlot());
			top->eval();
		}
		ctx->time(t_now);
		top->clk = v;
		top->eval();
	}
#endif

	void tick() {
		inj.tick();
		dbus.tick();
		top->int_req = dbus.lines | inj.lines | test_lines;
#ifdef TB_SYS
		// clocks without en: the CPU and the bus model hold
		for (half(0); !top->en; half(0)) half(1);
#endif
		top->clk = 0;
		top->ce = !drain && (o.ce >= 100 || ce_rng() % 100 < o.ce);
		top->eval();
		mem.drive(top.get());
		if (mem.tdev_fetch) throw Fail{"instruction fetch from the test device"};
		top->cpcond0 = top->wb_empty;
		top->eval();
		wb_berrs += top->wb_berr;
#ifdef TB_SYS
		half(1);
#else
		top->clk = 1; top->eval();
#endif
		ip_acc |= u8((top->tr_cause >> 10) & 0x3f);
		{
			auto *rp = top->rootp;
			unsigned n = RPN(u_cpu__DOT__u_wbuf__DOT__count);
			if (n > o.wb_depth) throw Fail{"write buffer holds " + std::to_string(n) + ", depth " + std::to_string(o.wb_depth)};
			wb_max = std::max(wb_max, n);
			// a read starting with writes queued (the buffer cannot change
			// on the clock a read starts)
#ifdef TB_SYS
			bool breq = top->cpu_busy;
#else
			bool breq = top->bus_req;
#endif
			if (breq && !breq_q && !top->bus_we && n) {
				u32 pa = u32(top->bus_paddr) << 2;
				u32 m = ~(4 * dbus.refill - 1);   // a refill's block
				char b[120];
				if (o.wb_order || !RPN(u_cpu__DOT__u_biu__DOT__fill)) {
					snprintf(b, sizeof b, "read %08x started with %u writes queued", pa, n);
					throw Fail{b};
				}
				for (int i = 0; i < WB_DEPTH; i++) {
					u32 a = u32(RPN(u_cpu__DOT__u_wbuf__DOT__a)[i]) << 2;
					if ((RPN(u_cpu__DOT__u_wbuf__DOT__v) >> i & 1) && !((a ^ pa) & m)) {
						snprintf(b, sizeof b, "read %08x passed a queued write to %08x", pa, a);
						throw Fail{b};
					}
				}
				dbus.rdpass++;
			}
			breq_q = breq;
		}
		if (cf && top->bus_req && !req_q)
			fprintf(cf, "%" PRIu64 " B %08x %d %x %d %d %d %08x\n", cycles, u32(top->bus_paddr) << 2, int(top->bus_we),
			        int(top->bus_be), int(top->bus_burst), int(top->bus_ifetch), int(top->bus_cached), u32(top->bus_wdata));
		req_q = top->bus_req;
		cycles++;
		ce_cycles += top->ce;
	}

	void reset() {
#ifdef TB_SYS
		// let the open transaction finish: the memory port must be idle
		// when the CPU resets
		drain = true;
		for (int quiet = 0, n = 0; quiet < 8 && n < 100000; n++) {
			tick();
			quiet = top->cpu_busy ? 0 : quiet + 1;
		}
		drain = false;
#endif
		top->rst_n = 0;
		mem.reset();
		for (int i = 0; i < 4; i++) tick();
		top->rst_n = 1;
		// caches power up undefined; the bench starts them invalid, as the ISS does
		auto *rp = top->rootp;
		for (u32 i = 0; i < ICACHE_BYTES / 4; i++) RPN(u_cpu__DOT__u_caches__DOT__u_ic__DOT__u_ram__DOT__mem)[i] = 0;
		for (u32 i = 0; i < DCACHE_BYTES / 4; i++) RPN(u_cpu__DOT__u_caches__DOT__u_dc__DOT__u_ram__DOT__mem)[i] = 0;
		Config cfg; cfg.prid = o.prid; cfg.fpu = true; cfg.irq_external = true; cfg.random_per_insn = false;
		cfg.icache_bytes = 1u << o.icb; cfg.dcache_bytes = 1u << o.dcb;
		cfg.irefill = cfg.drefill = o.refill1 ? 1 : REFILL_WORDS;
		cfg.fcr0 = o.fcr0; cfg.pws_invalidate = o.pws_inval; cfg.big_endian = TB_BIG_ENDIAN;
		cfg.fpu_irq = TB_FPU_INT;
		iss.reset(new Cpu(ibus, cfg));
		md_pend = md_fin = false;
		// reset leaves these undefined: the ISS takes the DUT's values
		Vr3000_cpu *t = top.get();
		const int regs[] = {14, 8, 0, 2, 4, 10};
		const u32 dut[] = {t->tr_epc, t->tr_badvaddr, t->tr_index, t->tr_entrylo, t->tr_context, t->tr_entryhi};
		for (int i = 0; i < 6; i++) iss->set_cp0(regs[i], dut[i]);
		// FGRs too; every copy of each bank must agree
		for (int i = 0; i < 16; i++) {
			u32 e = FGR(a, 0, 0)[i], d = FGR(a, 0, 1)[i];
			FGR(a, 1, 0)[i] = FGR(b, 0, 0)[i] = e;
			FGR(b, 1, 0)[i] = FGR(c, 0, 0)[i] = FGR(c, 1, 0)[i] = e;
			FGR(a, 1, 1)[i] = FGR(b, 0, 1)[i] = d;
			FGR(b, 1, 1)[i] = FGR(c, 0, 1)[i] = FGR(c, 1, 1)[i] = d;
			RPN(u_fpu__DOT__u_fgr__DOT__lvt_e)[i] = RPN(u_fpu__DOT__u_fgr__DOT__lvt_o)[i] = 0;
			iss->set_fpr(2 * i, e);
			iss->set_fpr(2 * i + 1, d);
		}
		ip_acc = ip_prev = ip_prev2 = 0; pend = 0; rnd_ok = false;
		memset(prev_cp0, 0, sizeof prev_cp0);
		prev_cp0[12] = 0x00400000;
	}

	// SDRAM model protocol and timing errors so far
	int sdram_errors() {
#ifdef TB_SYS
		return top->rootp->tb_sys__DOT__sdram_errors;
#else
		return 0;
#endif
	}

	void flush_held() {
		if (!tf) { held.clear(); return; }
		while (!held.empty()) { fprintf(tf, "%s\n", held.front().c_str()); held.pop_front(); }
	}

	void emit(const std::string &s) {
		if (!tf) return;
		if (md_pend) held.push_back(s);
		else fprintf(tf, "%s\n", s.c_str());
	}

	[[noreturn]] void fail(const char *field, u32 ref, u32 dut) {
		char b[200];
		snprintf(b, sizeof b, "diff@%" PRIu64 " pc=%08x %s ref=%08x dut=%08x", retires, u32(top->tr_pc), field, ref, dut);
		throw Fail{b};
	}

	void md_check(u32 hi, u32 lo) {
		if (o.lockstep) {
			if (hi != md_hi) fail("hi", md_hi, hi);
			if (lo != md_lo) fail("lo", md_lo, lo);
		}
	}

	void md_done() {
		md_fin = true; fin_hi = top->tr_hi; fin_lo = top->tr_lo;
		if (!md_pend) return;
		md_check(fin_hi, fin_lo);
		if (tf && md_line < held.size()) {
			char b[40]; snprintf(b, sizeof b, " hi=%08x lo=%08x", fin_hi, fin_lo);
			held[md_line] += b;
		}
		md_pend = false;
		flush_held();
	}

	void md_restart() {
		if (md_pend) { md_pend = false; flush_held(); }
		md_fin = false;
	}

	void retire() {
		Vr3000_cpu *t = top.get();
		u32 pc = t->tr_pc, insn = t->tr_instr;
		bool exc = t->tr_exc;
		if (cf) fprintf(cf, "%" PRIu64 " R %08x %08x%s\n", cycles, pc, insn, exc ? " X" : "");
		char b[256];
		std::string line;
		snprintf(b, sizeof b, "%8" PRIu64 " %08x %08x", retires, pc, insn); line = b;
		if (exc) { snprintf(b, sizeof b, " EXC=%d", int(t->tr_exc_code)); line += b; }
		if (t->tr_rd_we) { snprintf(b, sizeof b, " r%d=%08x", int(t->tr_rd), u32(t->tr_rd_data)); line += b; }
		bool md = (insn >> 26) == 0 && ((insn & 0x3f) >= 0x18 && (insn & 0x3f) <= 0x1b) && !exc;
		if (!md && t->tr_hi_we) { snprintf(b, sizeof b, " hi=%08x", u32(t->tr_hi)); line += b; }
		if (!md && t->tr_lo_we) { snprintf(b, sizeof b, " lo=%08x", u32(t->tr_lo)); line += b; }
		u32 mask = 0;
		for (int i = 0; i < 4; i++) if (t->tr_mem_be & (1 << i)) mask |= 0xffu << (8 * i);
		if (t->tr_mem_re) { snprintf(b, sizeof b, " ld[%08x%s]=%08x/f", u32(t->tr_mem_addr), t->tr_uncached ? "u" : "", u32(t->tr_ld_data)); line += b; }
		if (t->tr_mem_we) { snprintf(b, sizeof b, " st[%08x%s]=%08x/%x", u32(t->tr_mem_addr), t->tr_uncached ? "u" : "", u32(t->tr_mem_wdata) & mask, int(t->tr_mem_be)); line += b; }
		const int regs[] = {8, 12, 13, 14, 0, 2, 4, 10};
		const u32 vals[] = {t->tr_badvaddr, t->tr_sr, t->tr_cause, t->tr_epc,
		                    t->tr_index, t->tr_entrylo, t->tr_context, t->tr_entryhi};
		for (int i = 0; i < 8; i++)
			if (vals[i] != prev_cp0[regs[i]]) {
				prev_cp0[regs[i]] = vals[i];
				snprintf(b, sizeof b, " c0r%d=%08x", regs[i], vals[i]); line += b;
			}

		if (md && md_fin) {
			snprintf(b, sizeof b, " hi=%08x lo=%08x", fin_hi, fin_lo); line += b;
		}
		bool pend = md && !md_fin;
		if (!pend) emit(line);
		if (o.lockstep) check(md);
		if (md && md_fin) md_check(fin_hi, fin_lo);
		if (pend) { md_pend = true; held.clear(); held.push_back(line); md_line = 0; }
		retires++;
		if (pc - blk_lo < blk_hi - blk_lo) block_retires++;
	}

	void check(bool md) {
		Vr3000_cpu *t = top.get();
		u8 ip = t->tr_ip, seen = ip_acc | ip_prev | ip_prev2 | ip;
		ip_prev2 = ip_prev; ip_prev = ip_acc; ip_acc = 0;
		if (t->tr_random < 8 || t->tr_random > 63) fail("random", 8, t->tr_random);
		// Random counts 63..8 once per enabled cycle
		if (rnd_ok) {
			u32 want = 8 + u32((s64(rnd_prev) - 8 - s64((ce_cycles - rnd_cyc) % 56) + 56) % 56);
			if (want != t->tr_random) fail("random_step", want, t->tr_random);
		}
		rnd_ok = true; rnd_prev = t->tr_random; rnd_cyc = ce_cycles;
		iss->set_random(t->tr_random);
		iss->set_ip(ip);
		u32 const sr0 = iss->cp0(12), sw0 = iss->cp0(13) & 0x300;
		bool const en = sr0 & 1;
		if (t->tr_irq) {
			if (!en || !(((u32(seen) << 10) | sw0) & sr0 & 0xff00)) fail("irq_enabled", 0, t->tr_pc);
			iss->force_interrupt_next(t->tr_fpirq);
			fp_irqs += t->tr_fpirq;
			pend = 0;
		} else if (en && (((u32(ip) << 10) | sw0) & sr0 & 0xff00)) {
			if (++pend > PEND_MAX) fail("irq_pending", sr0, (u32(ip) << 10) | sw0);
		} else pend = 0;
		iss->set_cpcond0(t->tr_cpcond0);
		ibus.rdpass = dbus.rdpass_rd;
		Retire r = iss->step();
		if (getenv("ISS_TRACE")) fprintf(stderr, "%s\n", r.str().c_str());
		if (r.pc != t->tr_pc) fail("pc", r.pc, t->tr_pc);
		if (r.irq != bool(t->tr_irq)) fail("irq", r.irq, t->tr_irq);
		if (r.fptrap && !t->tr_fpirq) fail("fp_trap_irq", 1, 0);
		if (!r.irq && r.insn != t->tr_instr) fail("insn", r.insn, t->tr_instr);
		bool rexc = r.exc != EXC_NONE;
		if (rexc != bool(t->tr_exc)) fail("exc", u32(r.exc), t->tr_exc ? t->tr_exc_code : 0xffffffff);
		if (rexc && u32(r.exc) != t->tr_exc_code) fail("exc_code", u32(r.exc), t->tr_exc_code);
		if (t->tr_rd_we) {
			if (r.gpr != int(t->tr_rd)) fail("rd", u32(r.gpr), t->tr_rd);
			if (r.gpr_val != t->tr_rd_data) fail("rd_data", r.gpr_val, t->tr_rd_data);
		} else if (r.gpr > 0) fail("rd_we", u32(r.gpr), 0);
		if (md) { md_hi = r.hi; md_lo = r.lo; }
		else {
			if (r.hi_w != bool(t->tr_hi_we)) fail("hi_we", r.hi_w, t->tr_hi_we);
			if (r.lo_w != bool(t->tr_lo_we)) fail("lo_we", r.lo_w, t->tr_lo_we);
			if (r.hi_w && r.hi != t->tr_hi) fail("hi", r.hi, t->tr_hi);
			if (r.lo_w && r.lo != t->tr_lo) fail("lo", r.lo, t->tr_lo);
		}
		const MemOp *ld = nullptr, *st = nullptr;
		for (auto &m : r.mem) (m.write ? st : ld) = &m;
		if (bool(ld) != bool(t->tr_mem_re)) fail("load", ld ? ld->paddr : 0, t->tr_mem_re);
		if (ld) {
			if (ld->paddr != t->tr_mem_addr) fail("ld_addr", ld->paddr, t->tr_mem_addr);
			if (ld->data != t->tr_ld_data) fail("ld_data", ld->data, t->tr_ld_data);
			// byte enables: the bytes the load reads, also on the bus when uncached
			u32 a = (ld->vaddr ^ (TB_BIG_ENDIAN ? 3 : 0)) & 3, be = 0xf;   // little-endian lane
			switch (r.insn >> 26) {
			case 0x20: case 0x24: be = 1u << a; break;            // LB LBU
			case 0x21: case 0x25: be = 3u << (a & 2); break;      // LH LHU
			case 0x22: be = 0xfu >> (3 - a); break;               // LWL
			case 0x26: be = (0xfu << a) & 0xf; break;             // LWR
			}
			if (be != t->tr_mem_be) fail("ld_be", be, t->tr_mem_be);
			if (ld->uncached && mem.urd && be != mem.urd_be) fail("bus_ld_be", be, mem.urd_be);
		}
		mem.urd = false;
		if (bool(st) != bool(t->tr_mem_we)) fail("store", st ? st->paddr : 0, t->tr_mem_we);
		if (st) {
			u32 mask = 0;
			for (int i = 0; i < 4; i++) if (t->tr_mem_be & (1 << i)) mask |= 0xffu << (8 * i);
			if (st->paddr != t->tr_mem_addr) fail("st_addr", st->paddr, t->tr_mem_addr);
			if (st->be != t->tr_mem_be) fail("st_be", st->be, t->tr_mem_be);
			if (st->data != (t->tr_mem_wdata & mask)) fail("st_data", st->data, t->tr_mem_wdata & mask);
		}
		if (iss->cp0(12) != t->tr_sr) fail("sr", iss->cp0(12), t->tr_sr);
		// Cause.IP follows the lines; the ISS saw them at the instruction
		if ((iss->cp0(13) ^ t->tr_cause) & ~0xfc00u) fail("cause", iss->cp0(13), t->tr_cause);
		const int regs[] = {14, 8, 0, 2, 4, 10};
		const char *nm[] = {"epc", "badvaddr", "index", "entrylo", "context", "entryhi"};
		const u32 dut[] = {t->tr_epc, t->tr_badvaddr, t->tr_index, t->tr_entrylo, t->tr_context, t->tr_entryhi};
		for (int i = 0; i < 6; i++)
			if (iss->cp0(regs[i]) != dut[i]) fail(nm[i], iss->cp0(regs[i]), dut[i]);
	}

	void fpu_check() {
		if (!o.lockstep) return;
		auto *rp = top->rootp;
		// operations still finishing after the last retire
		for (int i = 0; i < 40 && RPN(u_fpu__DOT__t_busy_q); i++) tick();
		auto reg = [](auto &mem, unsigned v, unsigned a, u64 w, int b, int i) {
			return (v >> b & 1) && a == unsigned(i) ? u32(w >> 32 * b) : u32(mem[i]);
		};
#define FGV(p, b) reg(FGR(p, 0, b), FGW(p, v), FGW(p, addr), FGW(p, data), b, i)
		for (int i = 0; i < 16; i++) {
			u8 le = RPN(u_fpu__DOT__u_fgr__DOT__lvt_e)[i], lo = RPN(u_fpu__DOT__u_fgr__DOT__lvt_o)[i];
			u32 e = le == 0 ? FGV(a, 0) : le == 1 ? FGV(b, 0) : FGV(c, 0);
			u32 d = lo == 0 ? FGV(a, 1) : lo == 1 ? FGV(b, 1) : FGV(c, 1);
			char f[8];
			snprintf(f, sizeof f, "f%d", 2 * i);     if (e != iss->fpr(2 * i)) fail(f, iss->fpr(2 * i), e);
			snprintf(f, sizeof f, "f%d", 2 * i + 1); if (d != iss->fpr(2 * i + 1)) fail(f, iss->fpr(2 * i + 1), d);
		}
		u32 fcr31 = RPN(u_fpu__DOT__fcr31_q);
		if (fcr31 != iss->fcr31()) fail("fcr31", iss->fcr31(), fcr31);
	}

	// Run until TOHOST; returns the TOHOST value.
	// irq_line: assert that line once irq_at block instructions have retired
	u32 run(u64 max_retires, int irq_line = -1, u32 irq_at = 0) {
		u64 c0 = cycles, b0 = block_retires;
		while (!dbus.done) {
			if (irq_line >= 0 && block_retires - b0 >= irq_at) test_lines = u8(1u << irq_line);
			tick();
			if (top->tr_md_done) {
				if (o.mdlat) {
					u64 want = md_div ? 35 : 12;
					if (cycles - md_start != want) {
						char b[100]; snprintf(b, sizeof b, "md latency %" PRIu64 " want %" PRIu64, cycles - md_start, want);
						throw Fail{b};
					}
				}
				md_done();
			}
			if (top->tr_valid) retire();
			if (dbus.marks != marks.size()) {
				marks.emplace_back(cycles, retires);
#ifdef TB_SYS
				std::vector<u64> v; for (int k = 0; k < 24; k++) v.push_back(top->rootp->tb_sys__DOT__cnt[k]); mcnt.push_back(v);
#endif
			}
			if (top->tr_md_start) { md_restart(); md_start = cycles; md_div = top->tr_md_div; }
			if (cycles - c0 > o.max_cycles || retires > max_retires) throw Fail{"timeout"};
		}
		for (int i = 0; i < 64 && md_pend; i++) { tick(); if (top->tr_md_done) md_done(); }
		flush_held();
		fpu_check();
		return dbus.tohost;
	}
};

// Assemble the random test: ROM jumps to a preamble that loads the state
// and enters the block with "jr k0; mtc0 k1, SR".
void load_rand(SysBus &b, const RandTest &t, bool first)
{
	auto w = [&](u32 va, u32 v) {
		u32 pa = va & 0x1fffffff;
		if (pa >= SysBus::ROM_BASE) memcpy(&b.rom[pa - SysBus::ROM_BASE], &v, 4);
		else memcpy(&b.ram[pa], &v, 4);
	};
	auto lui = [](int r, u32 v) { return 0x3c000000u | (r << 16) | (v >> 16); };
	auto ori = [](int r, u32 v) { return 0x34000000u | (r << 21) | (r << 16) | (v & 0xffff); };
	auto mtc0 = [](int r, int c) { return 0x40800000u | (u32(r) << 16) | (u32(c) << 11); };
	if (first) {
		const u32 rom[] = { lui(26, 0xa0000200), ori(26, 0xa0000200), 0x03400008 /* jr k0 */, 0 };
		for (u32 i = 0; i < 4; i++) w(0xbfc00000 + 4 * i, rom[i]);
		// every vector writes TOHOST = 1 and spins
		const u32 h[] = { lui(26, 0xbff00000), 0x341b0001 /* ori k1,zero,1 */, 0xaf5b0000 /* sw k1,0(k0) */,
		                  0x1000ffff /* b . */, 0 };
		for (u32 vec : {0xbfc00100u, 0xbfc00180u, 0xa0000000u, 0xa0000080u})
			for (u32 i = 0; i < 5; i++) w(vec + 4 * i, h[i]);
	}
	u32 a = 0xa0000200;
	auto e = [&](u32 v) { w(a, v); a += 4; };
	auto li = [&](int r, u32 v) { e(lui(r, v)); e(ori(r, v)); };
	li(1, t.hi); e(0x00200011);                                   // mthi r1
	li(1, t.lo); e(0x00200013);                                   // mtlo r1
	e(mtc0(0, 13));                                               // Cause
	if (t.cp0) {
		for (int i = 0; i < 64; i++) {
			li(1, t.tlb_hi[i]); e(mtc0(1, 10));
			li(1, t.tlb_lo[i]); e(mtc0(1, 2));
			li(1, u32(i) << 8); e(mtc0(1, 0));
			e(0); e(0x42000002);                                  // tlbwi
		}
		li(1, t.index);   e(mtc0(1, 0));
		li(1, t.entrylo); e(mtc0(1, 2));
		li(1, t.entryhi); e(mtc0(1, 10));
		li(1, t.context); e(mtc0(1, 4));
	}
	for (int r = 1; r < 32; r++) if (r != 26 && r != 27) li(r, t.reg[r]);
	li(26, t.pc);
	li(27, t.sr);
	e(0x03400008);                                                // jr k0
	e(mtc0(27, 12));
	for (size_t i = 0; i < t.code.size(); i++) w(0xa0000000u + t.code_pa + 4 * u32(i), t.code[i]);
	if (t.data_base)
		memcpy(&b.ram[t.data_base - 32768], t.data.data(), t.data.size() * 4);
	b.done = false; b.tohost = 0; b.lines = 0; b.dly = 0;
}

} // namespace

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	Opts o;
	for (int i = 1; i < argc; i++) {
		std::string a = argv[i];
		auto num = [&]() { return strtoull(argv[++i], nullptr, 0); };
		if (a == "--seed") o.seed = unsigned(num());
		else if (a == "--lat") o.lat = unsigned(num());
		else if (a == "--trace") o.trace = argv[++i];
		else if (a == "--cyc-trace") o.cyc_trace = argv[++i];
		else if (a == "--pws-inval") o.pws_inval = true;
		else if (a == "--refill1") o.refill1 = true;
		else if (a == "--icache-bits") o.icb = unsigned(num());
		else if (a == "--dcache-bits") o.dcb = unsigned(num());
		else if (a == "--wb-depth") o.wb_depth = unsigned(num());
		else if (a == "--wb-fill") o.wb_fill = true;
		else if (a == "--wb-order") o.wb_order = true;
		else if (a == "--prid") o.prid = u32(num());
		else if (a == "--fcr0") o.fcr0 = u32(num());
		else if (a == "--instrs") o.instrs = num();
		else if (a == "--max-cycles") o.max_cycles = num();
		else if (a == "--no-lockstep") o.lockstep = false;
		else if (a == "--mdlat") o.mdlat = true;
		else if (a == "--rand") o.rand_kind = argv[++i];
		else if (a == "--irq-rand") o.irq_gap = unsigned(num());
		else if (a == "--no-tlb-ops") o.no_tlb_ops = true;
		else if (a == "--kseg0") o.kseg0 = true;
		else if (a == "--ce") o.ce = unsigned(num());
		else if (a == "--cpu-mhz") o.cpu_mhz = strtod(argv[++i], nullptr);
		else if (a[0] == '+') continue;
		else if (a[0] != '-') o.elf = argv[i];
		else { fprintf(stderr, "unknown option %s\n", argv[i]); return 3; }
	}
	if (o.icb < ICACHE_MIN_BITS || o.icb > ICACHE_BITS || o.dcb < DCACHE_MIN_BITS || o.dcb > DCACHE_BITS ||
	    o.wb_depth < 1 || o.wb_depth > WB_DEPTH) {
		fprintf(stderr, "cache bits I %d..%d, D %d..%d, write buffer 1..%d\n", ICACHE_MIN_BITS, ICACHE_BITS,
		        DCACHE_MIN_BITS, DCACHE_BITS, WB_DEPTH);
		return 3;
	}
	Bench b(o);
	std::string name = o.rand_kind ? std::string(o.kseg0 ? "rand0_" : "rand_") + o.rand_kind : o.elf ? o.elf : "?";
	if (!o.rand_kind && name.rfind('/') != std::string::npos) name = name.substr(name.rfind('/') + 1);
	if (name.size() > 4 && name.compare(name.size() - 4, 4, ".elf") == 0) name.resize(name.size() - 4);
	try {
		if (o.rand_kind) {
			std::mt19937 rng(o.seed);
			u64 block = 0, n = 0;
			bool first = true;
			while (block < o.instrs) {
				RandTest t;
				if (!aorand_gen(o.rand_kind, rng, t, o.no_tlb_ops)) { fprintf(stderr, "bad --rand kind\n"); return 3; }
				if (o.kseg0 && (t.pc >> 29) == 5) t.pc -= 0x20000000;
				load_rand(b.dbus, t, first);
				load_rand(b.ibus, t, first);
				first = false;
				b.reset();
				b.blk_lo = t.pc; b.blk_hi = t.pc + 4 * u32(t.code.size());
				b.test_lines = 0;
				b.run(b.retires + 100000, t.irq_line, t.irq_at);
				block = b.block_retires;
				n++;
				if (b.sdram_errors()) throw Fail{"sdram model errors"};
			}
			printf("PASS %s %" PRIu64 " %" PRIu64 " (%" PRIu64 " blocks, %" PRIu64 " block instrs, %" PRIu64 " FP traps)\n",
			       name.c_str(), b.retires, b.cycles, n, block, b.fp_irqs);
			return 0;
		}
		if (!o.elf || !b.dbus.load_elf(o.elf) || !b.ibus.load_elf(o.elf)) { fprintf(stderr, "need test.elf\n"); return 3; }
		if (b.dbus.big_endian != bool(TB_BIG_ENDIAN)) { fprintf(stderr, "ELF and CPU endianness differ\n"); return 3; }
		b.reset();
		u32 th = b.run(~0ull);
		if (b.sdram_errors()) throw Fail{"sdram model errors"};
		if (th == 1 && b.wb_berrs != b.dbus.wberr) {
			printf("FAIL %s wb_berr pulses %" PRIu64 ", write errors %u\n", name.c_str(), b.wb_berrs, b.dbus.wberr);
			return 1;
		}
		for (size_t i = 1; i < b.marks.size(); i++) {
			u64 c = b.marks[i].first - b.marks[i - 1].first, n = b.marks[i].second - b.marks[i - 1].second;
			printf("window %zu: %" PRIu64 " cycles, %" PRIu64 " instrs, CPI %.3f\n", i, c, n, n ? double(c) / n : 0.0);
#ifdef TB_SYS
			printf("cnt %zu:", i); for (int k = 0; k < 24; k++) printf(" %" PRIu64, b.mcnt[i][k] - b.mcnt[i - 1][k]); printf("\n");
#endif
		}
		if (th == 1 && o.wb_fill && b.wb_max != o.wb_depth) {
			printf("FAIL %s write buffer held at most %u of %u\n", name.c_str(), b.wb_max, o.wb_depth);
			return 1;
		}
		if (th == 1) {
			printf("PASS %s %" PRIu64 " %" PRIu64 "%s\n", name.c_str(), b.retires, b.cycles,
			       b.fp_irqs ? (" fptraps=" + std::to_string(b.fp_irqs)).c_str() : "");
			return 0;
		}
		printf("FAIL %s code=%u\n", name.c_str(), th >> 1);
		return 1;
	} catch (Fail &f) {
		printf("FAIL %s %s\n", name.c_str(), f.msg.c_str());
		return 1;
	}
}
