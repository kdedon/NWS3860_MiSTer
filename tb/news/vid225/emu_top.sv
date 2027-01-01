//============================================================================
//  NWB-225A picture path for MiSTer: a test picture of 1280 x 1024 pixels,
//  256 colors, from DDR3 at 86.748 MHz. vid225_test.sv describes it.
//  User LED: blinks with the frames. Disk LED: on after a fault.
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;
assign VGA_SL = 0;
assign VGA_F1 = 0;
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;
assign AUDIO_S = 1;
assign AUDIO_L = 0;
assign AUDIO_R = 0;
assign AUDIO_MIX = 0;
assign LED_POWER = 0;
assign BUTTONS = 0;

`include "build_id.v"
localparam CONF_STR = {
	"VID225;;",
	"-;",
	"O[1],Memory traffic,On,Off;",
	"O[2],Read mask,FF,0F;",
	"O[3],Pixel clock,86.75 MHz,70.7 MHz;",
	"-;",
	"O[5:4],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"O[7:6],Scale,Normal,V-Integer,Narrower HV-Integer,Wider HV-Integer;",
	"-;",
	"T[0],Clear faults;",
	"v,0;",
	"V,v",`BUILD_DATE
};

wire clk, clk_pix, pll_locked;
wire [127:0] status;
wire   [1:0] buttons;

hps_io #(.CONF_STR(CONF_STR)) hps_io
(
	.clk_sys(clk),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(),
	.buttons(buttons),
	.status(status),
	.status_menumask(16'd0)
);

pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk),
	.locked(pll_locked)
);

wire [63:0] to_pll, from_pll;
wire        pix_locked;
pll_vid pll_pix
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_pix),
	.locked(pix_locked),
	.reconfig_to_pll(to_pll),
	.reconfig_from_pll(from_pll)
);

wire        cfg_wait, cfg_write;
wire  [5:0] cfg_addr;
wire [31:0] cfg_data;
pll_cfg_hdmi pll_cfg
(
	.mgmt_clk(CLK_50M),
	.mgmt_reset(0),
	.mgmt_waitrequest(cfg_wait),
	.mgmt_write(cfg_write),
	.mgmt_address(cfg_addr),
	.mgmt_writedata(cfg_data),
	.reconfig_to_pll(to_pll),
	.reconfig_from_pll(from_pll)
);

reg color;
always @(posedge clk) color <= !status[3];
news_pixclk pixclk
(
	.clk50(CLK_50M), .color(color), .fast(1'b0), .clk_pix(clk_pix), .pll_locked(pix_locked), .pix_en(), .ready(),
	.cfg_wait(cfg_wait), .cfg_write(cfg_write), .cfg_addr(cfg_addr), .cfg_data(cfg_data)
);

// power-up only: no burst may be cut off
reg  [7:0] up = 0;
wire       locked_s;
news_sync u_lock (.clk(clk), .d(pll_locked), .q(locked_s));
always @(posedge clk) up <= !locked_s ? 8'd0 : &up ? up : up + 1'd1;
reg rst_n = 0, clear = 0, traffic = 0, low = 0;
always @(posedge clk) begin
	rst_n   <= &up;
	clear   <= status[0] | buttons[1];
	traffic <= !status[1];
	low     <= status[2];
end

assign DDRAM_CLK = clk;
wire bad_data, bad_line, filled, vsync, hs, vs, de;
vid225_test u_test
(
	.clk(clk), .rst_n(rst_n), .clk_pix(clk_pix),
	.traffic(traffic), .clear(clear), .low(low), .scan(1'b1), .park(1'b0), .parked(), .vsync(vsync),
	.filled(filled), .bad_data(bad_data), .bad_line(bad_line),
	.ddr_busy(DDRAM_BUSY), .ddr_dout_ready(DDRAM_DOUT_READY), .ddr_dout(DDRAM_DOUT), .ddr_rd(DDRAM_RD), .ddr_we(DDRAM_WE),
	.ddr_addr(DDRAM_ADDR), .ddr_burstcnt(DDRAM_BURSTCNT), .ddr_din(DDRAM_DIN), .ddr_be(DDRAM_BE),
	.r(VGA_R), .g(VGA_G), .b(VGA_B), .hs(hs), .vs(vs), .de(de)
);

reg [5:0] frames = 0;
reg       vsync_q = 0;
always @(posedge clk) begin
	vsync_q <= vsync;
	if (vsync && !vsync_q) frames <= frames + 1'd1;
end
assign LED_USER = frames[5];
assign LED_DISK = {1'b1, bad_data | bad_line | !filled};

assign CLK_VIDEO = clk_pix;
assign CE_PIXEL  = 1;
assign VGA_HS = hs;
assign VGA_VS = vs;

wire [1:0] ar = status[5:4];
video_freak video_freak
(
	.CLK_VIDEO(CLK_VIDEO),
	.CE_PIXEL(CE_PIXEL),
	.VGA_VS(vs),
	.HDMI_WIDTH(HDMI_WIDTH),
	.HDMI_HEIGHT(HDMI_HEIGHT),
	.VGA_DE(VGA_DE),
	.VIDEO_ARX(VIDEO_ARX),
	.VIDEO_ARY(VIDEO_ARY),
	.VGA_DE_IN(de),
	.ARX((ar == 2'd0) ? 12'd5 : {10'd0, ar - 2'd1}),
	.ARY((ar == 2'd0) ? 12'd4 : 12'd0),
	.CROP_SIZE(12'd0),
	.CROP_OFF(5'd0),
	.SCALE({1'b0, status[7:6]})
);

endmodule
