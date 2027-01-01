#!/usr/bin/env python3
"""Plant one fault at a time in a copy of the RTL; the bench named must not pass.
   faults.py ROOT OUT [name]"""
import os, re, shutil, subprocess, sys

ROOT, OUT = sys.argv[1], os.path.abspath(sys.argv[2])
ONLY = sys.argv[3] if len(sys.argv) > 3 else ''
LAN = 'rtl/dec/kmin_lance.sv'
NET, ARB, TOP, CORE, SHR, DSK, DDK = 'rtl/news/news_net.sv', 'rtl/dec/ddr_arb.sv', 'rtl/news/n38_top.sv', 'rtl/news/n38_core.sv', 'rtl/news/news_ddr_share.sv', 'rtl/news/news_disk.sv', 'rtl/dec/kmin_scsi_ddr.sv'
F = [  # name, bench, file, text, in its place
 ('tx-index-before-data', 'ring', NET, "S_TXD:   if (w_end) state <= S_TXL;", "S_TXD:   if (w_end) state <= S_TXW;"),
 ('tx-full-ignored',      'ring', NET, "(tx_wr - m_tx_rd) < SLOTS", "(tx_wr - m_tx_rd) < SLOTS + 1"),
 ('tx-minimum-15',        'ring', NET, "MINLEN = 12'd14", "MINLEN = 12'd15"),
 ('tx-maximum-1535',      'ring', NET, "cap_len <= MAXLEN;", "cap_len < MAXLEN;"),
 ('tx-last-word-lost',    'ring', NET, "tx_n     <= tx_len[10:3] + {7'd0, tx_len[2:0] != 3'd0};", "tx_n     <= tx_len[10:3];"),
 ('tx-never-drops',       'ring', NET, "cap_full && !tx_space && &stall", "1'b0"),
 ('rx-long-taken',        'ring', NET, "dlen != 12'd0 && dlen <= MAXLEN", "dlen != 12'd0"),
 ('rx-flags-ignored',     'ring', NET, "ddr_dout[15:12] == 4'd0 && ", ""),
 ('rx-no-padding',        'ring', NET, "(rs_end || rs_pad) && rs_j >= PADLEN - 11'd1", "rs_end"),
 ('rx-padding-dirty',     'ring', NET, "rs_pad ? 8'd0 : rxq", "rxq"),
 ('rx-unpaced',           'ring', NET, "rx_ready) && line == '0;", "rx_ready);"),
 ('rx-no-frame-gap',      'ring', NET, "rs_last ? GAP : BYTE_CLKS - 1", "BYTE_CLKS - 1"),
 ('rx-overrun',           'ring', NET, "live && rx_pend && rx_idle && idle_q", "live && rx_pend && idle_q"),
 ('epoch-stays',          'ring', NET, "epoch + 8'd1}", "8'd1}"),
 ('reset-cuts-burst',     'ring', NET, "(reset || rst_pend) && state == S_IDLE", "reset || (rst_pend && state == S_IDLE)"),
 ('busy-ignored',         'ring', NET, "(ddr_we || ddr_rd) && !ddr_busy", "(ddr_we || ddr_rd)"),
 ('none-still-polls',     'ring', NET, "enable ? S_CLR : decl", "1'b1 ? S_CLR : decl"),
 ('magic-left',           'ring', NET, "enable ? S_CLR : decl ? S_UNDCL : S_IDLE", "enable ? S_CLR : S_IDLE"),
 ('magic-not-renewed',    'ring', NET, "if (ddr_dout != MAGIC) hb_req <= 1'b1;", ""),
 ('arb-beats-crossed',    'ring', ARB, "q_m[q_wp] <= t_m;", "q_m[q_wp] <= 1'b1;"),
 ('arb-no-lock',          'ring', ARB, "lock ? owner : (m0_rd", "(m0_rd"),
 ('arb-command-lost',     'ring', ARB, "end else if (take) k_v <= 1'b1;", "end"),
 ('mac-nibbles-crossed',  'lance', TOP, "{net_mac[43:0], idrom_data[3:0]}", "{idrom_data[3:0], net_mac[47:4]}"),
 ('tx-never-ready',       'lance', CORE, ".tx_ready(net_tx_ready)", ".tx_ready(1'b0)"),
 ('tx-ready-ignored',     'lance', CORE, ".tx_ready(net_tx_ready)", ".tx_ready(1'b1)"),
 ('rx-last-tied',         'lance', CORE, ".rx_last(net_rx_last)", ".rx_last(1'b0)"),
 ('reset-not-wired',      'lance', TOP, ".reset(!ce_rst_n), .enable", ".reset(1'b0), .enable"),
 ('disk-area-moved',      'lance', TOP, "DSK_AREA = 32'h30A00000", "DSK_AREA = 32'h30A02000"),
 ('disk-area-on-ring',    'lance', TOP, "DSK_AREA = 32'h30A00000", "DSK_AREA = 32'h30404000"),
 ('disk-asks-early',      'lance', DSK, "sd_rd[i]       = sdst == D_REQ", "sd_rd[i]       = (sdst == D_REQ || sdst == D_PRE)"),
 ('share-cuts-write',     'lance', SHR, "acc && c_we && (wr_on ? left == 8'd1 : c_burst == 8'd1)", "acc && c_we"),
 ('share-turns-in-read',  'color', SHR, "(last || (!rd_on && !wr_on && !want))", "(last || !want)"),
 ('miss-not-raised',      'chip', LAN, "              ev_miss    <= 1'b1;", ""),
 ('miss-for-others',      'chip', LAN, "if (dst_match) est <= E_RX1;", "if (1'b1) est <= E_RX1;"),
 ('idon-early',           'chip', LAN, "if (idx == 4'd11) begin", "if (idx == 4'd10) begin"),
 ('chain-cut-no-status',  'chip', LAN, "tx_berr ? 16'hC000 : 16'h0400", "16'h0400"),
 ('babble-never',         'chip', LAN, "if (tlen == 11'd1518) ev_babl <= 1'b1;", ""),
 ('tx-stop-offers-byte',  'chip', LAN, "assign tx_valid = !loop && est == E_TXO && !stop;", "assign tx_valid = !loop && est == E_TXO;"),
 ('tx-cut-not-dropped',   'chip', LAN, "assign tx_abort = !reset_n || est == E_TXABT;", "assign tx_abort = !reset_n;"),
 ('tx-abort-ignored',     'ring', NET, "      if (tx_abort) cap_cnt <= 12'd0;\n", ""),
 ('stop-keeps-frame',     'chip', LAN, "      wst      <= W_EMPTY;\n      skip_net", "      skip_net"),
 ('disk-one-byte-wrong',  'color', DDK, "assign x_d      = w[7:0];", "assign x_d      = w[7:0] ^ {7'd0, ba == 13'd1154};"),
]
bad = 0
for name, bench, path, old, new in F:
    if ONLY and ONLY != name: continue
    d = f'{OUT}/{name}'
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    text = open(f'{ROOT}/{path}').read()
    if text.count(old) != 1: print(f'FAIL {name}: text found {text.count(old)} times'); bad += 1; continue
    mut = f'{d}/{os.path.basename(path)}'
    open(mut, 'w').write(text.replace(old, new))
    var = {NET: 'NET_SV', ARB: 'ARB_SV', TOP: 'TOP_SV', CORE: 'CORE_SV', SHR: 'SHR_SV', DSK: 'DSK_SV', DDK: 'DDK', LAN: 'LAN_SV'}[path]
    r = subprocess.run(['make', '-s', bench, f'OBJ={d}/obj', f'{var}={mut}', 'ARGS=+resets=20'], capture_output=True, text=True,
                       cwd=os.path.dirname(os.path.abspath(__file__)))
    out = r.stdout + r.stderr
    built = os.path.exists(f'{d}/obj/{bench}_1.log')
    first = re.search(r'FAILED (.*)|FAIL (.*)', out)
    if not built or r.returncode == 0 or not first:
        print(f'FAIL {name}: ' + ('not caught' if built else 'did not build\n' + out[-600:])); bad += 1
    else: print(f'caught {name}: {(first[1] or first[2])[:90]}', flush=True)
    for b in 'ring', 'lance', 'color', 'chip', 'sdram': shutil.rmtree(f'{d}/obj/{b}', ignore_errors=True)   # 100 MB each; the logs stay
print('FAIL faults' if bad else 'PASS faults'); sys.exit(bad != 0)
