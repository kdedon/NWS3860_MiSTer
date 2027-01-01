// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/kmin/kmin_scc.sv, differs from 181dfb2 (MANIFEST).
// Z85C30 SCC: the chip's bus side around two Z8030/Z8530 serial channels
// (z8030_scc_channel). sel is held, with ch, dat, we and wd, until rdy:
//   ch    1 = channel A, 0 = channel B
//   dat   0 = control (the register selected by the pointer), 1 = data
// A control write with the pointer at 0 is WR0: its low bits (plus 8 with
// Point High) select the register for the next control access, which then
// returns the pointer to 0. Data reads pop the receive FIFO (RR8), data
// writes load the transmit buffer (WR8).
//
// The chip steps on ce, every second clock. An access is taken into c_*
// on the ce clock that takes a PCLK rise, reaches the channels with that
// rise on the next ce clock, and rd and rdy follow one clock later. /DS
// falls with the access and rises on the ce clock after it. A write lands
// in its channel four PCLK rises later (WR8 five). After any access the
// next is taken at the eighth PCLK rise, so /DS falls at least 7 PCLK
// after it rose (TrC), and none while a WR9 reset is held. WR2 and WR9
// act where they land. pclk_rise and the receive clock edges seen between
// two ce clocks are taken on the second; the pins are sampled on ce
// clocks. The c_* registers and the channels load only on ce clocks, and
// the channels read only them, so paths among them have two clocks.
//
// Read images (WR15 D2 clear): RR4-7 = RR0-3, RR9 = RR13, RR11 = RR15,
// RR14 = RR10. RR2 is the vector, through channel B modified by the highest
// pending interrupt (status in V3:V1, or V6:V4 with Status High); RR3 (the
// pending bits) exists in channel A only. WR2 and WR9 are the chip's;
// WR9 D7:D6 reset B (01), A (10) or the chip (11).
//
// dsel is a second access, the IOASIC's SCC DMA, to channel B only, held
// with dwe, ddat and dwd until drdy: ddat 0 reads RR0, 1 reads RR8 or
// writes WR8. It is taken only while sel is low (the CPU first) and leaves
// the register pointers alone.
//
// There is no interrupt acknowledge cycle on this board: IEI is high, no
// IUS bit is ever set, and irq is Master Interrupt Enable and any request.
// hw_reset is the /RD and /WR coincidence (held by the board): a hardware
// reset while high.
`default_nettype none

module kmin_scc #(
  // the channels without their synchronous modes, DPLL and CRCs; Ultrix
  // and the ROM use asynchronous mode on the BRG only
  parameter bit ASYNC_ONLY = 1'b1
) (
  input  logic       clk,
  input  logic       hw_reset,
  input  logic       pclk_rise,
  input  logic       sel,
  input  logic       we,
  input  logic       ch,
  input  logic       dat,
  input  logic [7:0] wd,
  output logic       rdy,          // the access is done; rd valid
  output logic [7:0] rd,
  output logic       irq,
  output logic [7:0] dbg_int,      // A, B: Rx IP, special, Tx IP, Ext IP

  input  logic       dsel,
  input  logic       dwe,
  input  logic       ddat,
  input  logic [7:0] dwd,
  output logic       drdy,

  input  logic [1:0] rxd,          // [1] = A, [0] = B, as ch
  input  logic [1:0] cts_n,
  input  logic [1:0] dcd_n,
  input  logic [1:0] rxc_rise,
  input  logic [1:0] rxc_fall,
  output logic [1:0] txd,
  output logic [1:0] rts_n,
  output logic [1:0] dtr_n
);

  // Justification: (reg-a) ce: the chip's clock enable; pend: PCLK and
  // receive clock edges waiting for it; rdy: the access done.
  logic       ce, rdy_q;
  logic [4:0] pend;
  always_ff @(posedge clk) begin   // every clock
    ce    <= !ce;
    pend  <= ce ? 5'd0 : pend | {pclk_rise, rxc_rise, rxc_fall};
    rdy_q <= ce && c_go;
  end
  assign rdy  = rdy_q && !c_src;
  assign drdy = rdy_q && c_src;

  // Justification: (reg-a) the register pointer of each channel, the
  // interrupt vector and WR9 D5:D0; (reg-d) the access as the channels see
  // it, the pins and edges for this ce clock, and the read result.
  logic [3:0] c_ptr [2];
  logic [7:0] c_vec;
  logic [5:0] c_wr9;
  logic       c_go, c_we, c_ch, c_dat, c_hw, c_pclk, c_src, c_dsr;
  // Justification: (reg-a) PCLK rises until the next access may be taken;
  // PCLK rises a WR9 reset of each channel still holds,
  // and whether it is the hardware flavour.
  logic [2:0] c_rec;
  logic [2:0] c_hold [2];
  logic [1:0] c_hold_hw;
  logic [3:0] c_reg, c_rd_reg;
  logic [7:0] c_wd, c_rdata;
  logic [1:0] c_rxd, c_cts_n, c_dcd_n, c_rxc_rise, c_rxc_fall;

  // the register this access reaches
  logic [3:0] reg_n;
  assign reg_n = dat ? 4'd8 : c_ptr[ch];

  logic [3:0] rd_reg;
  always_comb begin
    case (reg_n)
      4'd4, 4'd5, 4'd6, 4'd7: rd_reg = {2'b00, reg_n[1:0]};
      4'd9:    rd_reg = 4'd13;
      4'd11:   rd_reg = 4'd15;
      4'd14:   rd_reg = 4'd10;
      default: rd_reg = reg_n;
    endcase
  end

  // taken with a PCLK rise, not again until rdy has been seen
  logic pclk_now, free, take, dtake;
  assign pclk_now = pclk_rise || pend[4];
  assign free  = pclk_now && !c_go && !rdy_q && c_rec == 3'd0 && c_hold[0] == 3'd0 && c_hold[1] == 3'd0;
  assign take  = sel && free;
  assign dtake = dsel && !sel && free;

  always_ff @(posedge clk) if (ce) begin
    c_go   <= take || dtake;
    if (take || dtake) c_src <= !take;
    c_we   <= take ? we : dwe;
    c_ch   <= take ? ch : 1'b0;
    c_dat  <= take ? dat : ddat;
    c_reg  <= take ? reg_n : {ddat, 3'd0};
    c_rd_reg <= take ? rd_reg : {ddat, 3'd0};
    c_wd   <= take ? wd : dwd;
    c_hw   <= hw_reset;
    c_pclk <= pclk_now;
    c_dsr  <= c_go;
    if (c_hw)                          c_rec <= 3'd0;
    else if (c_go)                     c_rec <= 3'd7;
    else if (c_pclk && c_rec != 3'd0)  c_rec <= c_rec - 3'd1;
    c_rxc_rise <= rxc_rise | pend[3:2];
    c_rxc_fall <= rxc_fall | pend[1:0];
    c_rxd   <= rxd;
    c_cts_n <= cts_n;
    c_dcd_n <= dcd_n;
  end

  logic       wr_a, wr_b, rd_a, rd_b;
  assign wr_a     = c_go && c_we && c_ch;
  assign wr_b     = c_go && c_we && !c_ch;
  assign rd_a     = c_go && !c_we && c_ch;
  assign rd_b     = c_go && !c_we && !c_ch;

  // WR2 and WR9 where they land; channel B's last if both land at one rise
  logic [1:0] ch_land;
  logic [3:0] ch_land_reg [2];
  logic [7:0] ch_land_dat [2];
  logic       wr2_land, wr9_land;
  logic [7:0] wr2_dat, wr9_dat;
  always_comb begin
    wr2_land = 1'b0; wr9_land = 1'b0; wr2_dat = 8'h00; wr9_dat = 8'h00;
    for (int c = 1; c >= 0; c--)
      if (ch_land[c]) begin
        if (ch_land_reg[c] == 4'd2) begin wr2_land = 1'b1; wr2_dat = ch_land_dat[c]; end
        if (ch_land_reg[c] == 4'd9) begin wr9_land = 1'b1; wr9_dat = ch_land_dat[c]; end
      end
  end

  // WR9 D7:D6: 10 resets A, 01 B, 11 the chip; the reset holds through
  // four more PCLK rises.
  logic       wr9_hw;
  logic [1:0] rst_cmd, ch_reset, ch_reset_hw;
  assign wr9_hw  = wr9_land && wr9_dat[7:6] == 2'b11;
  assign rst_cmd = {wr9_land && wr9_dat[7], wr9_land && wr9_dat[6]};
  always_comb
    for (int c = 0; c < 2; c++) begin
      ch_reset[c]    = c_hw || rst_cmd[c] || c_hold[c] != 3'd0;
      ch_reset_hw[c] = c_hw || wr9_hw || (c_hold[c] != 3'd0 && c_hold_hw[c]);
    end

  // the chip's registers: the pointer on the clock the channels take the
  // access, WR2 and WR9 where they land
  always_ff @(posedge clk) if (ce) begin
    if (c_hw) begin
      c_ptr[0] <= 4'd0;
      c_ptr[1] <= 4'd0;
      c_wr9    <= c_wr9 & 6'h03;
    end else begin
      if (c_go && !c_dat && !c_src) c_ptr[c_ch] <= (c_we && c_ptr[c_ch] == 4'd0) ? {c_wd[5:3] == 3'd1, c_wd[2:0]} : 4'd0;
      if (wr2_land) c_vec <= wr2_dat;
      if (wr9_land) c_wr9 <= wr9_dat[5:0];
    end
    for (int c = 0; c < 2; c++)
      if (c_hw) begin
        c_hold[c] <= 3'd0; c_hold_hw[c] <= 1'b0;
      end else if (rst_cmd[c]) begin
        c_hold[c] <= 3'd4; c_hold_hw[c] <= wr9_hw;
      end else if (c_pclk && c_hold[c] != 3'd0)
        c_hold[c] <= c_hold[c] - 3'd1;
  end

  logic [7:0] ch_rd [2];
  logic [2:0] ch_rr3 [2];
  logic [3:0] ch_int [2];
  logic [1:0] ch_trxc, ch_trxc_drive, ch_sync_drive, ch_sync_low, ch_spec;
  logic [1:0] ch_req_tx, ch_req_rx, ch_tbe, ch_rx_any;
  logic [2:0] ch_wreq [2];

  z8030_scc_channel #(.ASYNC_ONLY(ASYNC_ONLY)) u_cha (
    .clk, .ce, .pclk_rise(c_pclk), .ds_rise(c_dsr), .ds_up(1'b0), .ds_fall(c_go),   // /DS rises after the access
    .rxd(c_rxd[1]), .cts_n(c_cts_n[1]), .dcd_n(c_dcd_n[1]),
    .trxc_rise(1'b0), .trxc_fall(1'b0), .rxc_rise(c_rxc_rise[1]), .rxc_fall(c_rxc_fall[1]),
    .sync_in(1'b1),
    .txd(txd[1]), .trxc_out_level(ch_trxc[1]),
    .wr_en(wr_a), .rd_en(rd_a), .wr_reg(c_reg), .rd_reg(c_rd_reg), .wr_data(c_wd),
    .reset_ch(ch_reset[1]), .reset_hw(ch_reset_hw[1]),
    .rd_data(ch_rd[1]), .ip_cond(ch_rr3[1]), .rx_spec(ch_spec[1]),
    .rts_n(rts_n[1]), .dtr_n(dtr_n[1]), .trxc_drive(ch_trxc_drive[1]),
    .sync_drive_o(ch_sync_drive[1]), .sync_low_o(ch_sync_low[1]),
    .wreq_mode(ch_wreq[1]), .req_tx(ch_req_tx[1]), .req_rx(ch_req_rx[1]),
    .tbe(ch_tbe[1]), .rx_any(ch_rx_any[1]),
    .land_en(ch_land[1]), .land_reg(ch_land_reg[1]), .land_dat(ch_land_dat[1])
  );
  assign ch_int[1] = {ch_rr3[1][2], ch_spec[1], ch_rr3[1][1:0]};

  z8030_scc_channel #(.ASYNC_ONLY(ASYNC_ONLY)) u_chb (
    .clk, .ce, .pclk_rise(c_pclk), .ds_rise(c_dsr), .ds_up(1'b0), .ds_fall(c_go),   // /DS rises after the access
    .rxd(c_rxd[0]), .cts_n(c_cts_n[0]), .dcd_n(c_dcd_n[0]),
    .trxc_rise(1'b0), .trxc_fall(1'b0), .rxc_rise(c_rxc_rise[0]), .rxc_fall(c_rxc_fall[0]),
    .sync_in(1'b1),
    .txd(txd[0]), .trxc_out_level(ch_trxc[0]),
    .wr_en(wr_b), .rd_en(rd_b), .wr_reg(c_reg), .rd_reg(c_rd_reg), .wr_data(c_wd),
    .reset_ch(ch_reset[0]), .reset_hw(ch_reset_hw[0]),
    .rd_data(ch_rd[0]), .ip_cond(ch_rr3[0]), .rx_spec(ch_spec[0]),
    .rts_n(rts_n[0]), .dtr_n(dtr_n[0]), .trxc_drive(ch_trxc_drive[0]),
    .sync_drive_o(ch_sync_drive[0]), .sync_low_o(ch_sync_low[0]),
    .wreq_mode(ch_wreq[0]), .req_tx(ch_req_tx[0]), .req_rx(ch_req_rx[0]),
    .tbe(ch_tbe[0]), .rx_any(ch_rx_any[0]),
    .land_en(ch_land[0]), .land_reg(ch_land_reg[0]), .land_dat(ch_land_dat[0])
  );
  assign ch_int[0] = {ch_rr3[0][2], ch_spec[0], ch_rr3[0][1:0]};

  // Requests by priority, highest first: A Rx, A Tx, A Ext, B Rx, B Tx, B Ext.
  logic [5:0] lvl_req;
  assign lvl_req = {ch_int[1][3], ch_int[1][1], ch_int[1][0],
                    ch_int[0][3], ch_int[0][1], ch_int[0][0]};

  // Vector status: A Rx 11x, A Tx 100, A Ext 101, B Rx 01x, B Tx 000,
  // B Ext 001 (x = special condition), 011 with none pending.
  logic [2:0] src;
  always_comb begin
    if (lvl_req[5])      src = {2'b11, ch_int[1][2]};
    else if (lvl_req[4]) src = 3'b100;
    else if (lvl_req[3]) src = 3'b101;
    else if (lvl_req[2]) src = {2'b01, ch_int[0][2]};
    else if (lvl_req[1]) src = 3'b000;
    else if (lvl_req[0]) src = 3'b001;
    else                 src = 3'b011;
  end

  logic [7:0] rr2b;
  assign rr2b = c_wr9[4] ? {c_vec[7], src[0], src[1], src[2], c_vec[3:0]}
                         : {c_vec[7:4], src, c_vec[0]};

  // read on the clock the channels take the access (RR8 pops then)
  logic [7:0] rd_now;
  always_comb begin
    case (c_rd_reg)
      4'd2:    rd_now = c_ch ? c_vec : rr2b;
      4'd3:    rd_now = c_ch ? {2'b00, ch_rr3[1], ch_rr3[0]} : 8'h00;
      default: rd_now = ch_rd[c_ch];
    endcase
  end

  always_ff @(posedge clk) if (ce) begin
    if (c_go) c_rdata <= rd_now;
  end
  assign rd = c_rdata;

  assign irq = c_wr9[3] && lvl_req != 6'd0;
  assign dbg_int = {ch_int[1], ch_int[0]};

  logic unused;
  assign unused = ^{ch_trxc, ch_trxc_drive, ch_sync_drive, ch_sync_low, c_wr9[5], c_wr9[2:0],
                    ch_req_tx, ch_req_rx, ch_tbe, ch_rx_any, ch_wreq[0], ch_wreq[1]};

endmodule
