// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Bt458: 256 colors of 24 bits out of one 8-bit pixel a clock. Blinking,
// the overlay and the test register are left out; a blank pixel is black.
//
// Host port, 8 bits: 0 address, 1 color RAM, 2 control, 3 overlay. A
// color is three accesses, red, green, blue; the address steps after blue.
// Control register 4 is the read mask. Read data follows the address by two
// clocks.
// Crossing: the color RAM has a clock on each side; the read mask is steady.
`default_nettype none

module news_ramdac (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        wr,          // one clock
  input  logic        rd,          // one clock, when rdata was taken
  input  logic [1:0]  a,
  input  logic [7:0]  wdata,
  output logic [7:0]  rdata,
  output logic        pal_wr,      // a color written: the clock it is
  output logic [7:0]  pal_a,
  output logic [23:0] pal_d,

  input  logic        clk_pix,     // to the output in LAT clocks
  input  logic [7:0]  pix,
  input  logic        hs,
  input  logic        vs,
  input  logic        de,
  output logic [7:0]  r,
  output logic [7:0]  g,
  output logic [7:0]  b,
  output logic        hs_o,
  output logic        vs_o,
  output logic        de_o
);

  localparam int LAT = 4;

  // ------------------------------------------------------------ host port
  // Justification: (reg-a) the address, the color component, red and green
  // until blue comes, the control registers that can be read back.
  logic [7:0]  addr, hold_r, hold_g, mask, cmd;
  logic [1:0]  comp;
  logic        ram_acc, pal_we;
  logic [23:0] q_host;

  assign ram_acc = (wr || rd) && a == 2'd1;
  assign pal_we  = wr && a == 2'd1 && comp == 2'd2;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      addr <= '0;
      comp <= '0;
    end else if (wr && a == 2'd0) begin
      addr <= wdata;
      comp <= '0;
    end else if (ram_acc) begin
      comp <= comp == 2'd2 ? 2'd0 : comp + 2'd1;
      if (comp == 2'd2) addr <= addr + 8'd1;
    end
  end

  always_ff @(posedge clk) begin
    if (wr && a == 2'd1 && comp == 2'd0) hold_r <= wdata;
    if (wr && a == 2'd1 && comp == 2'd1) hold_g <= wdata;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      mask <= 8'hFF;
      cmd  <= 8'h40;
    end else if (wr && a == 2'd2) begin
      if (addr == 8'd4) mask <= wdata;
      if (addr == 8'd6) cmd  <= wdata;
    end
  end

  (* ramstyle = "M10K, no_rw_check" *) logic [23:0] pal_host [256];
  always_ff @(posedge clk) if (pal_we) pal_host[addr] <= {hold_r, hold_g, wdata};
  always_ff @(posedge clk) q_host <= pal_host[addr];
  assign {pal_wr, pal_a, pal_d} = {pal_we, addr, hold_r, hold_g, wdata};

  always_comb begin
    unique case (a)
      2'd0:    rdata = addr;
      2'd1:    rdata = comp == 2'd0 ? q_host[23:16] : comp == 2'd1 ? q_host[15:8] : q_host[7:0];
      2'd2:    rdata = addr == 8'd4 ? mask : addr == 8'd6 ? cmd : 8'd0;
      default: rdata = 8'd0;
    endcase
  end

  // ------------------------------------------------------------ pixel side
  // Justification: (reg-b) the index after the mask, the RAM's output and
  // the color; (reg-d) sync and blanking beside them.
  logic [7:0]     mask_p, idx;
  logic [23:0]    q_pal, q_pal2;
  logic [LAT-1:0] d_hs, d_vs, d_de;

  genvar i;
  generate
    for (i = 0; i < 8; i++) begin : g_mask
      news_sync u (.clk(clk_pix), .d(mask[i]), .q(mask_p[i]));
    end
  endgenerate

  (* ramstyle = "M10K, no_rw_check" *) logic [23:0] pal_pix [256];
  always_ff @(posedge clk) if (pal_we) pal_pix[addr] <= {hold_r, hold_g, wdata};
  always_ff @(posedge clk_pix) q_pal <= pal_pix[idx];

  always_ff @(posedge clk_pix) begin
    idx       <= pix & mask_p;
    q_pal2    <= q_pal;
    {r, g, b} <= d_de[LAT-2] ? q_pal2 : 24'd0;
    d_hs      <= {d_hs[LAT-2:0], hs};
    d_vs      <= {d_vs[LAT-2:0], vs};
    d_de      <= {d_de[LAT-2:0], de};
  end
  assign {hs_o, vs_o, de_o} = {d_hs[LAT-1], d_vs[LAT-1], d_de[LAT-1]};

endmodule

`default_nettype wire
