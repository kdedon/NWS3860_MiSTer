// news_mix: every sound level against the CD-ROM drive's extremes and a
// sweep, at each CD attenuation; the sum is exact and never clips.
#include <cstdio>
#include <cstdlib>
#include "Vnews_mix.h"

int main() {
  Vnews_mix t;
  int errs = 0, peak = 0;
  auto step = [&](int a, int s, int c) {
    int s2 = -s - 1 > 32767 ? 32767 : -s - 1;
    t.cd_att = a; t.snd_l = s; t.snd_r = s2; t.cd_l = c; t.cd_r = -c;
    t.clk = 0; t.eval(); t.clk = 1; t.eval();
    int r = (int16_t)t.aud_l, rr = (int16_t)t.aud_r;
    int want = s - (s >> 2) + (c >> a), wr = s2 - (s2 >> 2) + (-c >> a);
    if (r != want || rr != wr) { if (errs++ < 10) printf("FAIL -%d dB, sound %d cd %d: %d %d, not %d %d\n", 6 * a, s, c, r, rr, want, wr); }
    if (abs(want) > 32767 || abs(wr) > 32767) { if (errs++ < 10) printf("FAIL sound %d cd %d clips\n", s, c); }
    if (abs(r) > peak) peak = abs(r);
  };
  for (int a = 0; a < 4; a++) {
    for (int s = -32768; s <= 32767; s++) for (int c : {-8160, -8159, 0, 8159, 8160}) step(a, s, c);
    for (int c = -8160; c <= 8160; c++) for (int s : {-32768, -1, 0, 32767}) step(a, s, c);
    // the CD alone at full scale: 8160 less 6 dB a step
    step(a, 0, 8160);
    int cd = (int16_t)t.aud_l;
    printf("CD at -%2d dB: full-scale disc peaks at %d\n", 6 * a, cd);
    if (cd != 8160 >> a) { errs++; printf("FAIL attenuation %d: %d\n", a, cd); }
  }
  printf("%s mix: peak %d of 32767, %d errors\n", errs ? "FAIL" : "PASS", peak, errs);
  return errs != 0;
}
