// news_net and ddr_arb for tb_peer.cpp
`default_nettype none
module tb_peer (
  input  wire         clk, reset, por_n,
  input  wire         tx_valid, tx_last, rx_ready,
  input  wire  [7:0]  tx_data,
  output logic        tx_ready, rx_valid, rx_last,
  output logic [7:0]  rx_data,
  input  wire         ddr_busy, ddr_dout_ready,
  input  wire  [63:0] ddr_dout,
  output logic        ddr_rd, ddr_we,
  output logic [28:0] ddr_addr,
  output logic [7:0]  ddr_burstcnt, ddr_be,
  output logic [63:0] ddr_din
);
  logic n_busy, n_rdy, n_rd, n_we; logic [7:0] n_burst, n_be; logic [28:0] n_addr; logic [63:0] n_din;
  news_net u_net (.clk, .reset, .enable(1'b1), .iface(3'd4), .mac(48'h080046123456), .tx_valid, .tx_data, .tx_last, .tx_abort(1'b0), .tx_ready,
    .rx_valid, .rx_data, .rx_last, .rx_ready, .ddr_busy(n_busy), .ddr_burstcnt(n_burst), .ddr_addr(n_addr), .ddr_dout,
    .ddr_dout_ready(n_rdy), .ddr_rd(n_rd), .ddr_din(n_din), .ddr_be(n_be), .ddr_we(n_we));
  ddr_arb u_ddr (.clk, .rst_n(por_n), .m0_rd(1'b0), .m0_we(1'b0), .m0_addr('0), .m0_burst(8'd1), .m0_din('0), .m0_be('0),
    .m0_busy(), .m0_dout_ready(), .m1_rd(n_rd), .m1_we(n_we), .m1_addr(n_addr), .m1_burst(n_burst), .m1_din(n_din),
    .m1_be(n_be), .m1_busy(n_busy), .m1_dout_ready(n_rdy),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be);
endmodule
`default_nettype wire
