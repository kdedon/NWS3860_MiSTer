// The board behind its slot adapter, for the C++ bench.
`default_nettype none
module tb_fb (
  input  wire          clk, clk_pix, pix_en, rst_n,
  input  wire  [1:0]   rot,
  input  wire          vesa,
  output logic [1:0]   rot_on,
  input  wire          ext,         // vsync and line from the raster in core clocks
  input  wire          xhold,       // that raster stops at the end of its vsync
  output logic         x_at,
  input  wire          park,        // the own raster stops at the end of its vsync
  output logic         parked,
  output logic         own_vs,
  output logic         copy,        // the copy behind the scaler on
  output logic         vs_edge,     // the board takes a vsync
  output logic         band_busy,   // a band of the turned picture coming in
  output logic [33:0]  p_pos,       // the raster: hc, vc, the line asked for
  output logic [31:0]  p_sr,        // the shift register
  input  wire          s_sel, s_we,
  input  wire  [23:2]  s_addr,
  input  wire  [3:0]   s_be,
  input  wire  [31:0]  s_wdata,
  output logic         s_ack, s_berr,
  output logic [31:0]  s_rdata,
  output logic         irq,
  output logic         fs_req,
  output logic [26:2]  fs_addr,
  output logic [3:0]   fs_burst,
  input  wire          fs_ack,
  output logic         fg_req, fg_we,
  output logic [26:2]  fg_addr,
  output logic [3:0]   fg_be,
  output logic [31:0]  fg_wdata,
  output logic [3:0]   fg_burst,
  input  wire          fg_ack,
  input  wire          mem_last,
  input  wire  [31:0]  mem_rdata,
  output logic         ce_pix, vid_hs, vid_vs, vid_de,
  output logic [7:0]   vid_r, vid_g, vid_b
);
  logic        sel, we, ack;
  logic [19:0] addr;
  logic [1:0]  be;
  logic [15:0] wd, rd;
  // its own raster or one in core clocks; the copy is only reported
  logic        ext_vs, fs_hold = 1'b0;
  logic [9:0]  ext_line, tap_line;
  logic [4:0]  tap_x;
  logic        tap_we;
  logic [31:0] tap_data;
  logic [1:0]  dim;
  news_vtiming u_vt (.clk, .on(1'b1), .mono(1'b1), .hold(xhold), .line(ext_line), .vs(ext_vs), .at(x_at));

  news_nwb512_slot u_slot (.*);
  news_nwb512      dut    (.*);
  assign vs_edge   = dut.vs_in && !dut.vs_q;
  assign band_busy = dut.u_rot.f_busy;
  assign p_pos     = {dut.hc, dut.vc, dut.rd_gray};
  assign p_sr      = dut.pix_sr;

  // Device port: one ack per access, then sel low for a clock.
  logic sel_q, ack_q;
  always_ff @(posedge clk) {sel_q, ack_q} <= {sel, ack};
  always_ff @(posedge clk) if (rst_n) begin
    if (ack && !sel)           $fatal(1, "ack without sel");
    if (ack && ack_q)          $fatal(1, "ack for two clocks");
    if (ack_q && sel && sel_q) $fatal(1, "sel held after ack");
  end
endmodule

// Longword slot accesses to 16-bit ones: answers at F00000-FFFFFF of the slot
// space, a bus error elsewhere.
module news_nwb512_slot (
  input  logic         clk,
  input  logic         rst_n,

  input  logic         s_sel,
  input  logic         s_we,
  input  logic [23:2]  s_addr,
  input  logic [3:0]   s_be,
  input  logic [31:0]  s_wdata,
  output logic         s_ack,
  output logic         s_berr,
  output logic [31:0]  s_rdata,

  output logic         sel,
  output logic         we,
  output logic [19:0]  addr,
  output logic [1:0]   be,
  output logic [15:0]  wd,
  input  logic [15:0]  rd,
  input  logic         ack
);

  // Justification: (reg-a) halves still to do, the half under way, the
  // registered request.
  logic [1:0] todo;
  logic       busy, low;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      {busy, sel, s_ack, s_berr} <= 4'b0000;
    end else begin
      s_ack  <= 1'b0;
      s_berr <= 1'b0;
      if (!busy) begin
        if (s_sel && !s_ack && !s_berr) begin
          if (s_addr[23:20] == 4'hF) busy   <= 1'b1;
          else                       s_berr <= 1'b1;
        end
      end else if (sel) begin
        sel <= !ack;
      end else if (todo == 2'b00) begin
        busy  <= 1'b0;
        s_ack <= 1'b1;
      end else begin
        sel <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!busy)    todo <= {|s_be[3:2], |s_be[1:0]};
    else if (!sel) todo <= todo[1] ? {1'b0, todo[0]} : 2'b00;
  end

  always_ff @(posedge clk) begin
    if (busy && !sel) begin
      low  <= !todo[1];
      we   <= s_we;
      addr <= {s_addr[19:2], !todo[1], 1'b0};
      be   <= todo[1] ? s_be[3:2] : s_be[1:0];
      wd   <= todo[1] ? s_wdata[31:16] : s_wdata[15:0];
    end
  end

  always_ff @(posedge clk) begin
    if (sel && ack) begin
      if (low) s_rdata[15:0]  <= rd;
      else     s_rdata[31:16] <= rd;
    end
  end

endmodule
`default_nettype wire
