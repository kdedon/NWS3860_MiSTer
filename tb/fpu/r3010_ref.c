#include "r3010_ref.h"
#ifdef __cplusplus
extern "C" {
#endif
#include "softfloat.h"
#ifdef __cplusplus
}
#endif

enum { C_I = 1, C_U = 2, C_O = 4, C_Z = 8, C_V = 16, C_E = 32 };

static int dn32(uint32_t v)   { return ((v >> 23) & 0xff) == 0 && (v & 0x7fffff); }
static int inf32(uint32_t v)  { return ((v >> 23) & 0xff) == 0xff; }  // inf or NaN
static int nan32(uint32_t v)  { return inf32(v) && (v & 0x7fffff); }
static int snan32(uint32_t v) { return nan32(v) && (v & 0x400000); }
static int dn64(uint64_t v)   { return ((v >> 52) & 0x7ff) == 0 && (v & 0xfffffffffffffull); }
static int inf64(uint64_t v)  { return ((v >> 52) & 0x7ff) == 0x7ff; }
static int nan64(uint64_t v)  { return inf64(v) && (v & 0xfffffffffffffull); }
static int snan64(uint64_t v) { return nan64(v) && (v & (1ull << 51)); }
static int zero32(uint32_t v) { return (v & 0x7fffffff) == 0; }
static int zero64(uint64_t v) { return (v & ~(1ull << 63)) == 0; }
static float32_t F32(uint32_t v) { float32_t f; f.v = v; return f; }
static float64_t F64(uint64_t v) { float64_t f; f.v = v; return f; }

static unsigned map_flags(unsigned f)
{
  unsigned c = 0;
  if (f & softfloat_flag_inexact)  c |= C_I;
  if (f & softfloat_flag_overflow) c |= C_O;
  if (f & softfloat_flag_infinite) c |= C_Z;
  if (f & softfloat_flag_invalid)  c |= C_V;
  return c;
}

void r3010_ref_init(void)
{
  softfloat_detectTininess = softfloat_tininess_beforeRounding;
}

int r3010_ref_int(uint32_t fcr31)
{
  return (fcr31 >> 17 & 1) || ((fcr31 >> 12) & (fcr31 >> 7) & 0x1f);
}

static uint64_t rd64(const r3010_state *s, unsigned r)
{
  return (uint64_t)s->fgr[r | 1] << 32 | s->fgr[r & 30];
}

static void wr64(r3010_state *s, unsigned r, uint64_t v)
{
  s->fgr[r & 30] = (uint32_t)v;
  s->fgr[r | 1] = (uint32_t)(v >> 32);
}

static int trap(r3010_state *s, unsigned cause)
{
  s->fcr31 = (s->fcr31 & ~0x3f000u) | cause << 12;
  return 1;
}

enum { W_NONE, W_S, W_D, W_C };

int r3010_ref_exec(r3010_state *s, uint32_t in, int cmp_nan_traps)
{
  unsigned const rs = in >> 21 & 31, ft = in >> 16 & 31, fs = in >> 11 & 31, fd = in >> 6 & 31;
  unsigned const fn = in & 63;
  unsigned const en = s->fcr31 >> 7 & 31;
  unsigned const inval = (en & C_V) ? C_V : C_E;
  static const uint_fast8_t rmode[4] = {
    softfloat_round_near_even, softfloat_round_minMag, softfloat_round_max, softfloat_round_min };
  uint_fast8_t const rm = rmode[s->fcr31 & 3];

  int reserved = 0, two = 0, arith = 0, cmp = 0, toint = 0;
  int const dbl = rs == 17;
  if (in >> 26 != 0x11) reserved = 1;
  else if (rs == 16 || rs == 17) {
    if (fn <= 3) { two = 1; arith = 1; }
    else if (fn == 5 || fn == 7) arith = 1;
    else if (fn == 6) ;
    else if (fn == 0x20) { if (dbl) arith = 1; else reserved = 1; }
    else if (fn == 0x21) { if (!dbl) arith = 1; else reserved = 1; }
    else if (fn == 0x24) toint = 1;
    else if (fn >= 0x30) { two = 1; cmp = 1; }
    else reserved = 1;
  } else if (rs == 20) {
    if (fn != 0x20 && fn != 0x21) reserved = 1;
  } else reserved = 1;

  if (reserved) return trap(s, C_E);

  uint32_t const a32 = s->fgr[fs], b32 = s->fgr[ft];
  uint64_t const a64 = rd64(s, fs), b64 = rd64(s, ft);

  if (rs == 20) {                                  // CVT.S.W, CVT.D.W
    softfloat_exceptionFlags = 0;
    softfloat_roundingMode = rm;
    unsigned w;
    uint64_t r;
    if (fn == 0x20) { r = i32_to_f32((int32_t)a32).v; w = W_S; }
    else            { r = i32_to_f64((int32_t)a32).v; w = W_D; }
    unsigned const c = map_flags(softfloat_exceptionFlags);
    if (c & en) return trap(s, c);
    s->fcr31 = (s->fcr31 & ~0x3f000u) | c << 12 | c << 2;
    if (w == W_S) s->fgr[fd] = (uint32_t)r; else wr64(s, fd, r);
    return 0;
  }

  int dn, nan, snan, infa;
  if (dbl) {
    dn   = dn64(a64) || (two && dn64(b64));
    nan  = nan64(a64) || (two && nan64(b64));
    snan = snan64(a64) || (two && snan64(b64));
    infa = inf64(a64);
  } else {
    dn   = dn32(a32) || (two && dn32(b32));
    nan  = nan32(a32) || (two && nan32(b32));
    snan = snan32(a32) || (two && snan32(b32));
    infa = inf32(a32);
  }

  if (fn == 6) {                                   // MOV: plain copy
    if (dbl) wr64(s, fd, a64); else s->fgr[fd] = a32;
    return 0;
  }
  if (dn) return trap(s, C_E);

  if (cmp) {
    int c;
    if (nan) {
      if (cmp_nan_traps) return trap(s, C_E);
      if ((fn & 8) || snan) return trap(s, inval);
      c = fn & 1;
    } else {
      int eq, lt;
      if (dbl) { eq = f64_eq(F64(a64), F64(b64)); lt = f64_lt(F64(a64), F64(b64)); }
      else     { eq = f32_eq(F32(a32), F32(b32)); lt = f32_lt(F32(a32), F32(b32)); }
      c = ((fn & 2) && eq) || ((fn & 4) && lt);
    }
    s->fcr31 = (s->fcr31 & ~(0x3f000u | 1u << 23)) | (unsigned)c << 23;
    return 0;
  }

  if (toint && infa) return trap(s, inval);
  if (arith && nan) return trap(s, snan ? inval : C_E);

  if (fn <= 3) {
    int inv;
    if (dbl) {
      int const ia = inf64(a64), ib = inf64(b64), za = zero64(a64), zb = zero64(b64);
      int const sd = (a64 >> 63) != (b64 >> 63);
      inv = (fn == 0 && ia && ib && sd) || (fn == 1 && ia && ib && !sd) ||
            (fn == 2 && ((ia && zb) || (ib && za))) || (fn == 3 && ((ia && ib) || (za && zb)));
    } else {
      int const ia = inf32(a32), ib = inf32(b32), za = zero32(a32), zb = zero32(b32);
      int const sd = (a32 >> 31) != (b32 >> 31);
      inv = (fn == 0 && ia && ib && sd) || (fn == 1 && ia && ib && !sd) ||
            (fn == 2 && ((ia && zb) || (ib && za))) || (fn == 3 && ((ia && ib) || (za && zb)));
    }
    if (inv) return trap(s, inval);
  }

  softfloat_exceptionFlags = 0;
  softfloat_roundingMode = rm;
  uint64_t r = 0;
  unsigned w = W_S;
  if (dbl) {
    float64_t const A = F64(a64), B = F64(b64);
    switch (fn) {
    case 0:    r = f64_add(A, B).v; w = W_D; break;
    case 1:    r = f64_sub(A, B).v; w = W_D; break;
    case 2:    r = f64_mul(A, B).v; w = W_D; break;
    case 3:    r = f64_div(A, B).v; w = W_D; break;
    case 5:    r = a64 & ~(1ull << 63); w = W_D; break;
    case 7:    r = a64 ^ (1ull << 63); w = W_D; break;
    case 0x20: r = f64_to_f32(A).v; w = W_S; break;
    case 0x24: r = (uint32_t)f64_to_i32(A, rm, 1); w = W_S; break;
    }
  } else {
    float32_t const A = F32(a32), B = F32(b32);
    switch (fn) {
    case 0:    r = f32_add(A, B).v; break;
    case 1:    r = f32_sub(A, B).v; break;
    case 2:    r = f32_mul(A, B).v; break;
    case 3:    r = f32_div(A, B).v; break;
    case 5:    r = a32 & 0x7fffffff; break;
    case 7:    r = a32 ^ 0x80000000; break;
    case 0x21: r = f32_to_f64(A).v; w = W_D; break;
    case 0x24: r = (uint32_t)f32_to_i32(A, rm, 1); break;
    }
  }
  unsigned const f = softfloat_exceptionFlags;
  if (toint && (f & softfloat_flag_invalid)) return trap(s, inval);

  // tiny before rounding: inexact ones flag underflow, exact ones are denormal
  int const tiny = !toint && ((f & softfloat_flag_underflow) ||
                              (w == W_S ? dn32((uint32_t)r) : dn64(r)));
  if (tiny) return trap(s, C_E);

  unsigned const c = map_flags(f);
  if (c & en) return trap(s, c);
  s->fcr31 = (s->fcr31 & ~0x3f000u) | c << 12 | c << 2;
  if (w == W_S) s->fgr[fd] = (uint32_t)r; else wr64(s, fd, r);
  return 0;
}
