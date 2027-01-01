#!/usr/bin/env python3
"""check_pll.py <PLL> <the framework's HDMI PLL> <scan-out>: both reconfigurable and
fractional. The same parameters must be set, the loop alike, and the dividers
must give the frequencies that are named. The scan-out's line and frame must
take as long as the board's: 1696 pixels at 108.18 MHz, 1056 lines."""
import re, sys


def params(path):
    body = re.search(r"altera_pll #\((.*?)\)\s*altera_pll_i", open(path).read(), re.S)[1]
    return {k: v.strip('"') for k, v in re.findall(r"\.(\w+)\s*\(([^()]*)\)", body)}


pll, ref = params(sys.argv[1]), params(sys.argv[2])
OWN = r"output_clock_frequency0|[mc]_cnt_(hi_div|lo_div|odd_div_duty_en)0?|pll_(vco_div|output_clk_frequency|fractional_division)"
bad = [f"{k}: {pll.get(k)}, framework {ref.get(k)}" for k in sorted(pll.keys() | ref.keys())
       if (k in pll) != (k in ref) or pll[k] != ref[k] and not re.fullmatch(OWN, k)]


def mhz(p):
    return float(p.split()[0])


for p in (pll, ref):
    div = {c: int(p[f"{c}_hi_div{n}"]) + int(p[f"{c}_lo_div{n}"]) for c, n in (("m_cnt", ""), ("c_cnt", "0"))}
    vco = 50 * (div["m_cnt"] + int(p["pll_fractional_division"]) / 2**32)
    if abs(vco - mhz(p["pll_output_clk_frequency"])) > 1e-4 or abs(vco / div["c_cnt"] - mhz(p["output_clock_frequency0"])) > 1e-4:
        bad.append(f"frequencies: {vco} / {div['c_cnt']}")
    if not 600 <= vco * int(p["pll_vco_div"]) <= 1300:
        bad.append(f"oscillator at {vco * int(p['pll_vco_div'])} MHz")
    for c, n in (("m_cnt", ""), ("c_cnt", "0")):
        if (p[f"{c}_odd_div_duty_en{n}"] == "true") != (div[c] % 2 == 1):
            bad.append(f"{c}: duty")
    frac = int(p["pll_fractional_division"]) / 2**32
    if not 0.05 <= frac <= 0.95:
        bad.append(f"fraction {frac}")
    print(f"     {p['output_clock_frequency0']}: M {div['m_cnt']} + {frac:.7f}, C {div['c_cnt']}, oscillator {vco * int(p['pll_vco_div']):.3f} MHz")

tot = {k: int(v) for k, v in re.findall(r"\b([HV]_TOT) = (\d+)", open(sys.argv[3]).read())}
m = int(pll["m_cnt_hi_div"]) + int(pll["m_cnt_lo_div"])
got = 50 * (m + int(pll["pll_fractional_division"]) / 2**32) / (int(pll["c_cnt_hi_div0"]) + int(pll["c_cnt_lo_div0"]))
line, real = tot["H_TOT"] / got, 1696 / 108.18
print(f"     line {line:.6f} us, the board's {real:.6f}; frame rate {1e6 / line / tot['V_TOT']:.4f} Hz")
if abs(line / real - 1) > 1e-6 or tot["V_TOT"] != 1056:
    bad.append("line or frame time differs from the board's")
print("\n".join(bad + ["FAIL pll" if bad else "PASS pll"]))
sys.exit(bool(bad))
