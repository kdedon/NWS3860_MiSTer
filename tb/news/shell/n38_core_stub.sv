// n38_core's ports with test traffic behind them: one tb_client per memory
// client, and a plain 816x1024 raster. With DRIVE 0 the clients are quiet
// (lint of the emu hierarchy).
`default_nettype none

module n38_core (
  input  wire         clk,
  input  wire         clk_pix,
  input  wire         pix_en,
  input  wire         ce,
  input  wire         ce_next,
  input  wire         por_n,
  input  wire         rst_n,
  input  wire  [7:0]  cfg_sw1,
  input  wire  [2:0]  cfg_bank,
  input  wire         cfg_iop25, cfg_color, cfg_c251, cfg_two, cfg_hdmi_b, cfg_three, cfg_wide,
  input  wire  [1:0]  cfg_dual,
  input  wire  [1:0]  cfg_rot,
  input  wire         cfg_vesa,
  output logic [1:0]  rot,
  input  wire         cfg_hdmi, fb_vbl, pix_ok,
  output logic        vid_color,
  output logic [1:0]  fb_mode,
  output logic        fb_wide,
  input  wire         cfg_guard,
  input  wire  [1:0]  cfg_cdvol,
  output logic        disk_held,

  output logic        fs_req,
  output logic [26:2] fs_addr,
  output logic [3:0]  fs_burst,
  input  wire         fs_ack,
  output logic        d0_req, d0_we,
  output logic [26:2] d0_addr,
  output logic [3:0]  d0_be,
  output logic [31:0] d0_wdata,
  input  wire         d0_ack,
  output logic        d1_req, d1_we,
  output logic [26:2] d1_addr,
  output logic [3:0]  d1_be,
  output logic [31:0] d1_wdata,
  input  wire         d1_ack,
  output logic        im_req, im_we, im_tas,
  output logic [26:2] im_addr,
  output logic [3:0]  im_be, im_burst,
  output logic [31:0] im_wdata,
  input  wire         im_ack,
  output logic        fg_req, fg_we,
  output logic [26:2] fg_addr,
  output logic [3:0]  fg_be, fg_burst,
  output logic [31:0] fg_wdata,
  input  wire         fg_ack,
  input  wire         mem_last,
  input  wire  [31:0] mem_rdata,
  output logic        r_req, r_we, r_tas,
  output logic [26:2] r_addr,
  output logic [3:0]  r_be, r_burst,
  output logic [31:0] r_wdata,
  input  wire         r_ack, r_last,
  input  wire  [31:0] r_rdata,
  output logic        r_rst_n,

  input  wire         idrom_we,
  input  wire  [7:0]  idrom_addr, idrom_data,

  input  wire  [4:0]       img_mounted,
  input  wire              img_readonly,
  input  wire  [63:0]      img_size,
  output logic [4:0][31:0] sd_lba,
  output logic [4:0][5:0]  sd_blk_cnt,
  output logic [4:0]       sd_rd, sd_wr,
  input  wire  [4:0]       sd_ack,
  input  wire  [13:0]      sd_buff_addr,
  input  wire  [7:0]       sd_buff_dout,
  input  wire              sd_buff_wr,
  output logic [4:0][7:0]  sd_buff_din,
  input  wire  [64:0]      rtc,
  input  wire  [10:0]      ps2_key,
  input  wire  [24:0]      ps2_mouse,
  output logic             net_tx_valid, net_tx_last, net_tx_abort, net_rx_ready,
  output logic [7:0]       net_tx_data,
  input  wire              net_tx_ready, net_rx_valid, net_rx_last,
  input  wire  [7:0]       net_rx_data,
  input  wire              ser_rxd, ser_cts,
  output logic             ser_txd, ser_rts,
  output logic [7:0]       leds,
  output logic signed [15:0] aud_l, aud_r,

  input  wire         fd_busy, fd_dout_ready,
  input  wire  [63:0] fd_dout,
  output logic        fd_rd, fd_we,
  output logic [28:0] fd_addr,
  output logic [7:0]  fd_burst, fd_be,
  output logic [63:0] fd_din,
  input  wire         dk_busy, dk_dout_ready,
  input  wire  [63:0] dk_dout,
  output logic        dk_rd, dk_we,
  output logic [9:0]  dk_addr,
  output logic [7:0]  dk_burst,
  output logic [63:0] dk_din,
  output logic        mf_we,
  output logic [28:0] mf_addr,
  output logic [7:0]  mf_burst,
  output logic [63:0] mf_din,
  input  wire         mf_busy,
  output logic        fbp_wr,
  output logic [8:0]  fbp_a,
  output logic [23:0] fbp_d,

  output logic        ce_pix, vid_hs, vid_vs, vid_de,
  output logic [7:0]  vid_r, vid_g, vid_b
);

  assign {net_tx_valid, net_tx_last, net_tx_abort, net_tx_data, net_rx_ready} = 12'd1;
  assign {sd_lba, sd_blk_cnt, sd_rd, sd_wr, sd_buff_din} = '0;
  assign {fd_rd, fd_we, fd_addr, fd_burst, fd_be, fd_din} = '0;
  assign {dk_rd, dk_we, dk_addr, dk_burst, dk_din} = '0;
  assign {mf_we, mf_addr, mf_burst, mf_din, fbp_wr, fbp_a, fbp_d} = '0;
  assign ser_txd = ser_rxd;
  assign ser_rts = ser_cts;
  assign leds    = 8'h40;
  assign rot     = cfg_rot;
  assign vid_color = cfg_color;
  assign fb_wide    = cfg_two && cfg_wide;
  assign fb_mode    = cfg_two ? {1'b1, cfg_hdmi_b} : cfg_dual == 2'd0 ? 2'd0 : cfg_hdmi ? 2'd2 : 2'd1;
  assign disk_held = 1'b0;
  assign {aud_l, aud_r} = '0;

  // 1106 x 1066 at 70.714 MHz: 59.98 Hz
  logic [10:0] h = '0, v = '0;
  assign ce_pix = 1'b1;
  always_ff @(posedge clk_pix) begin
    h <= h == 11'd1105 ? 11'd0 : h + 11'd1;
    if (h == 11'd1105) v <= v == 11'd1065 ? 11'd0 : v + 11'd1;
    vid_hs <= h >= 11'd840 && h < 11'd904;
    vid_vs <= v >= 11'd1027 && v < 11'd1031;
    vid_de <= h < 11'd816 && v < 11'd1024;
    {vid_r, vid_g, vid_b} <= {24{h[4] ^ v[4]}};
  end

`ifdef TB_TRAFFIC
  logic [7:0] idrom [256];
  always_ff @(posedge clk) if (idrom_we) idrom[idrom_addr] <= idrom_data;

  logic one = 1'b1;
  logic r_stop = 1'b0;             // the IOP stopping the R3000
  always_ff @(posedge clk) if (ce) r_rst_n <= rst_n && !r_stop;

  logic [4:0] nc_we, nc_tas;
  logic [4:0][3:0]  nc_be, nc_burst;
  logic [4:0][31:0] nc_wd;

  tb_client #(.ID(0)) c_fs (.clk, .en(one), .rst_n, .req(fs_req), .we(nc_we[0]), .tas(nc_tas[0]), .addr(fs_addr),
    .be(nc_be[0]), .wdata(nc_wd[0]), .burst(fs_burst), .ack(fs_ack), .last(mem_last), .rdata(mem_rdata));
  tb_client #(.ID(1)) c_d0 (.clk, .en(one), .rst_n, .req(d0_req), .we(d0_we), .tas(nc_tas[1]), .addr(d0_addr),
    .be(d0_be), .wdata(d0_wdata), .burst(nc_burst[1]), .ack(d0_ack), .last(mem_last), .rdata(mem_rdata));
  tb_client #(.ID(2)) c_d1 (.clk, .en(one), .rst_n, .req(d1_req), .we(d1_we), .tas(nc_tas[2]), .addr(d1_addr),
    .be(d1_be), .wdata(d1_wdata), .burst(nc_burst[2]), .ack(d1_ack), .last(mem_last), .rdata(mem_rdata));
  tb_client #(.ID(3), .GAP(1)) c_r (.clk, .en(ce), .rst_n(r_rst_n), .req(r_req), .we(r_we), .tas(r_tas), .addr(r_addr),
    .be(r_be), .wdata(r_wdata), .burst(r_burst), .ack(r_ack), .last(r_last), .rdata(r_rdata));
  tb_client #(.ID(4)) c_im (.clk, .en(one), .rst_n, .req(im_req), .we(im_we), .tas(im_tas), .addr(im_addr),
    .be(im_be), .wdata(im_wdata), .burst(im_burst), .ack(im_ack), .last(mem_last), .rdata(mem_rdata));
  tb_client #(.ID(5)) c_fg (.clk, .en(one), .rst_n, .req(fg_req), .we(fg_we), .tas(nc_tas[4]), .addr(fg_addr),
    .be(fg_be), .wdata(fg_wdata), .burst(fg_burst), .ack(fg_ack), .last(mem_last), .rdata(mem_rdata));
`else
  assign {fs_req, fs_addr, fs_burst, d0_req, d0_we, d0_addr, d0_be, d0_wdata} = '0;
  assign {d1_req, d1_we, d1_addr, d1_be, d1_wdata, im_req, im_we, im_tas, im_addr, im_be, im_burst, im_wdata} = '0;
  assign {fg_req, fg_we, fg_addr, fg_be, fg_burst, fg_wdata} = '0;
  assign {r_req, r_we, r_tas, r_addr, r_be, r_burst, r_wdata} = '0;
  always_ff @(posedge clk) if (ce) r_rst_n <= rst_n;
`endif

endmodule
`default_nettype wire
