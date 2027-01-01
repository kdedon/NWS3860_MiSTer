// R3010 FPU bench: a stub integer pipeline (D, E, M, W, global advance)
// drives the COP1 port with random stalls, bubbles and interrupts. An
// architectural mirror (the reference model) is updated in program order at
// retire; every MFC1/SWC1/CFC1/BC1 result and every trap is checked there.
//
// Vector modes read Berkeley testfloat_gen output on stdin; "rand" generates
// dependent instruction streams over a few registers.
#include "Vr3010_fpu.h"
#include "verilated.h"
#include "r3010_ref.h"

#include <cinttypes>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <random>
#include <string>
#include <vector>

namespace {

enum Kind { K_NONE, K_X, K_MFC1, K_CFC1, K_MTC1, K_CTC1, K_BC1, K_LWC1, K_SWC1 };

Kind kind_of(uint32_t i)
{
  unsigned const op = i >> 26, rs = i >> 21 & 31;
  if (op == 0x31) return K_LWC1;
  if (op == 0x39) return K_SWC1;
  if (op != 0x11) return K_NONE;
  switch (rs) {
  case 0: return K_MFC1;
  case 2: return K_CFC1;
  case 4: return K_MTC1;
  case 6: return K_CTC1;
  case 8: return (i >> 17 & 15) == 0 ? K_BC1 : K_X;
  default: return K_X;
  }
}

uint32_t cop1(unsigned rs, unsigned rt, unsigned fs, unsigned fd, unsigned fn)
{
  return 0x11u << 26 | rs << 21 | rt << 16 | fs << 11 | fd << 6 | fn;
}
uint32_t i_mtc1(unsigned fs) { return cop1(4, 5, fs, 0, 0); }
uint32_t i_mfc1(unsigned fs) { return cop1(0, 5, fs, 0, 0); }
uint32_t i_ctc1(unsigned fs) { return cop1(6, 5, fs, 0, 0); }
uint32_t i_cfc1(unsigned fs) { return cop1(2, 5, fs, 0, 0); }
uint32_t i_lwc1(unsigned ft) { return 0x31u << 26 | 4u << 21 | ft << 16 | 0x40; }
uint32_t i_swc1(unsigned ft) { return 0x39u << 26 | 4u << 21 | ft << 16 | 0x40; }
uint32_t i_bc1(bool t)       { return 0x11u << 26 | 8u << 21 | (t ? 1u : 0u) << 16 | 3; }

struct Ins {
  uint32_t instr = 0;
  uint32_t rt = 0;      // GPR value (MTC1/CTC1) or memory word (LWC1)
  bool tf = false;      // testfloat expectation present
  uint64_t tf_val = 0;
  unsigned tf_flags = 0;
};

struct Slot {
  bool v = false;
  Ins in;
  Kind k = K_NONE;
  long pidx = -1;       // program index, -1 for bubbles and handler code
  bool handler = false;
  uint32_t rdata = 0;
  bool cond = false;
  bool first = false;
};

struct Opts {
  std::string op = "rand";
  unsigned rm = 0;
  std::string en = "cycle";
  unsigned seed = 1;
  unsigned stall = 20, bubble = 20, irq = 5, masked = 10;  // %, %, per mille, %
  unsigned ce = 100;                                       // % of cycles with ce
  long n = -1;
  bool cmp_nan_traps = true;
  uint32_t fcr0 = 0x0320;
  bool verbose = false;
};

struct Stats {
  long vectors = 0, xops = 0, traps = 0, cause_e = 0, cause_v = 0, cause_z = 0, cause_o = 0,
       cause_i = 0, fp_irqs = 0, ext_irqs = 0, tf_checked = 0, cycles = 0;
};

Opts opt;
Stats st;
std::mt19937 rng;
Vr3010_fpu *top;
r3010_state mir;

std::vector<Ins> prog;
size_t pc;
std::deque<Ins> inject;
Slot D, E, M, W;
bool ie = true;              // FP and external interrupts taken
bool in_handler = false;
bool handler_queued = false;
long cur_vec = 0;
int expect_int = -1;         // fpu_int value due next cycle, -1 none

unsigned rnd(unsigned n) { return std::uniform_int_distribution<unsigned>(0, n - 1)(rng); }
bool pct(unsigned p) { return rnd(100) < p; }

[[noreturn]] void fail(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void fail(const char *fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  std::printf("FAIL %s rm=%u vector=%ld cycle=%ld: ", opt.op.c_str(), opt.rm, cur_vec, st.cycles);
  std::vprintf(fmt, ap);
  std::printf("\n");
  va_end(ap);
  std::printf("  program:");
  for (auto &p : prog) std::printf(" %08x/%08x", p.instr, p.rt);
  std::printf("\n  mirror fcr31=%08x\n", mir.fcr31);
  std::exit(1);
}

void queue_handler()
{
  if (handler_queued) return;
  Ins a; a.instr = i_cfc1(31);
  Ins b; b.instr = i_ctc1(31); b.rt = mir.fcr31 & ~0x3f000u;
  inject.push_back(a);
  inject.push_back(b);
  handler_queued = true;
}

uint32_t cfc1_value(unsigned fs)
{
  return fs == 0 ? opt.fcr0 : fs == 31 ? mir.fcr31 : 0;
}

void count_cause(uint32_t fcr31)
{
  unsigned const c = fcr31 >> 12 & 63;
  if (c & 32) st.cause_e++;
  if (c & 16) st.cause_v++;
  if (c & 8) st.cause_z++;
  if (c & 4) st.cause_o++;
  if (c & 1) st.cause_i++;
}

// Retire the instruction in M into the mirror.
void retire(const Slot &s)
{
  uint32_t const i = s.in.instr;
  unsigned const ft = i >> 16 & 31, fs = i >> 11 & 31;
  switch (s.k) {
  case K_MTC1: mir.fgr[fs] = s.in.rt; break;
  case K_LWC1: mir.fgr[ft] = s.in.rt; break;
  case K_CTC1: if (fs == 31) mir.fcr31 = s.in.rt & R3010_FCR31_MASK; break;
  case K_MFC1:
    if (s.rdata != mir.fgr[fs]) fail("MFC1 f%u dut=%08x ref=%08x", fs, s.rdata, mir.fgr[fs]);
    break;
  case K_SWC1:
    if (s.rdata != mir.fgr[ft]) fail("SWC1 f%u dut=%08x ref=%08x", ft, s.rdata, mir.fgr[ft]);
    break;
  case K_CFC1:
    if (s.rdata != cfc1_value(fs)) fail("CFC1 $%u dut=%08x ref=%08x", fs, s.rdata, cfc1_value(fs));
    break;
  case K_BC1:
    if (s.cond != bool(mir.fcr31 >> 23 & 1)) fail("BC1 cond dut=%d ref=%d", s.cond, !s.cond);
    break;
  case K_X: {
    st.xops++;
    r3010_state const before = mir;
    int const trapped = r3010_ref_exec(&mir, i, opt.cmp_nan_traps);
    if (opt.verbose)
      std::printf("retire %08x fs=%08x:%08x ft=%08x:%08x fcr31 %08x -> %08x\n", i,
                  before.fgr[(i >> 11 & 31) | 1], before.fgr[i >> 11 & 31],
                  before.fgr[(i >> 16 & 31) | 1], before.fgr[i >> 16 & 31], before.fcr31, mir.fcr31);
    count_cause(mir.fcr31);
    if (trapped) {
      if (ie) fail("instr %08x committed, reference traps (cause %02x)", i, mir.fcr31 >> 12 & 63);
      st.traps++;
    } else if (s.in.tf) {
      unsigned const fd = i >> 6 & 31;
      bool const d = (i & 63) == 0x21 || ((i >> 21 & 31) == 17 && (i & 63) != 0x20 && (i & 63) != 0x24);
      uint64_t const got = d ? ((uint64_t)mir.fgr[fd | 1] << 32 | mir.fgr[fd & 30]) : mir.fgr[fd];
      unsigned const c = mir.fcr31 >> 12 & 31;
      unsigned const tfc = s.in.tf_flags & 0x1d;   // same bit order, minus underflow
      if (got != s.in.tf_val || c != tfc)
        fail("reference disagrees with testfloat: %016" PRIx64 "/%02x vs %016" PRIx64 "/%02x",
             got, c, s.in.tf_val, tfc);
      st.tf_checked++;
    }
    break;
  }
  default: break;
  }
  if (s.handler && s.k == K_CTC1) {
    in_handler = false;
    handler_queued = false;
  }
  if (!ie && r3010_ref_int(mir.fcr31)) {
    expect_int = 1;
    queue_handler();
  }
}

void tick()
{
  top->clk = 1;
  top->eval();
  top->clk = 0;
  top->eval();
  st.cycles++;
}

void set_idle_inputs()
{
  top->cp1_adv = 0;
  top->cp1_e_start = 0;
  top->cp1_e_instr = 0;
  top->cp1_m_commit = 0;
  top->cp1_kill = 0;
  top->cp1_w_load = 0;
  top->cp1_w_ft = 0;
  top->cp1_w_data = 0;
}

bool pipe_empty() { return !D.v && !E.v && !M.v && !W.v; }

void cycle()
{
  if (opt.ce < 100 && !pct(opt.ce)) {   // the FPU must not move without ce
    set_idle_inputs();
    top->ce = 0;
    tick();
    top->ce = 1;
    return;
  }
  if (!D.v) {
    if (!inject.empty()) {
      D = Slot(); D.v = true; D.in = inject.front(); D.handler = true; inject.pop_front();
      D.k = kind_of(D.in.instr);
      in_handler = true;
    } else if (pc < prog.size() && !in_handler) {
      D = Slot(); D.v = true;
      if (pct(opt.bubble)) D.in.instr = 0;
      else { D.in = prog[pc]; D.pidx = long(pc++); }
      D.k = kind_of(D.in.instr);
    }
  }

  set_idle_inputs();
  top->cp1_d_valid = D.v && D.k != K_NONE;
  top->cp1_d_instr = D.v ? D.in.instr : 0;
  top->cp1_e_rt = E.v ? E.in.rt : 0;
  if (W.v && W.first && W.k == K_LWC1) {
    top->cp1_w_load = 1;
    top->cp1_w_ft = W.in.instr >> 16 & 31;
    top->cp1_w_data = W.in.rt;
  }
  top->eval();

  bool const stall = top->cp1_d_stall, hold = top->cp1_m_hold, fint = top->fpu_int;
  if (expect_int >= 0 && int(fint) != expect_int)
    fail("fpu_int=%d, expected %d", fint, expect_int);
  expect_int = -1;
  if (!ie && fint && !r3010_ref_int(mir.fcr31) && !in_handler && !(M.v && M.k == K_X))
    fail("fpu_int with nothing pending");

  bool kill = false, adv = false;
  long restart = -1;
  if (M.v && ie && !in_handler && !M.handler && fint) {
    // FP interrupt on the instruction in M
    st.fp_irqs++;
    kill = true;
    if (r3010_ref_int(mir.fcr31)) {
      restart = M.pidx;                       // raised earlier: rerun this one
    } else {
      if (M.k != K_X) fail("fpu_int on non-arithmetic %08x", M.in.instr);
      r3010_state const before = mir;
      if (!r3010_ref_exec(&mir, M.in.instr, opt.cmp_nan_traps))
        fail("instr %08x trapped, reference does not", M.in.instr);
      if (opt.verbose)
        std::printf("trap   %08x fs=%08x:%08x ft=%08x:%08x fcr31 %08x -> %08x\n", M.in.instr,
                    before.fgr[(M.in.instr >> 11 & 31) | 1], before.fgr[M.in.instr >> 11 & 31],
                    before.fgr[(M.in.instr >> 16 & 31) | 1], before.fgr[M.in.instr >> 16 & 31],
                    before.fcr31, mir.fcr31);
      st.traps++;
      st.xops++;
      count_cause(mir.fcr31);
      restart = M.pidx + 1;
    }
    queue_handler();
  } else if (M.v && ie && !in_handler && !M.handler && M.pidx >= 0 && rnd(1000) < opt.irq) {
    st.ext_irqs++;
    kill = true;
    restart = M.pidx;
  } else if (!hold && !pct(opt.stall)) {
    adv = true;
  }

  bool const commit = adv && M.v && M.k != K_NONE;
  bool const d_moves = adv && D.v && !(D.k != K_NONE && stall);
  bool const e_start = d_moves && D.k != K_NONE;

  if (opt.verbose)
    std::printf("%8ld D=%d:%08x E=%d:%08x M=%d:%08x W=%d st=%d hold=%d int=%d adv=%d kill=%d\n",
                st.cycles, D.v, D.in.instr, E.v, E.in.instr, M.v, M.in.instr, W.v, stall, hold,
                fint, adv, kill);
  top->cp1_kill = kill;
  top->cp1_adv = adv;
  top->cp1_m_commit = commit;
  top->cp1_e_start = e_start;
  top->cp1_e_instr = e_start ? D.in.instr : 0;
  top->eval();

  if (adv && E.v) E.rdata = top->cp1_e_rdata;
  if (E.v && E.k == K_BC1) E.cond = top->cp1_cond;   // the CPU branches in E

  tick();

  W.first = false;
  if (kill) {
    long r = restart;
    for (Slot *s : {&D, &E})
      if (s->v && s->pidx >= 0 && (r < 0 || s->pidx < r)) r = s->pidx;
    if (r >= 0) pc = size_t(r);
    D.v = E.v = M.v = false;
  } else if (adv) {
    if (commit) retire(M);
    W = M; W.first = true;
    M = E;
    if (d_moves) { E = D; D.v = false; }
    else E.v = false;
  }
  if (pipe_empty() && inject.empty() && pc >= prog.size() && r3010_ref_int(mir.fcr31) && ie &&
      !in_handler)
    queue_handler();
  if (st.cycles > 2000000000L) fail("timeout");
}

void run_program()
{
  pc = 0;
  long guard = 0;
  while (pc < prog.size() || !inject.empty() || D.v || E.v || M.v || in_handler) {
    cycle();
    if (++guard > 200000) fail("program did not finish");
  }
  // let W drain
  for (int i = 0; i < 2; i++) cycle();
}

// ---------------------------------------------------------------- programs
uint32_t en_for(long idx)
{
  static const unsigned cyc[7] = { 0, 0x1f, 16, 8, 4, 2, 1 };
  if (opt.en == "0") return 0;
  if (opt.en == "all") return 0x1f;
  return cyc[idx % 7];
}

Ins mk(uint32_t instr, uint32_t rt = 0) { Ins i; i.instr = instr; i.rt = rt; return i; }

void push_load(unsigned r, uint32_t v)
{
  prog.push_back(pct(50) ? mk(i_mtc1(r), v) : mk(i_lwc1(r), v));
}

void push_read(unsigned r)
{
  prog.push_back(mk(pct(50) ? i_mfc1(r) : i_swc1(r)));
}

void push_ctc1(long idx)
{
  uint32_t const v = opt.rm | (rng() & 0x1f) << 2 | en_for(idx) << 7 | (rng() & 1) << 23;
  prog.push_back(mk(i_ctc1(31), v));
}

void push_value(unsigned r, uint64_t v, bool dbl)
{
  if (!dbl) { push_load(r, uint32_t(v)); return; }
  if (pct(50)) { push_load(r & 30, uint32_t(v)); push_load(r | 1, uint32_t(v >> 32)); }
  else         { push_load(r | 1, uint32_t(v >> 32)); push_load(r & 30, uint32_t(v)); }
}

void push_result_reads(unsigned fd, bool dbl)
{
  if (dbl) { push_read(fd & 30); push_read(fd | 1); }
  else push_read(fd);
  prog.push_back(mk(i_cfc1(31)));
  if (pct(5)) prog.push_back(mk(i_cfc1(rnd(32))));
}

// two distinct operand registers (distinct pairs for doubles), any destination
void pick_regs(bool dbl, unsigned &fs, unsigned &ft, unsigned &fd)
{
  fs = rnd(32);
  do ft = rnd(32); while (dbl ? (ft >> 1) == (fs >> 1) : ft == fs);
  fd = rnd(32);
}

struct OpDesc { const char *name; unsigned fmt, fn, nops; bool src_d, res_d; };
const OpDesc ops[] = {
  { "f32_add", 16, 0, 2, false, false }, { "f32_sub", 16, 1, 2, false, false },
  { "f32_mul", 16, 2, 2, false, false }, { "f32_div", 16, 3, 2, false, false },
  { "f64_add", 17, 0, 2, true, true },   { "f64_sub", 17, 1, 2, true, true },
  { "f64_mul", 17, 2, 2, true, true },   { "f64_div", 17, 3, 2, true, true },
  { "i32_to_f32", 20, 0x20, 1, false, false }, { "i32_to_f64", 20, 0x21, 1, false, true },
  { "f32_to_f64", 16, 0x21, 1, false, true },  { "f64_to_f32", 17, 0x20, 1, true, false },
  { "f32_to_i32", 16, 0x24, 1, false, false }, { "f64_to_i32", 17, 0x24, 1, true, false },
};

bool read_tokens(std::vector<uint64_t> &t, size_t n)
{
  t.clear();
  char buf[256];
  if (!std::fgets(buf, sizeof buf, stdin)) return false;
  char *p = buf;
  for (size_t i = 0; i < n; i++) {
    char *e;
    t.push_back(std::strtoull(p, &e, 16));
    if (e == p) return false;
    p = e;
  }
  return true;
}

void run_vectors()
{
  const OpDesc *od = nullptr;
  bool cmp = false, unary = false, dbl = false;
  for (auto &o : ops) if (opt.op == o.name) od = &o;
  if (opt.op == "f32_cmp" || opt.op == "f64_cmp") { cmp = true; dbl = opt.op[1] == '6'; }
  if (opt.op == "f32_unary" || opt.op == "f64_unary") { unary = true; dbl = opt.op[1] == '6'; }
  if (!od && !cmp && !unary) { std::fprintf(stderr, "unknown op %s\n", opt.op.c_str()); std::exit(2); }

  std::vector<uint64_t> t;
  size_t const ntok = cmp ? 4 : unary ? 3 : od->nops + 2;
  for (cur_vec = 0; opt.n < 0 || cur_vec < opt.n; cur_vec++) {
    if (!read_tokens(t, ntok)) break;
    prog.clear();
    ie = !pct(opt.masked);
    push_ctc1(cur_vec);
    unsigned fs, ft, fd;
    if (cmp) {
      pick_regs(dbl, fs, ft, fd);
      push_value(fs, t[0], dbl);
      push_value(ft, t[1], dbl);
      for (unsigned c = 0; c < 16; c++) {
        prog.push_back(mk(cop1(dbl ? 17 : 16, ft, fs, 0, 0x30 | c)));
        prog.push_back(mk(i_bc1(pct(50))));
      }
      prog.push_back(mk(i_cfc1(31)));
    } else if (unary) {
      pick_regs(dbl, fs, ft, fd);
      push_value(fs, t[0], dbl);
      for (unsigned fn : { 5u, 6u, 7u }) {
        fd = rnd(32);
        push_value(fd, rng() | uint64_t(rng()) << 32, dbl);
        push_value(fs, t[0], dbl);
        prog.push_back(mk(cop1(dbl ? 17 : 16, 0, fs, fd, fn)));
        push_result_reads(fd, dbl);
      }
    } else {
      pick_regs(od->src_d, fs, ft, fd);
      push_value(fd, rng() | uint64_t(rng()) << 32, od->res_d);
      push_value(fs, t[0], od->src_d);
      if (od->nops == 2) push_value(ft, t[1], od->src_d);
      Ins x = mk(cop1(od->fmt, od->nops == 2 ? ft : 0, fs, fd, od->fn));
      x.tf = true;
      x.tf_val = t[od->nops];
      x.tf_flags = unsigned(t[od->nops + 1]);
      prog.push_back(x);
      push_result_reads(fd, od->res_d);
    }
    run_program();
    st.vectors++;
  }
}

// ---------------------------------------------------------------- random
uint32_t special32()
{
  static const uint32_t pool[] = {
    0x00000000, 0x80000000, 0x3f800000, 0xbf800000, 0x7f800000, 0xff800000,
    0x7fbfffff, 0x7fc00000, 0x7f800001, 0xffc00000, 0x00000001, 0x807fffff,
    0x00800000, 0x80800000, 0x7f7fffff, 0xff7fffff, 0x4f000000, 0xcf000000,
    0x4effffff, 0xcf000001, 0x3f000000, 0x40400000, 0x00800001, 0x7f000000,
    // high words of doubles near the D, S and W limits
    0x7fefffff, 0x7fe00000, 0x00100000, 0x000fffff, 0x80100000, 0x3ff00000,
    0x41e00000, 0xc1e00000, 0x41dfffff, 0x7ff00000, 0x7ff80000, 0x7ff40000,
    0x47efffff, 0x47f00000, 0x38100000, 0x380fffff, 0x36a00000, 0x00000000,
  };
  return pct(50) ? pool[rnd(sizeof pool / 4)] : uint32_t(rng());
}

void run_random()
{
  static const unsigned fns_sd[] = { 0, 1, 2, 3, 5, 6, 7, 0x20, 0x21, 0x24, 0x30, 0x32, 0x34,
                                     0x36, 0x39, 0x3c, 0x3e, 0x3f };
  long const count = opt.n < 0 ? 2000 : opt.n;
  for (cur_vec = 0; cur_vec < count; cur_vec++) {
    prog.clear();
    ie = !pct(opt.masked);
    unsigned const nreg = 4 + rnd(5);
    push_ctc1(cur_vec);
    for (int k = 0; k < 40; k++) {
      unsigned const r = rnd(nreg), r2 = rnd(nreg), r3 = rnd(nreg);
      unsigned const w = rnd(100);
      if (w < 35) {
        unsigned fmt, fn;
        if (pct(3))      { fmt = rnd(32); fn = rnd(64); }
        else if (pct(15)) { fmt = 20; fn = pct(90) ? 0x20 + rnd(2) : rnd(64); }
        else             { fmt = 16 + rnd(2); fn = fns_sd[rnd(sizeof fns_sd / 4)]; }
        prog.push_back(mk(cop1(fmt, r2, r, r3, fn)));
      } else if (w < 50) prog.push_back(mk(i_mtc1(r), special32()));
      else if (w < 65) prog.push_back(mk(i_lwc1(r), special32()));
      else if (w < 73) prog.push_back(mk(i_mfc1(r)));
      else if (w < 81) prog.push_back(mk(i_swc1(r)));
      else if (w < 86) prog.push_back(mk(i_bc1(pct(50))));
      else if (w < 88) prog.push_back(mk(0x11u << 26 | 8u << 21 | (2 + rnd(30)) << 16));
      else if (w < 92) prog.push_back(mk(i_cfc1(pct(70) ? 31 : rnd(32))));
      else if (w < 97) {
        uint32_t v = opt.rm | (rng() & 0x1f) << 2 | en_for(rng()) << 7 | (rng() & 1) << 23;
        if (pct(10)) v |= (rng() & 0x3f) << 12;
        prog.push_back(mk(i_ctc1(pct(90) ? 31 : rnd(32)), v));
      } else {
        // unimplemented rs values
        static const unsigned rsv[] = { 1, 3, 5, 7, 9, 12, 18, 21, 31 };
        prog.push_back(mk(cop1(rsv[rnd(9)], r2, r, r3, rnd(64))));
      }
    }
    for (unsigned r = 0; r < nreg; r++) push_read(r);
    prog.push_back(mk(i_cfc1(31)));
    run_program();
    st.vectors++;
  }
}

void usage()
{
  std::fprintf(stderr,
    "Vtb --op <f32_add|...|f32_cmp|f64_cmp|f32_unary|f64_unary|rand> [--rm 0-3]\n"
    "    [--en 0|all|cycle] [--seed N] [--n N] [--stall %%] [--bubble %%] [--irq permille]\n"
    "    [--masked %%] [--cmp-nan-traps 0|1] [--fcr0 hex] [--ce %%]   vectors on stdin\n");
  std::exit(2);
}

}  // namespace

int main(int argc, char **argv)
{
  Verilated::commandArgs(argc, argv);
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    auto val = [&]() -> const char * { if (i + 1 >= argc) usage(); return argv[++i]; };
    if (a == "--op") opt.op = val();
    else if (a == "--rm") opt.rm = unsigned(std::atoi(val()));
    else if (a == "--en") opt.en = val();
    else if (a == "--seed") opt.seed = unsigned(std::atoi(val()));
    else if (a == "--n") opt.n = std::atol(val());
    else if (a == "--stall") opt.stall = unsigned(std::atoi(val()));
    else if (a == "--bubble") opt.bubble = unsigned(std::atoi(val()));
    else if (a == "--irq") opt.irq = unsigned(std::atoi(val()));
    else if (a == "--masked") opt.masked = unsigned(std::atoi(val()));
    else if (a == "--cmp-nan-traps") opt.cmp_nan_traps = std::atoi(val()) != 0;
    else if (a == "--fcr0") opt.fcr0 = uint32_t(std::strtoul(val(), nullptr, 16));
    else if (a == "--ce") opt.ce = unsigned(std::atoi(val()));
    else if (a == "--verbose") opt.verbose = true;
    else if (a.rfind("+", 0) == 0) ;
    else usage();
  }
  rng.seed(opt.seed);
  r3010_ref_init();
  std::memset(&mir, 0, sizeof mir);

  top = new Vr3010_fpu;
  top->en = 1;
  top->ce = 1;
  top->cfg_fcr0 = opt.fcr0;
  set_idle_inputs();
  top->cp1_d_valid = 0;
  top->cp1_d_instr = 0;
  top->cp1_e_rt = 0;
  top->rst_n = 0;
  top->clk = 0;
  top->eval();
  for (int i = 0; i < 8; i++) tick();
  top->rst_n = 1;

  // FGRs power up undefined; give the mirror and the DUT the same contents
  prog.clear();
  for (unsigned r = 0; r < 32; r++) prog.push_back(mk(i_mtc1(r), 0));
  {
    unsigned const s = opt.stall, b = opt.bubble, q = opt.irq;
    opt.stall = opt.bubble = opt.irq = 0;
    run_program();
    opt.stall = s; opt.bubble = b; opt.irq = q;
  }

  if (opt.op == "rand") run_random();
  else run_vectors();

  std::printf("PASS %s rm=%u en=%s vectors=%ld xops=%ld traps=%ld causeE=%ld V=%ld Z=%ld O=%ld "
              "I=%ld fpirq=%ld extirq=%ld tfchk=%ld cycles=%ld\n",
              opt.op.c_str(), opt.rm, opt.en.c_str(), st.vectors, st.xops, st.traps, st.cause_e,
              st.cause_v, st.cause_z, st.cause_o, st.cause_i, st.fp_irqs, st.ext_irqs,
              st.tf_checked, st.cycles);
  top->final();
  delete top;
  return 0;
}
