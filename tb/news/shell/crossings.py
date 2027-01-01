#!/usr/bin/env python3
"""crossings.py: post_fit.py's check of the clock crossings on a list made
here, whole and with one fault at a time; and crossings.tcl with stand-ins
for Quartus's commands, if there is a tclsh."""
import io, shutil, subprocess, sys, tempfile
from contextlib import redirect_stdout
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "scripts"))
sys.dont_write_bytecode = True
import post_fit

FB = "emu:emu|n38_top:u_top|n38_core:u_core|news_nwb512:u_fb"
FBC, SCAN = "emu:emu|n38_top:u_top|n38_core:u_core|news_nwb225:u_fbc", "emu:emu|n38_top:u_top|n38_core:u_core|news_nwb225:u_fbc|news_fbscan:u_scan"
RAM, HPS, OSD = FB + "|altsyncram:line_ram_rtl_0|ram", "emu:emu|hps_io:hps_io", "osd:vga_osd"
TIMED = {
    "core pixel": [(f"{FB}|ctl[{3 + j}]", f"{FB}|news_sync:g_dim[{j}].u|s[0]") for j in (0, 1)] + [
        (f"{FBC}|news_ramdac:u_dac|mask[{i}]", f"{FBC}|news_ramdac:u_dac|news_sync:g_mask[{i}].u|s[0]") for i in range(8)] + [
        (f"{FBC}|news_ramdac:u_dac2|mask[{i}]", f"{FBC}|news_ramdac:u_dac2|news_sync:g_mask[{i}].u|s[0]") for i in range(8)] + [
        (f"{SCAN}|alt_f", f"{SCAN}|news_sync:u_alt|s[0]"),
        ("emu:emu|n38_top:u_top|color", "emu:emu|n38_top:u_top|n38_core:u_core|news_sync:u_p_color|s[0]"),
        ("emu:emu|n38_top:u_top|color", "emu:emu|news_sync:u_s_wide|s[0]"),
        ("emu:emu|news_fbsel:fbsel|en", "emu:emu|news_sync:u_s_fbon|s[0]"),
        ("emu:emu|n38_top:u_top|n38_core:u_core|news_cswap:u_cswap|fb_wide", "emu:emu|news_sync:u_s_wide2|s[0]"),
        ("emu:emu|turn", "emu:emu|news_sync:u_s_turn|s[0]"),
        (f"{FB}|park", f"{FB}|news_sync:u_park|s[0]"), (f"{SCAN}|park", f"{SCAN}|news_sync:u_park|s[0]")] + [
        (f"{HPS}|status[{i}]", f"emu:emu|news_sync:u_s_{n}|s[0]")
        for i, n in ((10, "ar0"), (11, "ar1"), (34, "sc0"), (35, "sc1"), (32, "bd0"), (33, "bd1"))] + [
        (f"{HPS}|direct_video", "emu:emu|news_sync:u_s_dv|s[0]"),
        (f"{FB}|turn_q", f"{FB}|news_sync:u_turn|s[0]"),
        (f"{FB}|vesa_q", f"{FB}|news_sync:u_vesa|s[0]"), ("emu:emu|pix108", "emu:emu|news_sync:u_s_ve|s[0]"),
        (SCAN + "|altsyncram:line_ram_rtl_0|ram", SCAN + "|ram_q[5]"),
        (FBC + "|news_ramdac:u_dac|altsyncram:pal_pix_rtl_0|ram", FBC + "|news_ramdac:u_dac|q_pal[3]"),
        (RAM, f"{FB}|pix_sr[7]"), (f"{HPS}|new_vmode", f"{HPS}|video_calc:video_calc|old_vmode"),
        (f"{OSD}|altsyncram:osd_buffer_rtl_0|ram", f"{OSD}|osd_byte[3]")],
    "pixel core": [(f"{FB}|rd_gray[{i}]", f"{FB}|news_sync:g_rd[{i}].u|s[0]") for i in range(10)] + [
        (f"{SCAN}|rd_gray[{i}]", f"{SCAN}|news_sync:g_rd[{i}].u|s[0]") for i in range(10)] + [
        (f"{FBC}|vid_vs", f"{SCAN}|news_sync:u_vs|s[0]"),
        (f"{FB}|vid_vs", f"{FB}|news_sync:u_vs|s[0]"),
        (f"{FB}|p_parked", f"{FB}|news_sync:u_parked|s[0]"), (f"{SCAN}|p_parked", f"{SCAN}|news_sync:u_parked|s[0]"),
        ("sys_top|fb_vbl", "emu:emu|news_sync:u_s_vbl|s[0]"), (f"{HPS}|video_calc:video_calc|vid_hcnt[1]", f"{HPS}|video_calc:video_calc|dout[1]")],
}
CUT = [(f"{OSD}|infoh[3]", f"{OSD}|osd_de[0]"), (f"{HPS}|status[2]", "emu:emu|video_freak:video_freak|arxo[1]")]


def text(timed=TIMED, cut=CUT, extra=0, tail=""):
    out = ""
    for way, pairs in timed.items():
        c = cut if way == "core pixel" else []
        out += f"CDC {len(pairs) + len(c) + extra} {way}\n"
        out += "".join(f"CROSS timed {a} -> {b}\n" for a, b in pairs) + "".join(f"CROSS cut {a} -> {b}\n" for a, b in c)
    return out + tail + "END\n"


def check(post):
    post_fit.bad = 0
    log = io.StringIO()
    with redirect_stdout(log):
        post_fit.check_crossings(post)
    return post_fit.bad == 0, log.getvalue()


def plus(way, *pairs):
    return text(dict(TIMED, **{way: TIMED[way] + list(pairs)}))


S = TIMED["core pixel"][0]
FAULTS = {
    "a register without a synchroniser": plus("core pixel", (f"{FB}|ctl[0]", f"{FB}|p_de")),
    "the other way": plus("pixel core", (f"{FB}|vc[0]", f"{FB}|fs_req")),
    "into another device": plus("pixel core", (f"{FB}|vid_vs", "emu:emu|n38_top:u_top|n38_core:u_core|kmin_scc:u_scc|c_go")),
    "second register of a synchroniser": plus("core pixel", (S[0], S[1].replace("s[0]", "s[1]"))),
    "copy of a synchroniser's first register": plus("core pixel", (S[0], S[1] + "~DUPLICATE")),
    "logic before a synchroniser": plus("core pixel", (f"{FB}|ctl[0]", S[1])),
    "a synchroniser lost": text(dict(TIMED, **{"core pixel": TIMED["core pixel"][1:]})),
    "line RAM read into another register": plus("core pixel", (RAM, f"{FB}|p_de")),
    "line RAM's read address": plus("core pixel", (f"{FB}|wr_line[0]", RAM)),
    "another RAM": plus("core pixel", (f"{FB}|wr_line[0]", f"{FB}|altsyncram:font_rtl_0|ram")),
    "hps_io outside the measuring": plus("pixel core", (f"{FB}|vid_vs", f"{HPS}|io_dout[1]")),
    "the OSD's settings, not its picture": plus("core pixel", (f"{OSD}|infoh[1]", f"{OSD}|osd_de[0]")),
    "framework register": plus("core pixel", ("cfg[3]", "vga_out:vga_out|dout[1]")),
    "false path to the machine": text(cut=CUT + [(f"{HPS}|status[1]", f"{FB}|p_de")]),
    "false path from the machine": text(cut=CUT + [(f"{FB}|ctl[0]", "emu:emu|video_freak:video_freak|arxo[1]")]),
    "a pair not listed": text(extra=1),
    "one way missing": text({"core pixel": TIMED["core pixel"]}),
    "no list": "END\n",
    "an error in Tcl": text(tail="CDCERR clock not found\n"),
}
fails = 0


def res(ok, what, log=""):
    global fails
    fails += not ok
    print(("PASS " if ok else "FAIL ") + what + ("" if ok else "\n" + log))


ok, log = check(text())
res(ok, "the machine's own crossings", log)
for name, post in FAULTS.items():
    ok, log = check(post)
    res(not ok, "caught: " + name, log)

# a design of five registers and a RAM: collections are lists, a path is {from to}
STUB = r"""
set cut 1
proc get_node_info {opt n} {return $n}
proc get_path_info {opt p} {lindex $p [expr {$opt eq "-to"}]}
proc foreach_in_collection {v c body} {uplevel 1 [list foreach $v $c $body]}
proc get_collection_size c {llength $c}
proc get_clocks c {expr {$c eq "gone" ? {} : [list $c]}}
proc get_ports p {return $p}
proc reset_design {} {set ::cut 0}
proc create_clock args {}
proc derive_pll_clocks {} {}
proc update_timing_netlist {} {}
proc get_timing_paths args {
	foreach o {-setup -pairs_only} {if {$o ni $args} {error "no $o"}}
	set args [lsearch -all -inline -not -exact $args -setup]
	array set a [lsearch -all -inline -not -exact $args -pairs_only]
	if {$a(-from_clock) eq "pix"} {return {{c d}}}
	set r {{a|b[0] u|s[0]} {w[0] {f|altsyncram:m|altsyncram_x1:auto_generated|ram_block1a0~porta_we_reg}} {w[0] {f|altsyncram:m|altsyncram_x1:auto_generated|ram_block1a1~porta_we_reg}}}
	if {!$::cut} {lappend r {status[1] x[2]}}
	return $r
}
"""
WANT = ["CDC 3 core pixel", "CROSS timed a|b[0] -> u|s[0]", "CROSS cut status[1] -> x[2]",
        "CROSS timed w[0] -> f|altsyncram:m|ram", "CDC 1 pixel core", "CROSS timed c -> d"]
if shutil.which("tclsh"):
    with tempfile.TemporaryDirectory() as d:
        def tcl(call):
            (Path(d) / "t.tcl").write_text(STUB + f"source {REPO}/scripts/crossings.tcl\ncrossings stdout {call}\n")
            r = subprocess.run(["tclsh", Path(d) / "t.tcl"], capture_output=True, text=True)
            return (r.stdout + r.stderr).splitlines()
        got = tcl("core pix")
        res(got == WANT, "crossings.tcl with stand-ins", "\n".join(got))
        got = tcl("core gone")
        res(any(x.startswith("CDCERR") for x in got), "crossings.tcl reports a missing clock", "\n".join(got))
else:
    print("SKIP no tclsh")
sys.exit(fails != 0)
