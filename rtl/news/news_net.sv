// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/fit/net_ring.sv, differs from 181dfb2 (MANIFEST).
// Ethernet frames between the LANCE's byte streams and the generic network
// bridge in the MiSTer's Main, through a frame ring in DDR3.
// From net_ring.sv of the DECstation core (same author),
// with these additions: no access to DDR3 while disabled, short received
// frames padded, frames dropped when Main takes none.
//
// Ring: 64-bit little-endian words from DDR3 word BASE.
//   word 0       core  epoch in 7:0 (new at each reset), 'MNET' in 63:32
//   word 1       core  tx_wr: frames put in the TX ring
//   word 2       Main  tx_rd: frames taken
//   word 3       Main  rx_wr: frames put in the RX ring
//   word 4       core  rx_rd: frames taken
//   word 5       Main  MAC in use (bit 63 valid)
//   word 6       core  configuration: version 1, slots, interface, MAC
//   word 7       core  magic 'MSTRNET1'
//   0x200+0x100n core  TX slot n: length word, then the frame
//   0xA00+0x100n Main  RX slot n, likewise
// After reset: words 1-4 cleared, then word 0. Words 6-7 are written when
// enabled, again when word 6 changes or a poll finds 6 or 7 overwritten;
// disabling writes 0 to word 7, once, and then the port is silent. Words
// 2-7 are read every POLL_CYCLES.
//
// TX: a frame from tx_* is gathered whole in 2 KB (tx_ready low until it
// is posted), then burst-written to its slot, then its length, then tx_wr.
// tx_abort drops the frame being gathered.
// Frames outside 14-1536 bytes, and all while the ring is not declared,
// are dropped. So is a frame that has waited STALL_POLLS polls for a free
// slot, and from then on every frame at once until a slot is free: a chip
// on a dead network sends into the void, it does not stop.
// RX: the next slot's length, then the frame is burst-read into 2 KB and
// rx_rd advanced; the bytes go out on rx_* (valid held until ready), with
// zeros up to 60: tap0 gives frames shorter than any on a cable. A slot
// with a length outside 1-1536 is skipped. Bytes come no faster than a
// 10 Mbit/s line: BYTE_CLKS apart, and 24 byte times (FCS, gap, preamble)
// between frames, so a burst from Main uses up the chip's receive ring no
// sooner than on a cable.
//
// One clock (DDRAM_CLK = clk). Synchronous reset, taken by the DDR
// sequencer at its next idle state so that no burst is cut.
`default_nettype none

module news_net #(
  parameter logic [28:0] BASE        = 29'h0608_0000,   // byte 0x30400000
  parameter int          LOG2_SLOTS  = 3,               // 1-8 slots per direction
  parameter int          POLL_CYCLES = 2000,            // 20 us at 100 MHz
  parameter int          STALL_POLLS = 4096,            // 82 ms; a power of two
  parameter int          BYTE_CLKS   = 80               // 0.8 us at 100 MHz; 1 or more
) (
  input  logic        clk,
  input  logic        reset,

  input  logic        enable,
  input  logic [2:0]  iface,      // 0 none, 1 eth0, 2 eth1, 3 wlan0, 4 tap0, 5 macvlan
  input  logic [47:0] mac,        // byte 0 in 47:40

  input  logic        tx_valid,
  input  logic [7:0]  tx_data,
  input  logic        tx_last,
  input  logic        tx_abort,
  output logic        tx_ready,
  output logic        rx_valid,
  output logic [7:0]  rx_data,
  output logic        rx_last,
  input  logic        rx_ready,

  input  logic        ddr_busy,
  output logic [7:0]  ddr_burstcnt,
  output logic [28:0] ddr_addr,
  input  logic [63:0] ddr_dout,
  input  logic        ddr_dout_ready,
  output logic        ddr_rd,
  output logic [63:0] ddr_din,
  output logic [7:0]  ddr_be,
  output logic        ddr_we
);

  localparam logic [63:0] MAGIC  = 64'h3154_454E_5254_534D;   // "MSTRNET1"
  localparam logic [31:0] TAG    = 32'h4D4E_4554;             // 'MNET'
  localparam logic [11:0] MAXLEN = 12'd1536;
  localparam logic [11:0] MINLEN = 12'd14;
  localparam logic [31:0] SLOTS  = 32'd1 << LOG2_SLOTS;
  localparam logic [2:0]  IDXM   = 3'((4'd1 << LOG2_SLOTS) - 4'd1);
  localparam logic [10:0] PADLEN = 11'd60;
  localparam int          PCW    = $clog2(POLL_CYCLES);
  localparam int          SCW    = $clog2(STALL_POLLS);
  localparam int          GAP    = 25 * BYTE_CLKS - 1;
  localparam int          LNW    = $clog2(GAP + 1) + 1;

  typedef enum logic [3:0] {
    S_IDLE, S_CLR, S_EPOCH, S_DECL, S_UNDCL, S_TXD, S_TXL, S_TXW,
    S_PRD, S_PWT, S_RLR, S_RLW, S_RDR, S_RDW, S_RRD
  } s_e;

  // Justification: (reg-a) sequencer state, beat count and the count plus
  // one (a beat taken then only selects the TX buffer's next address);
  // ring counters and Main's last polled ones; the epoch (kept over reset so each start
  // differs); the magic is in DDR3 (kept over reset, to be taken back); declared
  // since the reset, and its timers; the configuration written; polls without a free slot.
  s_e          state = S_IDLE;
  logic [7:0]  k, k1;
  logic [31:0] tx_wr, rx_rd, m_tx_rd, m_rx_wr;
  logic [7:0]  epoch = 8'd0;
  logic        decl  = 1'b0;
  logic        live, hb_req, poll_req;
  logic        rst_pend = 1'b1;
  logic [PCW-1:0] poll_cnt;
  logic [63:0] cfg_wr;
  logic [SCW-1:0] stall;

  logic [63:0] cfg_word;
  assign cfg_word = {mac[7:0], mac[15:8], mac[23:16], mac[31:24], mac[39:32], mac[47:40],
                     1'b1, iface, 1'b0, 3'(LOG2_SLOTS), 8'd1};

  assign ddr_be = 8'hFF;

  // ---------------------------------------------------------------- TX capture
  // Justification: (reg-a) the frame buffer and its read; the bytes taken,
  // the word being gathered, the frame held and its length.
  (* ramstyle = "M10K" *) logic [63:0] txb [256];
  logic [63:0] txq, cap_w;
  logic [11:0] cap_cnt, tx_len;
  logic        cap_full, tx_space, tx_drop;

  logic        tx_take, txb_we, tx_done, acc;
  logic [2:0]  cap_p;
  logic [63:0] cap_m;
  logic [11:0] cap_len;
  logic [7:0]  txb_ra;

  assign tx_take  = tx_valid && tx_ready;
  assign cap_p    = cap_cnt[2:0];
  assign cap_m    = (cap_p == 3'd0 ? 64'd0 : cap_w) | ({56'd0, tx_data} << {cap_p, 3'b000});
  assign txb_we   = tx_take && cap_cnt < MAXLEN && (cap_p == 3'd7 || tx_last);
  assign cap_len  = cap_cnt + 12'd1;
  assign tx_ready = !cap_full;

  // a burst beat taken by the port
  assign acc    = (ddr_we || ddr_rd) && !ddr_busy;
  assign txb_ra = state == S_TXD && acc ? k1 : k;

  always_ff @(posedge clk) begin
    if (txb_we) txb[cap_cnt[10:3]] <= cap_m;
    txq <= txb[txb_ra];
  end

  always_ff @(posedge clk) begin
    if (reset) begin
      cap_cnt  <= 12'd0;
      cap_full <= 1'b0;
    end else begin
      if (tx_take) begin
        cap_w <= cap_m;
        if (tx_last) begin
          cap_cnt <= 12'd0;
          tx_len  <= cap_len;
        end else if (cap_cnt != 12'hFFF) cap_cnt <= cap_len;
      end
      if (tx_abort) cap_cnt <= 12'd0;
      if (tx_done || tx_drop || !live) cap_full <= 1'b0;
      else if (tx_take && tx_last) cap_full <= cap_len >= MINLEN && cap_len <= MAXLEN;
    end
  end

  // ---------------------------------------------------------------- RX buffer and streamer
  // Justification: (reg-a) the frame buffer and its read; streamer
  // position, length, whether the word read matches the position, past the frame's end;
  // the line's time left for the byte or the gap after the frame.
  (* ramstyle = "M10K" *) logic [63:0] rxb [256];
  logic [63:0] rxq;
  logic [LNW-1:0] line;
  logic        rs_act, rs_fresh, rs_pad;
  logic [10:0] rs_j, rs_len, rx_len;

  logic        rxb_we, rx_go, rs_load, rs_end, rs_last;
  assign rxb_we  = state == S_RDW && ddr_dout_ready;
  assign rs_load = rs_act && rs_fresh && (!rx_valid || rx_ready) && line == '0;
  assign rs_end  = rs_j == rs_len - 11'd1;
  assign rs_last = (rs_end || rs_pad) && rs_j >= PADLEN - 11'd1;

  always_ff @(posedge clk) begin
    if (rxb_we) rxb[k] <= ddr_dout;
    rxq <= rxb[rs_j[10:3]];
  end

  always_ff @(posedge clk) begin
    if (reset) begin
      rs_act   <= 1'b0;
      rs_fresh <= 1'b0;
      rx_valid <= 1'b0;
      rx_last  <= 1'b0;
      line     <= '0;
    end else begin
      rs_fresh <= !(rx_go || rs_load);
      if (rs_load)         line <= LNW'(rs_last ? GAP : BYTE_CLKS - 1);
      else if (line != '0) line <= line - LNW'(1);
      if (rx_valid && rx_ready) rx_valid <= 1'b0;
      if (rx_go) begin
        rs_act <= 1'b1;
        rs_j   <= 11'd0;
        rs_len <= rx_len;
        rs_pad <= 1'b0;
      end else if (rs_load) begin
        rx_valid <= 1'b1;
        rx_data  <= rs_pad ? 8'd0 : rxq[{rs_j[2:0], 3'b000} +: 8];
        rx_last  <= rs_last;
        rs_j     <= rs_j + 11'd1;
        if (rs_end)  rs_pad <= 1'b1;
        if (rs_last) rs_act <= 1'b0;
      end
    end
  end

  // ---------------------------------------------------------------- DDR sequencer
  logic [2:0]  tx_idx, rx_idx;
  logic [28:0] tx_slot, rx_slot;
  logic [7:0]  tx_n, rx_n, blen;  // tx_n: a clock behind tx_len, so current in S_TXD; rx_n: registered with rx_len
  logic        rx_pend, hb_due, dlen_ok, rx_idle, last_beat, w_end, r_end;
  logic [11:0] dlen;

  assign tx_idx   = tx_wr[2:0] & IDXM;
  assign rx_idx   = rx_rd[2:0] & IDXM;
  assign tx_slot  = BASE + 29'h200 + {18'd0, tx_idx, 8'd0};
  assign rx_slot  = BASE + 29'hA00 + {18'd0, rx_idx, 8'd0};
  // The ring counters change only outside S_IDLE, so these, a clock behind
  // them, are current from the second clock in S_IDLE on (idle_q), and the
  // counters plus one whenever they are written.
  // Justification: (reg-b) 32-bit compares and increments off the paths
  // into the sequencer and the DDR3 port.
  logic        idle_q;
  logic [31:0] tx_wr1, rx_rd1;
  always_ff @(posedge clk) begin
    idle_q   <= state == S_IDLE;
    tx_n     <= tx_len[10:3] + {7'd0, tx_len[2:0] != 3'd0};
    tx_space <= (tx_wr - m_tx_rd) < SLOTS;
    // counters a ring apart are Main's from before our reset: wait for its resync
    rx_pend  <= m_rx_wr != rx_rd && (m_rx_wr - rx_rd) <= SLOTS;
    tx_wr1   <= tx_wr + 32'd1;
    rx_rd1   <= rx_rd + 32'd1;
  end
  assign tx_drop  = cap_full && !tx_space && &stall;
  always_ff @(posedge clk) begin
    if (reset || tx_space)                          stall <= '0;
    else if (cap_full && poll_cnt == '0 && !(&stall)) stall <= stall + SCW'(1);
  end
  assign hb_due   = enable && (!live || hb_req || cfg_word != cfg_wr);
  assign dlen     = ddr_dout[11:0];
  assign dlen_ok  = ddr_dout[15:12] == 4'd0 && dlen != 12'd0 && dlen <= MAXLEN;
  assign rx_idle  = !rs_act && !rx_valid;

  assign ddr_we = state == S_CLR || state == S_EPOCH || state == S_DECL || state == S_UNDCL ||
                  state == S_TXD || state == S_TXL || state == S_TXW || state == S_RRD;
  assign ddr_rd = state == S_PRD || state == S_RLR || state == S_RDR;

  always_comb begin
    unique case (state)
      S_CLR:        blen = 8'd4;
      S_PRD, S_PWT: blen = 8'd6;
      S_DECL:       blen = 8'd2;
      S_TXD:        blen = tx_n;
      S_RDR, S_RDW: blen = rx_n;
      default:      blen = 8'd1;
    endcase
    ddr_burstcnt = (state == S_PWT || state == S_RLW || state == S_RDW) ? 8'd1 : blen;
    unique case (state)
      S_CLR:   ddr_addr = BASE + 29'd1;
      S_DECL:  ddr_addr = BASE + 29'd6;
      S_UNDCL: ddr_addr = BASE + 29'd7;
      S_TXD:   ddr_addr = tx_slot + 29'd1;
      S_TXL:   ddr_addr = tx_slot;
      S_TXW:   ddr_addr = BASE + 29'd1;
      S_RRD:   ddr_addr = BASE + 29'd4;
      S_PRD:   ddr_addr = BASE + 29'd2;
      S_RLR:   ddr_addr = rx_slot;
      S_RDR:   ddr_addr = rx_slot + 29'd1;
      default: ddr_addr = BASE;
    endcase
    unique case (state)
      S_EPOCH: ddr_din = {TAG, 24'd0, epoch + 8'd1};
      S_DECL:  ddr_din = k == 8'd0 ? cfg_word : MAGIC;
      S_TXD:   ddr_din = txq;
      S_TXL:   ddr_din = {52'd0, tx_len};
      S_TXW:   ddr_din = {32'd0, tx_wr1};
      S_RRD:   ddr_din = {32'd0, rx_rd1};
      default: ddr_din = 64'd0;
    endcase
  end

  assign last_beat = k == blen - 8'd1;
  assign w_end     = ddr_we && acc && last_beat;
  assign r_end     = ddr_dout_ready && last_beat;
  assign tx_done   = state == S_TXW && acc;  // one word
  assign rx_go     = state == S_RDW && r_end;

  always_ff @(posedge clk) begin
    if ((reset || rst_pend) && state == S_IDLE) begin
      // the start waits until the network is wanted
      rst_pend <= reset || !enable;
      state    <= reset ? S_IDLE : enable ? S_CLR : decl ? S_UNDCL : S_IDLE;
      k        <= 8'd0;
      k1       <= 8'd1;
      tx_wr    <= 32'd0;
      rx_rd    <= 32'd0;
      m_tx_rd  <= 32'd0;
      m_rx_wr  <= 32'd0;
      live     <= 1'b0;
      hb_req   <= 1'b0;
      poll_req <= 1'b0;
      poll_cnt <= '0;
      cfg_wr   <= 64'd0;
    end else begin
      if (reset) rst_pend <= 1'b1;
      if (poll_cnt == PCW'(POLL_CYCLES - 1)) begin
        poll_cnt <= '0;
        poll_req <= 1'b1;
      end else poll_cnt <= poll_cnt + PCW'(1);

      if ((ddr_we && acc) ||
          ((state == S_PWT || state == S_RLW || state == S_RDW) && ddr_dout_ready)) begin
        k  <= last_beat ? 8'd0 : k1;
        k1 <= last_beat ? 8'd1 : k1 + 8'd1;
      end

      unique case (state)
        S_CLR:   if (w_end) state <= S_EPOCH;
        S_EPOCH: if (w_end) begin
          epoch <= epoch + 8'd1;
          state <= S_IDLE;
        end
        S_DECL:  if (w_end) begin
          live   <= 1'b1;
          decl   <= 1'b1;
          hb_req <= 1'b0;
          cfg_wr <= cfg_word;
          state  <= S_IDLE;
        end
        S_UNDCL: if (w_end) begin
          live    <= 1'b0;
          decl    <= 1'b0;
          m_rx_wr <= rx_rd;
          state   <= S_IDLE;
        end
        S_IDLE:
          if (!enable && live)                         state <= S_UNDCL;
          else if (hb_due)                             state <= S_DECL;
          else if (live && cap_full && tx_space && idle_q) state <= S_TXD;
          else if (live && poll_req)                       state <= S_PRD;
          else if (live && rx_pend && rx_idle && idle_q)   state <= S_RLR;
        S_TXD:   if (w_end) state <= S_TXL;
        S_TXL:   if (w_end) state <= S_TXW;
        S_TXW:   if (tx_done) begin
          tx_wr <= tx_wr1;
          state <= S_IDLE;
        end
        S_PRD:   if (acc) state <= S_PWT;
        S_PWT:   if (ddr_dout_ready) begin
          unique case (k[2:0])
            3'd0: m_tx_rd <= ddr_dout[31:0];
            3'd1: m_rx_wr <= ddr_dout[31:0];
            // Main purges a stale magic at its start: declare again
            3'd4: if (ddr_dout != cfg_wr) hb_req <= 1'b1;
            3'd5: begin
              if (ddr_dout != MAGIC) hb_req <= 1'b1;
              poll_req <= 1'b0;
              state    <= S_IDLE;
            end
            default: ;
          endcase
        end
        S_RLR:   if (acc) state <= S_RLW;
        S_RLW:   if (ddr_dout_ready) begin
          rx_len <= dlen[10:0];
          rx_n   <= dlen[10:3] + {7'd0, dlen[2:0] != 3'd0};
          state  <= dlen_ok ? S_RDR : S_RRD;
        end
        S_RDR:   if (acc) state <= S_RDW;
        S_RDW:   if (r_end) state <= S_RRD;
        S_RRD:   if (w_end) begin
          rx_rd <= rx_rd1;
          state <= S_IDLE;
        end
        default: state <= S_IDLE;
      endcase
    end
  end

endmodule

`default_nettype wire
