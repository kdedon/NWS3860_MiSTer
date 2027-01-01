// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/mem/r3000_sdram.sv.
// R3000 bus port to main memory on the MiSTer SDRAM, through the vendored
// 16-bit controller (sdram) in the same clock domain.
//
// Reads: the controller's mode register sets a 4-halfword burst, and its
// dout follows the chips on the clocks after ready rises. One controller
// read therefore returns the word asked for and, when that word is even,
// the next one too. A bus_burst of N words is about N/2 controller reads,
// one ack per word, bus_last on the final one.
//
//   c_rd     ~~~\_____________________ ~~~\___  next access after HOLD_RD
//   c_ready  ~~~~~\_______/~~~~~~~~~~~~~~~~~\__
//   c_dout   ------------ h0 h1 h2 h3 ---------
//   bus_ack  ____________________/~\___/~\____  {h1,h0}, then {h3,h2}
//
// Writes are one word (bus_burst ignored): two controller writes, low half
// first, a half with no byte enabled skipped. bus_paddr, bus_we and
// bus_burst are held until the first ack, bus_be and bus_wdata until a
// write's ack.
//
// The controller reopens a bank before tRP after a read (its auto-precharge
// follows the 4-word burst) and before tRFC after a refresh of chip 1, so
// the next access is held back HOLD_RD / HOLD_REF clocks; HOLD_WR lets a
// write finish so that a refresh request finds the controller idle. A
// refresh is due every REFRESH_CYCLES clocks and requested (a toggle)
// between controller accesses, also inside a burst. Nothing starts before
// the power-up sequence has ended.
`default_nettype none

module r3000_sdram #(
  parameter int unsigned REFRESH_CYCLES = 700,   // 7.0 us at 100 MHz
  parameter int unsigned INIT_CYCLES    = 12116, // controller power-up is 12100
  parameter int unsigned HOLD_RD        = 2,
  parameter int unsigned HOLD_WR        = 3,
  parameter int unsigned HOLD_REF       = 9
) (
  input  logic        clk,
  input  logic        rst_n,
  output logic        ready,
  input  logic        bus_req,     // held until the last ack
  input  logic        bus_we,
  input  logic [26:2] bus_paddr,
  input  logic [3:0]  bus_be,
  input  logic [31:0] bus_wdata,
  input  logic [5:0]  bus_burst,   // words; 0 counts as 1
  output logic        bus_ack,     // one clock per word; data valid with it
  output logic        bus_last,
  output logic [31:0] bus_rdata,
  output logic        sdram_clk,
  output logic        sdram_cke,
  output logic [12:0] sdram_a,
  output logic [1:0]  sdram_ba,
  inout  wire  [15:0] sdram_dq,
  output logic        sdram_dqml,
  output logic        sdram_dqmh,
  output logic        sdram_ncs,
  output logic        sdram_nras,
  output logic        sdram_ncas,
  output logic        sdram_nwe
);

  localparam int unsigned RW = $clog2(REFRESH_CYCLES);
  localparam int unsigned IW = $clog2(INIT_CYCLES + 1);

  // busy: request in progress. pend: an access waits to be issued; lock:
  // offered to the controller; acc: accepted, waiting for ready.
  logic          busy, pend, lock, acc, we_q, half;
  logic [26:2]   wa;
  logic [5:0]    left;
  logic          c_req, c_ready, c_ready_q;
  logic [15:0]   c_dout, h_q;
  logic          ack_q, last_q;
  logic [31:0]   rdata_q;
  logic          cap, cap_two, cap_fin, cap_ack, cap_end;
  logic [1:0]    beat;
  logic          ref_t, ref_due, ref_go;
  logic [3:0]    hold;
  logic [RW-1:0] ref_cnt;
  logic [IW-1:0] init_cnt;
  logic          init_ok;
  logic          start, rise, fall, two, wr_last, skip_lo, skip_hi;
  logic [5:0]    n_words;

  assign skip_lo = bus_be[1:0] == 2'b00;
  assign skip_hi = bus_be[3:2] == 2'b00;
  assign start   = init_ok && bus_req && !busy && !ack_q;
  assign c_req   = pend && hold == 4'd0 && (lock || !ref_due);
  assign fall    = lock && c_ready_q && !c_ready;
  assign rise    = acc && c_ready && !c_ready_q;
  assign ref_go  = ref_due && !lock && !acc && hold == 4'd0;
  assign two     = !wa[2] && left > 6'd1;
  assign n_words = two ? 6'd2 : 6'd1;
  assign wr_last = half || skip_hi;
  // a captured word is acked at beat 1, and at beat 3 when the read gave two
  assign cap_ack = cap && (beat == 2'd1 || (beat == 2'd3 && cap_two));
  assign cap_end = cap && (beat == 2'd3 || !cap_two);

  always_ff @(posedge clk) begin
    if (!rst_n)            hold <= 4'd0;
    else if (ref_go)       hold <= 4'(HOLD_REF);
    else if (rise)         hold <= we_q ? 4'(HOLD_WR) : 4'(HOLD_RD);
    else if (hold != 4'd0) hold <= hold - 4'd1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      busy      <= 1'b0;
      pend      <= 1'b0;
      lock      <= 1'b0;
      acc       <= 1'b0;
      c_ready_q <= 1'b0;
    end else begin
      c_ready_q <= c_ready;
      if (c_req) lock <= 1'b1;
      if (start) begin
        busy <= 1'b1;
        pend <= 1'b1;
        we_q <= bus_we;
        wa   <= bus_paddr;
        left <= (bus_burst == 6'd0 || bus_we) ? 6'd1 : bus_burst;
        half <= bus_we && skip_lo;
      end else if (fall) begin
        pend <= 1'b0;
        lock <= 1'b0;
        acc  <= 1'b1;
      end else if (rise) begin
        acc <= 1'b0;
        if (we_q) begin
          if (wr_last) busy <= 1'b0;
          else begin
            half <= 1'b1;
            pend <= 1'b1;
          end
        end else if (left != n_words) begin
          left <= left - n_words;
          wa   <= wa + 25'(n_words);
          pend <= 1'b1;
        end
      end else if (cap_ack && cap_end && cap_fin) begin
        busy <= 1'b0;
      end
    end
  end

  // read data: h0 at the rise, h1..h3 on the next clocks
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      cap   <= 1'b0;
      ack_q <= 1'b0;
    end else begin
      ack_q <= (rise && we_q && wr_last) || cap_ack;
      if (rise && !we_q) begin
        cap     <= 1'b1;
        beat    <= 2'd1;
        cap_two <= two;
        cap_fin <= left == n_words;
      end else if (cap) begin
        beat <= beat + 2'd1;
        if (cap_ack && cap_end) cap <= 1'b0;
      end
    end
  end

  always_ff @(posedge clk) begin
    if ((rise && !we_q) || (cap && beat == 2'd2)) h_q <= c_dout;
    if (cap_ack) rdata_q <= {c_dout, h_q};
    last_q <= we_q || (cap_fin && cap_end);
  end

  assign bus_ack   = ack_q;
  assign bus_last  = last_q;
  assign bus_rdata = rdata_q;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ref_cnt <= '0;                     // first refresh right after power-up
      ref_due <= 1'b0;
      ref_t   <= 1'b0;
    end else if (init_ok) begin
      ref_cnt <= (ref_cnt == '0) ? RW'(REFRESH_CYCLES - 1) : ref_cnt - RW'(1);
      if (ref_go) begin
        ref_due <= 1'b0;
        ref_t   <= ~ref_t;
      end else if (ref_cnt == '0) ref_due <= 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      init_cnt <= '0;
      init_ok  <= 1'b0;
    end else if (init_cnt != IW'(INIT_CYCLES)) begin
      init_cnt <= init_cnt + IW'(1);
    end else if (c_ready) begin
      init_ok  <= 1'b1;
    end
  end

  assign ready = init_ok;

  logic c_cprd, c_cpbusy, unused;
  assign unused = ^{c_cprd, c_cpbusy};

  sdram u_ctrl (
    .init       (!rst_n),
    .clk        (clk),
    .SDRAM_DQ   (sdram_dq),
    .SDRAM_A    (sdram_a),
    .SDRAM_DQML (sdram_dqml),
    .SDRAM_DQMH (sdram_dqmh),
    .SDRAM_BA   (sdram_ba),
    .SDRAM_nCS  (sdram_ncs),
    .SDRAM_nWE  (sdram_nwe),
    .SDRAM_nRAS (sdram_nras),
    .SDRAM_nCAS (sdram_ncas),
    .SDRAM_CKE  (sdram_cke),
    .SDRAM_CLK  (sdram_clk),
    .SDRAM_EN   (1'b1),
    .sel        (1'b1),
    .addr       ({wa, half}),
    .dout       (c_dout),
    .din        (half ? bus_wdata[31:16] : bus_wdata[15:0]),
    .wr         (c_req && we_q),
    .bs         (half ? bus_be[3:2] : bus_be[1:0]),
    .rd         (c_req && !we_q),
    .ready      (c_ready),
    .refresh    (ref_t),
    .cpsel      (1'b0),
    .cpaddr     (26'h0),
    .cpdin      (16'h0000),
    .cprd       (c_cprd),
    .cpreq      (1'b0),
    .cpbusy     (c_cpbusy)
  );

endmodule
