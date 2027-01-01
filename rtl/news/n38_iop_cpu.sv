// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// IOP processor of the NWS-3800 series: an MC68030 on the board's IOP bus.
//
// The processor steps on ce, every fifth clock of 100 MHz, or every fourth
// with fast, and its falling-edge registers step on ce_f, two clocks after
// ce. So ce_f is at least two clocks before the next ce. hold stops ce
// (ce_f still follows the last one): the processor stops between two of its
// clocks, and a bus cycle under way runs to its answer.
//
// i_req and everything that qualifies it hold until a one-clock i_ack,
// i_berr or i_avec. i_be[3] is D31-D24, the byte at A1:A0 = 0. On a read
// i_be shows the operand bytes only; memory must return the whole longword,
// because the caches keep all of it. An interrupt acknowledge is a read with
// i_fc = 7 and the level on A3-A1: i_addr[3:2], and A1 as i_be[0] (1) or
// i_be[2] (0). Its vector is taken from i_rdata[7:0].
//
// The other CPU space cycles (breakpoint, coprocessor) end here in a bus
// error, as on a board with nothing there.
`default_nettype none

module n38_iop_cpu (
  input  logic        clk,
  input  logic        rst_n,        // low for at least 64 clocks
  input  logic        fast,         // 25 MHz, else 20
  input  logic        hold,

  output logic        i_req,
  output logic        i_we,
  output logic [31:2] i_addr,
  output logic [3:0]  i_be,
  output logic [31:0] i_wdata,
  output logic [2:0]  i_fc,
  output logic        i_rmw,        // part of a locked sequence
  input  wire         i_ack,
  input  wire  [31:0] i_rdata,
  input  wire         i_berr,
  input  wire         i_avec,       // ends an interrupt acknowledge

  input  wire  [2:0]  i_ipl,        // active high, 0 none; any clk phase
  output logic        i_reset_out,  // RESET instruction, 512 ce long

  output logic        o_ce,
  output logic        o_halted,     // double bus fault
  output logic [31:0] o_pc
);

  // ---- enables -----------------------------------------------------------
  // Justification: (reg-a) cnt: clocks to the next ce.
  logic [2:0] cnt = 3'd0;
  logic       ce = 1'b0, ce_q = 1'b0, ce_f = 1'b0;
  logic       step;

  assign step = cnt == 3'd0;

  // No reset, so that the processor steps while it is in reset.
  always_ff @(posedge clk) begin
    cnt  <= !step ? cnt - 3'd1 : fast ? 3'd3 : 3'd4;
    ce   <= step && !hold;
    ce_q <= ce;
    ce_f <= ce_q;
  end

  assign o_ce = ce;

  // ---- processor ---------------------------------------------------------
  logic [31:0] a, d_o;
  logic [2:0]  fc;
  logic [1:0]  siz;
  logic        rw, rmc_n, as_n, reset_drive;
  logic        done, fail, avec;
  logic [31:0] din;

  ap030_top #(.USE_CE(1)) u_cpu (
    .clk, .ce, .ce_f,
    .a, .fc, .siz, .rw, .rmc_n, .as_n, .d_o, .d_i(din),
    .ds_n(), .dben_n(), .ecs_n(), .ocs_n(), .ciout_n(), .cbreq_n(),
    .bus_oe(), .d_oe(),
    .dsack0_n(~done), .dsack1_n(~done), .sterm_n(1'b1),
    .berr_n(~fail), .halt_n(1'b1), .avec_n(~avec),
    .ciin_n(1'b1), .cback_n(1'b1),
    .br_n(1'b1), .bg_n(), .bgack_n(1'b1),
    .ipl_n(~i_ipl), .ipend_n(),
    .reset_n_i(rst_n), .reset_n_oe(reset_drive),
    .cdis_n(1'b1), .mmudis_n(1'b1), .refill_n(), .status_n(),
    .fast_req(), .fast_addr(), .fast_fc(), .fast_rw(), .fast_ci(),
    .fast_burst(), .fast_be(), .fast_wdata(),
    .fast_match(1'b0), .fast_ready(1'b0), .fast_valid(1'b0),
    .fast_last(1'b0), .fast_word(2'd0), .fast_rdata(32'd0),
    .dbg_pc(o_pc), .dbg_sr(), .dbg_state(), .dbg_inst(),
    .tm_pop(), .tm_md(), .tm_q(), .tm_qn(), .tm_scan(), .tm_flush(),
    .fetch_stop_v(1'b0), .fetch_stop(32'd0),
    .fetch_scan_v(1'b0), .fetch_scan_to(32'd0),
    .dbg_halted(o_halted), .dbg_vbr(), .dbg_cacr(), .dbg_cache_clear(),
    .snoop_we(1'b0), .snoop_addr(32'd0),
    .nmi_vec_nocache(1'b0), .fetch_lazy(1'b0)
  );

  // ---- bus ---------------------------------------------------------------
  // The terminations hold until AS negates, and data with them: the
  // processor samples both on ce_f.
  logic       busy;                 // this AS has been taken
  logic       start, local_end;
  logic [3:0] be;
  logic [2:0] last;                 // lane after the last operand byte

  always_comb begin
    last = {1'b0, a[1:0]} + (siz == 2'b00 ? 3'd4 : {1'b0, siz});
    for (int n = 0; n < 4; n++)
      be[3 - n] = (3'(n) >= {1'b0, a[1:0]}) && (3'(n) < last);
  end

  assign start     = !as_n && !busy;
  assign local_end = (fc == 3'd7) && (a[19:16] != 4'hF);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      busy  <= 1'b0;
      i_req <= 1'b0;
      done  <= 1'b0;
      fail  <= 1'b0;
      avec  <= 1'b0;
      i_reset_out <= 1'b0;
    end else begin
      i_reset_out <= reset_drive;
      if (as_n) begin
        busy <= 1'b0;
        done <= 1'b0;
        fail <= 1'b0;
        avec <= 1'b0;
      end else if (start) begin
        busy  <= 1'b1;
        i_req <= !local_end;
        fail  <= local_end;
      end
      if (i_req && (i_ack || i_berr || i_avec)) begin
        i_req <= 1'b0;
        done  <= i_ack && !i_berr;
        fail  <= i_berr;
        avec  <= i_avec && !i_ack && !i_berr;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (start) begin
      i_we    <= !rw;
      i_addr  <= a[31:2];
      i_be    <= be;
      i_wdata <= d_o;
      i_fc    <= fc;
      i_rmw   <= !rmc_n;
    end
    if (i_req && i_ack) din <= i_rdata;
  end

`ifndef SYNTHESIS
  logic [2:0] gap = 3'd7;
  always_ff @(posedge clk) begin
    gap <= ce ? 3'd1 : (gap == 3'd7 ? gap : gap + 3'd1);
    if (ce && gap < 3'd4) $error("n38_iop_cpu: ce less than four clocks apart");
  end
`endif

endmodule
`default_nettype wire
