// The color boards as n38_core has them with both fitted: news_nwb225 with
// the NWB-251, its DDR3 addresses through news_cmap, its palette writes
// through news_fbpal side by side. Ports as news_nwb225's, and l_addr, the
// address before news_cmap, and sc_*, the scaler's palette.
`default_nettype none

module tb_three (
  input  logic         clk, clk_pix, por_n, rst_n, qpdm, both, alt, on, ext, ext_vs, park,
  output logic         parked, own_vs,
  input  logic         sel, we,
  input  logic [20:0]  addr,
  input  logic [1:0]   be,
  input  logic [15:0]  wd,
  output logic [15:0]  rd,
  output logic         ack, nak, irq,
  output logic         fg_req,
  output logic [26:2]  fg_addr,
  input  logic         fg_ack,
  input  logic [31:0]  mem_rdata,
  input  logic         ddr_busy, ddr_dout_ready,
  input  logic [63:0]  ddr_dout,
  output logic         ddr_rd, ddr_we,
  output logic [28:0]  ddr_addr, l_addr,
  output logic [7:0]   ddr_burst,
  output logic [63:0]  ddr_din,
  output logic [7:0]   ddr_be,
  output logic         under, pal_wr, pal_b,
  output logic [7:0]   pal_a,
  output logic [23:0]  pal_d,
  output logic         vid_hs, vid_vs, vid_de,
  output logic [7:0]   vid_r, vid_g, vid_b,
  input  logic         sc_on,
  output logic         sc_wr,
  output logic [8:0]   sc_a,
  output logic [23:0]  sc_d
);
  news_nwb225 u_fbc (
    .clk, .clk_pix, .por_n, .rst_n, .qpdm, .both, .alt, .on, .ext, .ext_vs, .park, .parked, .own_vs,
    .sel, .we, .addr, .be, .wd, .rd, .ack, .nak, .irq, .fg_req, .fg_addr, .fg_ack, .mem_rdata,
    .ddr_busy, .ddr_dout_ready, .ddr_dout, .ddr_rd, .ddr_we, .ddr_addr(l_addr), .ddr_burst, .ddr_din, .ddr_be,
    .under, .pal_wr, .pal_b, .pal_a, .pal_d, .vid_hs, .vid_vs, .vid_de, .vid_r, .vid_g, .vid_b
  );
  news_cmap u_cmap (.inter(both), .a(l_addr), .p(ddr_addr));
  news_fbpal u_pal (
    .clk, .rst_n(por_n), .mono(1'b0), .color(sc_on), .alt(1'b0), .wide(1'b1), .dim(2'd0),
    .pwr(pal_wr), .pb(pal_b), .pa(pal_a), .pd(pal_d), .wr(sc_wr), .a(sc_a), .d(sc_d)
  );
endmodule
`default_nettype wire
