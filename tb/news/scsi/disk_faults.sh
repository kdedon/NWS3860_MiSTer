#!/bin/bash
# The disk tests must pass on the SCSI disk and fail on copies of it with a
# fault planted. usage: disk_faults.sh [part of a name]
here=$(cd "$(dirname "$0")" && pwd); rtl=$here/../../../rtl
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
bad=0; only=$1; idx=0
# PART=k/n splits the list for parallel runs
# a fault may leave bits unused: no warnings as errors
VF="--cc --exe --build -j 1 -O3 -Wno-fatal -Wno-lint --assert --x-assign unique --x-initial unique -CFLAGS -O2 waive.vlt"
run() {        # name, pass or fail, file, sed script, the Mains to test with, the tests (disk)
  case "$1" in *"$only"*) ;; *) return ;; esac
  # PART=k/n runs every n-th fault from the k-th
  idx=$((idx + 1)); [ -n "$PART" ] && [ $(( (idx - 1) % ${PART#*/} )) != "${PART%/*}" ] && return
  rm -rf "$work/t"; mkdir -p "$work/t/rtl/news" "$work/t/rtl/dec"
  cp "$rtl"/news/news_{dmac0266,cxd1180,disk,cdda,fdc}.sv "$work/t/rtl/news"; cp "$rtl/dec/kmin_scsi_ddr.sv" "$work/t/rtl/dec"
  cp "$here"/{Makefile,tb_scsi.cpp,tb_scsi.sv,waive.vlt} "$work/t"
  sed -i "$4" "$work/t/rtl/$3"
  [ "$2" = fail ] && cmp -s "$rtl/$3" "$work/t/rtl/$3" && { echo "FAIL $1: nothing changed"; bad=1; return; }
  make -s -C "$work/t" RTL="$work/t/rtl/news" VF="$VF" obj/Vtb_scsi >"$work/log" 2>&1 ||
    { echo "FAIL $1: does not build"; grep -m3 -E '%(Error|Warning)' "$work/log"; bad=1; return; }
  local got=pass s m
  for m in $5; do for s in 1 2; do
    timeout 1200 nice "$work/t/obj/Vtb_scsi" $s ${6:-disk} $m >"$work/out" 2>&1 || { got=fail; break 2; }
  done; done
  if [ $got = "$2" ]; then echo "PASS $1: $(grep -m1 -E '^[0-9]+:? |^PASS' "$work/out" | cut -d' ' -f2-)"
  else echo "FAIL $1: the test says $got"; bad=1; fi
}
D=news/news_disk.sv; K=dec/kmin_scsi_ddr.sv
run "no fault" pass $D '' "stock ddr mixed"
# the disk, with bytes
run "write address one bit short" fail $D "s/: ptr\[11:0\];/: {1'b0, ptr[10:0]};/" stock
run "a read does not wait for its data" fail $D "s/arrived <= ptr.*/arrived <= 1'b1;/" "stock ddr"
run "a read waits for one byte less" fail $D "s/arrived <= ptr\[12:0\] < got;/arrived <= ptr[12:0] <= got;/" "stock ddr"
run "one block less asked of the image" fail $D "s/{2'd0, acc_n - 4'd1}/{2'd0, acc_n > 4'd1 ? acc_n - 4'd2 : 4'd0}/" stock
run "status before the image has the last blocks" fail $D "s/S_NEXT: if (sd_idle) begin/S_NEXT: if (sd_idle || (wr \&\& len == {12'd0, chunk})) begin/" "stock ddr"
run "status when the image has begun to take them" fail $D "s/S_NEXT: if (sd_idle) begin/S_NEXT: if (sd_idle || sdst == D_ACT) begin/" stock
run "a command does not wait for an access left by a reset" fail $D "s/S_CMD:   avail = sd_idle;/S_CMD:   avail = 1'b1;/; s/if (sd_idle) st <= wr ? S_DOUT : S_DIN;/st <= wr ? S_DOUT : S_DIN;/" "ddr stock"
run "a command moves the address of an access left by a reset" fail $D "s/acc_lba <= toc_start ? W_TOC : tgt != T_CD ? lba :/acc_lba <= toc_start ? W_TOC : tgt != T_CD ? lba + 32'd1 :/" "ddr stock"
run "a reset ends an access" fail $D "s/D_REQ: begin/D_REQ: if (!rst_n || i_rst) sdst <= D_IDLE; else begin/" "ddr stock"
run "an extended message not rejected" fail $D "/din == 8'h01) begin/,/end else/s/^ *rej <= 1'b1;$//" stock all
run "ABORT not taken" fail $D "s/if (mst == M_FIRST \&\& (din == 8'h06 || din == 8'h0C)) st <= S_OFF;//" stock
run "the DMA interrupt before the last bytes are in memory" fail news/news_dmac0266.sv "s/irq  <= irq_in \&\& have == 4'd0;/irq  <= irq_in;/" stock
run "writes to the disk that was used before" fail $D "s/          sd_tgt  <= tgt;/          if (!wr) sd_tgt <= tgt;/" "stock ddr"
run "ends with the disk ejected" fail $D "s/S_NEXT: if (sd_idle) begin/S_NEXT: if (!present[tgt]) st <= S_FREE; else if (sd_idle) begin/" stock
# the request is in DDR3, read back, before sd_rd or sd_wr
run "sd_rd with the request still to come" fail $D "s/if (dd_done) sdst <= a_swp/sdst <= a_swp/" "ddr stock"
run "sd_rd when the request is sent, not read back" fail $K "s/if (hdr) st <= D_RD;/if (hdr \&\& own) begin st <= D_IDLE; done <= 1'b1; end else if (hdr) st <= D_RD;/" "ddr stock"
# only a reply equal to the request
run "any reply is taken" fail $K "s/eq <= w == rq;/eq <= own ? w == rq : 1'b1;/" mixed
run "a reply is taken whatever its sequence number" fail $K "s/eq <= w == rq;/eq <= {w[63:56], w[47:0]} == {rq[63:56], rq[47:0]};/" ddr
run "the sequence number stays" fail $K "s/seq    <= seq + 8'd1;//" ddr
run "the old reply is left in DDR3" fail $K "s/q : ra\[0\] ? 64'd0 : rq;/q : rq;/" ddr
run "an ack without a reply ends the request" fail $K "s/again <= !eq \&\& !e5;/done <= !eq \&\& !e5;/; s/done  <= (eq \&\& wr) || e5;//" mixed
run "asked again as before, not for bytes" fail $K "s/off   <= !eq \&\& !e5;/off   <= 1'b0;/" mixed
# bytes are always taken
run "bytes are not taken" fail $D "s/sd_w \&\& sd_ack\[sd_tgt\] \&\& sd_buff_wr/sd_w \&\& 1'b0/" "stock"
run "bytes are followed by a look at the reply" fail $D "s/sdst <= bytes ? D_IDLE : D_POST;/sdst <= D_POST;/" "stock mixed"
run "a write's data stays in DDR3 after bytes" fail $K "s/if (words) {on, off} <= 2'b00;//" mixed
run "a write's data is not put there" fail $K "s/st     <= wr \&\& on ? D_GET : D_PUT1;/st     <= D_PUT1;/; s/hdr <= !(pre \&\& wr \&\& on);/hdr <= 1'b1;/; s/g_run  <= wr \&\& on;/g_run  <= 1'b0;/" ddr
# a request stays to its end, a burst too
run "a machine reset ends the DDR3 side" fail $D "s/\.clk, \.rst_n(por_n),/.clk, .rst_n(por_n \&\& rst_n),/" ddr
run "a reset drops a request being written" fail $D "s/D_PRE:   if (dd_done) sdst/D_PRE:   if (rst) sdst <= D_IDLE; else if (dd_done) sdst/" ddr
run "the reply's data is taken after the disk is idle" fail $D "s/D_POST: if (dd_done) begin/D_POST: if (dd_done || rst) begin/" ddr
run "reply and data for the other slot" fail $D "s/\.slot(sd_tgt == T_CD ? 3'd3 : {2'b00, sd_tgt\[0\]})/.slot(3'd0)/" ddr
run "one block less through DDR3" fail $D "s/\.n(acc_n),/.n(acc_n > 4'd1 ? acc_n - 4'd1 : acc_n),/" ddr
# a new image during a command: what is asked for already is served, nothing more asked for
run "a new image does not stop the command" fail $D "s/if (st != S_FREE \&\& img_mounted\[tgt\]) swp <= 1'b1;//" "stock ddr"
run "an access not yet asked for goes on" fail $D "s/sdst <= a_swp || img_mounted\[sd_tgt\] ? D_IDLE : D_REQ;/sdst <= D_REQ;/" "ddr stock"
run "only a new image in the last clock drops it" fail $D "s/if (sdst != D_IDLE \&\& img_mounted\[sd_tgt\]) a_swp <= 1'b1;//" "ddr stock"
run "a new image in the clock of the start is missed" fail $D "0,/a_swp   <= img_mounted\[tgt\];/s//a_swp   <= 1'b0;/" "stock ddr"
run "a write's last part is still asked for" fail $D "s/st == S_COMMIT) \&\& !swp;/st == S_COMMIT);/" "stock ddr"
run "the data phase goes on" fail $D "s/((st == S_DIN || st == S_DOUT) \&\& (byte_done || (hs == H_SET \&\& (dly != '0 || !avail))))/1'b0/" "stock ddr"
run "stopped inside a handshake" fail $D "s/(byte_done || (hs == H_SET \&\& (dly != '0 || !avail)))/(hs == H_SET)/" "stock ddr"
run "sense not unit attention" fail $D "s/sns_q == N_CHANGE ? 8'h06 :/sns_q == N_CHANGE ? 8'h05 :/" stock
# the guard: a hard disk changed after a data command is held until reset
run "a changed disk is not held" fail $D "s/else if (guard \&\& img_mounted\[0\] \&\& (used || use_ev)) held <= 1'b1;//" stock
run "a probe makes the disk used" fail $D "s/(rw || op == 8'h2F || op == 8'h04 || op == 8'h07)/1'b1/" stock
run "the MO is guarded" fail $D "s/st == S_DEC3 \&\& tgt == T_HD \&\&/st == S_DEC3 \&\& tgt != T_CD \&\&/; s/else if (guard \&\& img_mounted\[0\] \&\& (used/else if (guard \&\& |img_mounted[1:0] \&\& (used/" stock
run "a held disk takes commands" fail $D "s/if (held \&\& tgt == T_HD \&\& op != 8'h03 \&\& op != 8'h12) d_err = N_NREADY;//" stock
run "a held disk takes no INQUIRY" fail $D "s/if (held \&\& tgt == T_HD \&\& op != 8'h03 \&\& op != 8'h12) d_err/if (held \&\& tgt == T_HD \&\& op != 8'h03) d_err/" stock
run "held sense not 3A" fail $D "s/N_NREADY:  reply = 8'h3A;/N_NREADY:  reply = 8'h28;/" stock
run "an ejected held disk does not answer" fail $D "s/(present\[0\] || held)/present[0]/g" stock
run "a reset does not let go" fail $D "s/    if (!rst_n)                                           held <= 1'b0;/    if (1'b0) held <= 1'b0;/" stock
run "the guard off lets go" fail $D "s/    if (!rst_n)                                           held <= 1'b0;/    if (!rst_n || !guard) held <= 1'b0;/" stock
run "the guard off holds" fail $D "s/else if (guard \&\& img_mounted\[0\]/else if (img_mounted[0]/" stock
# the MO: a new disk brings unit attention once; empty, NOT READY until a reset
run "MO: no unit attention" fail $D "s/mo_ua <= mo_seen \&\& img_size/mo_ua <= 1'b0 \&\& img_size/" stock
run "MO: unit attention kept" fail $D "s/else if (mo_ua_clr)                     mo_ua <= 1'b0;//" stock
run "MO: unit attention before the drive's first command" fail $D "s/mo_ua <= mo_seen \&\& img_size/mo_ua <= img_size/" stock
run "MO: kept after a status cut short" fail $D "s/(st == S_STAT \&\& byte_done \&\& tgt == T_MO \&\& sns\[1\] == N_CHANGE)/1'b0/" "stock ddr"
run "MO: empty drive does not answer" fail $D "s/(i_db\[4\] \&\& mo_live)/(i_db[4] \&\& present[1])/" stock
run "MO: empty drive answers after a reset" fail $D "s/else if (!rst_n \&\& !present\[1\])                   mo_live <= 1'b0;//" stock
run "MO: empty drive takes commands" fail $D "s/else if (!present\[1\]) d_err = N_NODISK;//" stock
run "MO: no disk as 3A" fail $D "s/N_NODISK:  reply = 8'h0A;/N_NODISK:  reply = 8'h3A;/" stock
# a request up at a new image goes at once, whatever Main and the guard
F=news/news_fdc.sv
run "a raised request survives a new image" fail $D "s/if (img_mounted\[sd_tgt\])  sdst <= D_IDLE;/if (1'b0)  sdst <= D_IDLE;/" "stock ddr"
run "floppy: a raised request survives a new image" fail $F "s/D_REQ: if (img_mounted) begin/D_REQ: if (1'b0) begin/" stock floppy
run "floppy: a dropped request ends well" fail $F "s/if (lost) begin/if (1'b0) begin/g" stock floppy
# the CD-ROM drive (Vtb_scsi seed cd)
run "CD: answers without a disc" fail $D "s/(i_db\[6\] \&\& cd_on)/i_db[6]/" stock cd
run "CD: no unit attention" fail $D "s/img_size\[40:9\] != 32'd0) ua <= 1'b1;/img_size[40:9] != 32'd0) ua <= 1'b0;/" stock cd
run "CD: 10-byte Sony commands as 6" fail $D "s/(op\[7:5\] == 3'd6 \&\& tgt == T_CD)/1'b0/" stock cd
run "CD: blocks of 512 as 2048" fail $D "s/craw ? W_RAW + (lba << 2) + lba : lba << cu;/craw ? W_RAW + (lba << 2) + lba : lba << 2;/" stock cd
run "CD: frames in blocks of 2048" fail $D "s/units = craw ? {13'd0, f} : {13'd0, f} << (2'd2 - cu);/units = {13'd0, f};/" stock cd
run "CD: raw block from the frame's start" fail $D "s/roff = bsc == 3'd4 ? 5'd12 : 5'd16;/roff = 5'd0;/" stock cd
run "CD: block length 2352 taken" fail $D "s/      24'd2340: ms_bsc = 3'd4;/      24'd2340, 24'd2352: ms_bsc = 3'd4;/" stock cd
run "CD: TOC of the old disc" fail $D "s/if (!por_n || img_mounted\[2\] || st == S_PREP)/if (!por_n || st == S_PREP)/" stock cd
run "CD: TOC kept over data" fail $D "s/if (!por_n || img_mounted\[2\] || st == S_PREP)/if (!por_n || img_mounted[2])/" stock cd
run "CD: eject while prevented" fail $D "s/8'h1B: if (len\[1\] \&\& !len\[0\] \&\& prevent) d_err = N_PREVENT;/8'h1B: ;/" stock cd
run "CD: lead-out as the last track" fail $D "s/k   <= k == t_last ? 8'd100 : k + 8'd1;/k   <= k == t_last ? 8'd99 : k + 8'd1;/" stock cd
run "CD: play into the data track" fail $D "s/pend   <= pend < s_dlim ? pend : s_dlim;/pend   <= pend;/" stock cd
run "CD: data track played" fail $D "s/else if (s_ctl\[2\])       b_err  <= N_MODE;//" stock cd
run "CD: completion reported forever" fail $D "s/p_seen <= op == 8'h42 || op == 8'hC4;/p_seen <= 1'b0;/" stock cd
run "CD: data read leaves the play on" fail $D "s/|| op == 8'hC0 || rw)) || img_mounted\[2\];/|| op == 8'hC0)) || img_mounted[2];/" stock cd
run "CD: volume of port 1 from port 0" fail $D "s/.vol1(pvol\[1\])/.vol1(pvol[0])/" stock cd
C=news/news_cdda.sv
run "CD: louder by 6 dB" fail $C "s/o_l <= 16'(mp >>> 10);/o_l <= 16'(mp >>> 9);/" stock cd
run "CD: no interpolation" fail $C "s/my <= \$signed({2'b00, frac}); end/my <= 18'sd0; end/" stock cd
run "CD: interpolated across a new sample" fail $C "s/6'd2: begin mx/6'd0: begin mx/; s/6'd3: begin mx/6'd1: begin mx/; s/cyc == 6'd4) i_l/cyc == 6'd2) i_l/; s/cyc == 6'd5) i_r/cyc == 6'd3) i_r/" stock cd
run "CD: rate 48 kHz" fail $C "s/64'd44100 \* 64'd64/64'd48000 * 64'd64/" stock cd
run "CD: sound while paused" fail $C "s/assign run = st == A_PLAY \&\& primed;/assign run = (st == A_PLAY || st == A_PAUSE) \&\& primed;/" stock cd
run "CD: one frame too many" fail $C "s/if (pos + 19'd1 == last) st <= A_DONE;/if (pos == last) st <= A_DONE;/" stock cd
# Not here: the stale-access guards in news_cdda. A play lands during a player
# access only if one starts in the few clocks between the last command byte
# (taken only while the image lane is idle) and the play: the bench cannot aim at it.
# errors from Main
run "errors: a failed read waits for its data" fail $D "s/end else if (blk \&\& a_bad \&\& sd_idle) begin/end else if (1'b0) begin/" ddr errors
run "errors: a write error reported" fail $D "s/st  <= len == {12'd0, chunk} ? S_STAT : S_PREP;/st  <= len == {12'd0, chunk} ? S_STAT : S_PREP; if (dd_bad \&\& wr) begin chk <= 1'b1; sns[tgt] <= N_RDERR; st <= S_STAT; end/" ddr errors
run "errors: the error of an earlier access stays" fail $D "s/          a_bad   <= 1'b0;//" mixed errors
run "errors: a read's sense code 0C" fail $D "s/N_RDERR:   reply = 8'h11;/N_RDERR:   reply = 8'h0C;/" ddr errors
run "errors: sense key ILLEGAL REQUEST" fail $D "s/sns_q == N_RDERR ? 8'h03 : 8'h05;/sns_q == N_RDERR ? 8'h05 : 8'h05;/" ddr errors
run "errors: sense without the valid bit" fail $D "s/reply = sns_q == N_RDERR ? 8'hF0 : 8'h70;/reply = 8'h70;/" ddr errors
run "errors: sense block one off" fail $D "s/sns_lba\[tgt\] <= lba;/sns_lba[tgt] <= lba + 32'd1;/" ddr errors
run "errors: sense block bytes swapped" fail $D "s/sns_lba_q\[7:0\]   : 8'h00;/sns_lba_q[15:8]  : 8'h00;/" ddr errors
run "errors: sense block not latched" fail $D "s/          sns_lba_q <= sns_lba\[tgt\];//" ddr errors
run "errors: an error reply not seen" fail $K "s/bad   <= e5;/bad   <= 1'b0;/" ddr errors
run "errors: an error reply taken as none" fail $K "s/e5 <= w == {8'hE5, rq\[55:0\]};/e5 <= 1'b0;/" ddr errors
run "errors: no fault" pass $D '' "ddr mixed" errors
exit $bad
