#!/usr/bin/env python3
"""The core's PLL, 100 MHz (rtl/pll.v).

  mkpll.py --check                    work out M, N, C and the VCO

It is an integer PLL from 50 MHz: VCO = 50 * M / N, output = VCO / C. Limits
are those of a Cyclone V -7 part: phase detector 5 to 325 MHz, VCO 600 to
1400 MHz; M and C up to 512.
"""
import argparse, re, sys
from fractions import Fraction as F
from pathlib import Path

RTL = Path(__file__).resolve().parent.parent / "rtl"
CORE = RTL / "pll" / "pll_0002.v"
REF, PFD, VCO, MAX = F(50), (F(5), F(325)), (F(600), F(1400)), 512
FREQ = re.compile(r'(\.output_clock_frequency0\(")([\d.]+)( MHz"\))')


def text(f):
    """MHz with six decimals, cut off as Quartus writes them."""
    return "%d.%06d" % divmod(int(f * 10**6), 10**6)


def solve(want):
    """(error, N, M, C) of the nearest output, smallest N first."""
    best = None
    for n in range(1, 11):
        if not PFD[0] <= REF / n <= PFD[1]:
            continue
        for m in range(1, MAX + 1):
            v = REF * m / n
            if VCO[0] <= v <= VCO[1]:
                c = min(max(round(v / want), 1), MAX)
                r = (abs(v / c - want), n, m, c)
                best = min(best or r, r)
    return best


def report(path):
    s = path.read_text()
    got = FREQ.search(s)[2]
    _, n, m, c = solve(F(got))
    ok = text(REF * m / n / c) == text(F(got)) and '.fractional_vco_multiplier("false")' in s
    print(f"{'PASS' if ok else 'FAIL'} {path.name}: {got} MHz, M={m} N={n} C={c}, "
          f"phase detector {float(REF / n):g} MHz, VCO {float(REF * m / n):g} MHz")
    return ok


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--check", action="store_true", required=True)
    ap.parse_args()
    return 0 if report(CORE) else 1


if __name__ == "__main__":
    sys.exit(main())
