//============================================================================
//  Sony NEWS NWS-3860 for MiSTer.
//
//  An R3000A/R3010A running NEWS-OS and a 68030 I/O processor, stepped from
//  one 100 MHz clock, with main memory, the monitor EPROM and the NWB-512's
//  memory in SDRAM, and the NWB-225A color board with its picture in DDR3.
//  One board drives the video output; with two fitted the other one is
//  shown through the scaler's frame buffer mode, on HDMI only.
//  The serial console is on the MiSTer UART.
//
//  games/NWS3860/boot0-3.rom: the EPROM, the ID ROM and the boards'
//  character ROMs (scripts/mkbootrom.py).
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

///////// Default values for ports not used in this core /////////

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign UART_DTR = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;

assign VGA_SL = 0;
assign VGA_F1 = 0;
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

assign AUDIO_S = 1;
assign AUDIO_MIX = 0;

assign LED_POWER = 0;
assign BUTTONS = 0;

//////////////////////////////////////////////////////////////////
// Status bits
//   0     reset
//   3:1   R3000 speed: 20, 25, 33.3, 40, 50 MHz
//   6:5   SW1 1-3, console: autoselect, display, serial port. The display
//         is the NWB-512 if fitted, else the NWB-225A; with the NWB-251
//         alone, serial
//   7     SW1 4, boot device: SCSI, floppy
//   8     SW1 5, automatic boot: off, on
//   9     SW1 6, diagnostic mode: off, on
//   11:10 aspect ratio: original (square pixels, or the monitor's face
//         with a border on HDMI), full screen, ARC1, ARC2
//   13:12 no longer used: the scale of earlier versions
//   16:14 network interface: off, eth0, eth1, wlan0, tap0, macvlan on eth0 (the codes
//         for which Main looks by the name of the core)
//   19:18 memory: 16, 32, 48, 80 MB. Hidden on a module under 64 MB; 80 is
//         offered on one of 128 MB. A size that does not fit gives 16
//   20    68030: 20, 25 MHz
//   22:21 HDMI shows, of the boards fitted (bits 42:40), changed while
//         running: NWB-512 + NWB-225A: NWB-512, NWB-225A (menumask 5);
//         NWB-512 + NWB-251: NWB-512, NWB-251 (6); NWB-225A + NWB-251:
//         NWB-225A, NWB-251, both side by side (2560 x 1024 at 5:2) (7);
//         all three: NWB-512 and those (8). A value past the list is its
//         first. With direct_video the board named here is on the video
//         output: the NWB-225A for side by side, the NWB-512 with all three
//   24:23 NWB-512 picture: upright, turned clockwise, turned the other way;
//         wherever it is shown, from the board's next frame; greyed while
//         the NWB-512 is shown nowhere (menumask 4)
//   33:32 border on HDMI at original aspect: off, on (the board's
//         porches), extended (picture and porches at 2, 3/2, 5/4 or 1,
//         the most that fits); greyed at other aspects and side by side
//         (menumask 2). Analog has the board's own signal
//   35:34 scale: normal, V-integer, narrower and wider HV-integer
//   36    VGA timing of the NWB-512: native, VESA 1280x1024 at 108 MHz
//         with the picture in the middle; greyed unless the NWB-512 is on
//         analog (menumask 3)
//   39:38 CD audio volume: 0, -6, -12, -18 dB after the drive's own
//   42:40 boards fitted: NWB-512, NWB-225A, NWB-251, NWB-512 + NWB-225A,
//         NWB-512 + NWB-251, NWB-225A + NWB-251, all three; 7 as 0
//   44:43 VGA shows, changed while running: Auto, then the boards of the
//         HDMI row (menumask 5-7). Auto is the board not on HDMI, the
//         NWB-251 side by side. No row with one board (that board) or all
//         three (the NWB-512). One board on both outputs: HDMI scales the
//         video output
//   48    disk swap guard: on, off. On, a hard disk image changed or ejected
//         after a data command stops the machine until reset
// Main page: memory, the drives, an ID ROM and the network; bits 1-3, 5,
// 6, 20 and 48 on the System page, 7-9 on DIP switches, 10, 11, 21-24,
// 32-36 and 38-44 on Audio & Video; 12, 13, 17, 25 and 37 are free. An ID
// ROM picked takes the place of boot1.rom's; loading one resets the machine. All video settings change while running.
// The machine reads its switches at reset; memory, boards fitted and 68030
// speed change at the next one. Those bits are RESET_MASK; while one differs
// from its value at the last reset, menumask 15 turns Reset into Apply and
// reset.
//////////////////////////////////////////////////////////////////

`include "build_id.v"
// status bits taken only at reset
localparam [63:0] RESET_MASK = 64'h0000_0700_001C_03E0;

localparam CONF_STR = {
	"NWS3860;DSK30A00000,DERR,UART9600:1200:2400:4800:19200:38400;",
	"H0O[19:18],Memory,16 MB,32 MB,48 MB;",
	"H1O[19:18],Memory,16 MB,32 MB,48 MB,80 MB;",
	"-;",
	"S0,IMGHDARAW,SCSI 0 disk;",
	"S1,IMGRAWDSK,SCSI 4 MO disk;",
	"S3,CUEISOCHD,SCSI 6 CD-ROM;",
	"S4,TAP,SCSI 5 tape;",
	"S2,IMGIMADSK,Floppy disk;",
	"FC1,ROM,ID ROM;",
	"O[16:14],Network interface,Off,eth0,eth1,wlan0,tap0,macvlan;",
	"-;",
	"P2,System;",
	"P4,DIP switches;",
	"P1,Audio & Video;",
	"HFR[0],Reset;",
	"hFR[0],Apply and reset;",

	"P2O[6:5],Console,Autoselect,Display,Serial port;",
	"P2O[3:1],CPU speed,20 MHz,25 MHz,33 MHz,40 MHz,50 MHz;",
	"P2O[20],I/O processor,20 MHz,25 MHz;",
	"P2-;",
	"P2O[48],Disk swap guard,On,Off;",
	"hFP2-;",
	"hFP2-,Changes apply at reset;",

	"P4O[7],4 Boot device,SCSI,Floppy;",
	"P4O[8],5 Automatic boot,Off,On;",
	"P4O[9],6 Diagnostic mode,Off,On;",
	"hFP4-;",
	"hFP4-,Changes apply at reset;",

	"P1O[42:40],Boards,NWB-512,NWB-225A,NWB-251,NWB-512 + NWB-225A,NWB-512 + NWB-251,NWB-225A + NWB-251,All three;",
	"H5P1O[22:21],HDMI shows,NWB-512,NWB-225A;",
	"H6P1O[22:21],HDMI shows,NWB-512,NWB-251;",
	"H7P1O[22:21],HDMI shows,NWB-225A,NWB-251,Side by side;",
	"H8P1O[22:21],HDMI shows,NWB-512,NWB-225A,NWB-251,Side by side;",
	"H5P1O[44:43],VGA shows,Auto,NWB-512,NWB-225A;",
	"H6P1O[44:43],VGA shows,Auto,NWB-512,NWB-251;",
	"H7P1O[44:43],VGA shows,Auto,NWB-225A,NWB-251;",
	"D4P1O[24:23],Mono rotate,Off,90 CW,90 CCW;",
	"D3P1O[36],VGA timing,Native,VESA 1280x1024;",
	"P1-;",
	"P1O[11:10],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"P1O[35:34],Scale,Normal,V-Integer,Narrower HV-Integer,Wider HV-Integer;",
	"D2P1O[33:32],Border,Off,On,Extended;",
	"P1-;",
	"P1O[39:38],CD audio volume,0 dB,-6 dB,-12 dB,-18 dB;",
	"hFP1-;",
	"hFP1-,Changes apply at reset;",

	"v,3;",
	"I,Disk changed: Reset to continue;",
	"V,v",`BUILD_DATE
};

wire   [1:0] buttons;
wire         direct_video;
wire [127:0] status;
wire  [15:0] sdram_sz;

wire         ioctl_download;
wire  [15:0] ioctl_index;
wire         ioctl_wr;
wire  [26:0] ioctl_addr;
wire   [7:0] ioctl_dout;
wire         ioctl_wait;

wire   [4:0] img_mounted;
wire         img_readonly;
wire  [63:0] img_size;
wire  [31:0] sd_lba[5];
wire   [5:0] sd_blk_cnt[5];
wire   [4:0] sd_rd, sd_wr, sd_ack;
wire  [13:0] sd_buff_addr;
wire   [7:0] sd_buff_dout;
wire   [7:0] sd_buff_din[5];
wire         sd_buff_wr;

wire  [64:0] rtc;
wire  [10:0] ps2_key;
wire  [24:0] ps2_mouse;

wire   [1:0] mem_fits;       // the SDRAM module has 128 MB, 64 MB or more
wire         disk_held;      // a changed hard disk has stopped the machine
reg          pending;        // a setting of RESET_MASK changed since the last reset
reg    [2:0] fit;            // the boards fitted, as of the last reset (bits 42:40)
wire         fit_m, fit_a, mc, cc;
wire   [1:0] hb_w, vid_w;    // the boards on HDMI and the video output
wire         no_rot = !fit_m || (direct_video ? vid_w != 2'd0 : hb_w != 2'd0 && vid_w != 2'd0);

hps_io #(.CONF_STR(CONF_STR), .VDNUM(5)) hps_io
(
	.clk_sys(clk),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(),

	.buttons(buttons),
	.status(status),
	.status_menumask({pending, 6'd0, fit != 3'd6, fit != 3'd5, fit != 3'd4, fit != 3'd3, no_rot, vid_w != 2'd0, status[11:10] != 2'd0 || hb_w == 2'd3 && !direct_video, !mem_fits[1], mem_fits != 2'b01}),
	.sdram_sz(sdram_sz),

	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wait(ioctl_wait),

	.img_mounted(img_mounted),
	.img_readonly(img_readonly),
	.img_size(img_size),
	.sd_lba(sd_lba),
	.sd_blk_cnt(sd_blk_cnt),
	.sd_rd(sd_rd),
	.sd_wr(sd_wr),
	.sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din(sd_buff_din),
	.sd_buff_wr(sd_buff_wr),

	.RTC(rtc),
	.direct_video(direct_video),
	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),

	// shown as the OSD closes, again at each close while stopped
	.info_req(disk_held & ~OSD_STATUS),
	.info(8'd1)
);

///////////////////////   CLOCKS   ///////////////////////////////

wire clk, clk_pix, pll_locked;
pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk),           // 100 MHz, the machine
	.locked(pll_locked)
);

// the pixel clock, set for the display board that is fitted: the
// NWB-225A's also for the NWB-512 turned, which takes that board's raster;
// 108 MHz for the NWB-512 in the raster of VESA 1280x1024, either way.
// The NWB-512's raster is held while the PLL is set, as the turn changes at
// a frame's end.
wire        color;
wire  [1:0] rot;
reg         turn, pix86, pix108;
always @(posedge clk) begin
	turn   <= rot != 2'd0;
	pix86  <= color | turn;
	pix108 <= !color & status[36];
end
wire [63:0] to_pll, from_pll;
wire        pix_en, pix_locked, cfg_wait, cfg_write, pix_ready, pix_ok;
wire  [5:0] cfg_addr;
wire [31:0] cfg_data;
pll_vid pll_pix
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_pix),
	.locked(pix_locked),
	.reconfig_to_pll(to_pll),
	.reconfig_from_pll(from_pll)
);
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
news_pixclk pixclk
(
	.clk50(CLK_50M), .color(pix86), .fast(pix108), .clk_pix(clk_pix), .pll_locked(pix_locked), .pix_en(pix_en), .ready(pix_ready),
	.cfg_wait(cfg_wait), .cfg_write(cfg_write), .cfg_addr(cfg_addr), .cfg_data(cfg_data)
);

///////////////////////   MACHINE   //////////////////////////////

// the framework's reset is asynchronous
wire reset_s;
news_sync u_s_reset (.clk(clk), .d(RESET), .q(reset_s));

// the pixel clock as asked, and HDMI's vertical blanking, for a change of
// the board on HDMI
wire fb_vbl;
news_sync u_s_pixok (.clk(clk), .d(pix_ready), .q(pix_ok));
news_sync u_s_vbl (.clk(clk), .d(FB_VBL), .q(fb_vbl));

reg reset;
always @(posedge clk) reset <= reset_s | status[0] | buttons[1];

// The boards: 0 NWB-512, 1 NWB-225A, 2 NWB-251, 3 NWB-512 + NWB-225A,
// 4 NWB-512 + NWB-251, 5 NWB-225A + NWB-251, 6 all three
always @(posedge clk) if (!running) fit <= status[42:40] == 3'd7 ? 3'd0 : status[42:40];
assign fit_m = fit == 3'd0 || fit == 3'd3 || fit == 3'd4 || fit == 3'd6;
assign fit_a = fit == 3'd1 || fit == 3'd3 || fit == 3'd5 || fit == 3'd6;
assign mc    = fit == 3'd3 || fit == 3'd4;     // the NWB-512 and one color board
assign cc    = fit == 3'd5 || fit == 3'd6;     // both color boards

// HDMI shows and VGA shows, from the lists for the boards fitted, as
// boards: 0 NWB-512, 1 NWB-225A, 2 NWB-251, 3 both color boards side by
// side. VGA's Auto is the board not on HDMI, the NWB-251 side by side;
// with all three the video output has the NWB-512.
wire [1:0] hsel = status[22:21], vsel = status[44:43];
wire [1:0] cb   = fit == 3'd3 ? 2'd1 : 2'd2;
reg  [1:0] hb, vb;
always @(*) begin
	case (fit)
		3'd1:      {hb, vb} = {2'd1, 2'd1};
		3'd2:      {hb, vb} = {2'd2, 2'd2};
		3'd3, 3'd4: begin
			hb = hsel == 2'd1 ? cb : 2'd0;
			vb = vsel == 2'd1 ? 2'd0 : vsel == 2'd2 ? cb : hb == 2'd0 ? cb : 2'd0;
		end
		3'd5: begin
			hb = hsel == 2'd1 ? 2'd2 : hsel == 2'd2 ? 2'd3 : 2'd1;
			vb = vsel == 2'd1 ? 2'd1 : vsel == 2'd2 ? 2'd2 : hb == 2'd2 ? 2'd1 : 2'd2;
		end
		3'd6:      {hb, vb} = {hsel, 2'd0};
		default:   {hb, vb} = {2'd0, 2'd0};
	endcase
end

// The board on the video output. With direct_video HDMI shows VGA_*, so it
// is the board named for HDMI: the NWB-225A for side by side, the NWB-512
// with all three.
wire [1:0] vid = !direct_video ? vb : fit == 3'd6 ? 2'd0 : hb == 2'd3 ? 2'd1 : hb;
// one board on both: HDMI shows the video output, not the frame buffer
wire       same = !direct_video && hb == vb;
assign hb_w = hb;
assign vid_w = vid;

// SW1: a switch that is on reads 0. The monitor draws on no NWB-251: its
// console is on the NWB-512, else the NWB-225A, else serial.
reg [7:0] sw1;
always @(posedge clk) begin
	sw1[7:3] <= {2'b11, !status[9], !status[8], !status[7]};
	case (status[6:5])
		2'd0: sw1[2:0] <= fit_m ? 3'd0 : fit_a ? 3'd6 : 3'd7;   // NEWS-OS does not look for the NWB-225A
		2'd1: sw1[2:0] <= fit_m ? 3'd3 : fit_a ? 3'd6 : 3'd7;
		default: sw1[2:0] <= 3'd7;
	endcase
end

// cfg_dual: 1 the color board on the video output, 2 the NWB-512, 3 both
// color boards. cfg_hdmi_b: the NWB-251 in the frame buffer, the other on
// the video output.
wire [1:0] boards = cc ? 2'd3 : mc ? (vid == 2'd0 ? 2'd2 : 2'd1) : 2'd0;
wire       hdmi_b = fit == 3'd6 ? hb == 2'd2 : fit == 3'd5 && vid != 2'd2;

assign DDRAM_CLK = clk;

// From the framework's second RESET on, DDRAM commands are dropped while it
// lasts, so the guard holds the machine's until it ends.
reg [2:0] ddr_lock;
always @(posedge clk or negedge pll_locked) begin
	if (!pll_locked) ddr_lock <= 3'b000;
	else             ddr_lock <= {ddr_lock[1:0], 1'b1};
end

wire        g_busy, g_rdy, g_rd, g_we;
wire  [7:0] g_burst, g_be;
wire [28:0] g_addr;
news_ddr_guard ddr_guard
(
	.clk(clk), .rst(!ddr_lock[2]), .reset_in(RESET),
	.u_busy(g_busy), .u_burstcnt(g_burst), .u_addr(g_addr), .u_dout_ready(g_rdy), .u_rd(g_rd), .u_be(g_be), .u_we(g_we),
	.ddr_busy(DDRAM_BUSY), .ddr_burstcnt(DDRAM_BURSTCNT), .ddr_addr(DDRAM_ADDR), .ddr_dout_ready(DDRAM_DOUT_READY),
	.ddr_rd(DDRAM_RD), .ddr_be(DDRAM_BE), .ddr_we(DDRAM_WE)
);

reg [2:0] net_if;
always @(posedge clk) net_if <= (status[16:14] > 3'd5) ? 3'd0 : status[16:14];

wire [4:0][31:0] lba;
wire  [4:0][5:0] blk_cnt;
wire  [4:0][7:0] buff_din;
genvar i;
generate
	for (i = 0; i < 5; i = i + 1) begin : sd_map
		assign sd_lba[i]      = lba[i];
		assign sd_blk_cnt[i]  = blk_cnt[i];
		assign sd_buff_din[i] = buff_din[i];
	end
endgenerate

wire [7:0] leds;
wire rom_ok, running, ce_pix, hs, vs, de;
wire [1:0] fb_mode;
wire       fb_wide, fb_inter;
wire       fbp_wr;
wire [8:0] fbp_a;
wire [23:0] fbp_d;
wire [7:0] vid_r, vid_g, vid_b;

n38_top u_top
(
	.clk(clk),
	.clk_pix(clk_pix),
	.pix_en(pix_en),
	.pll_locked(pll_locked),
	.reset(reset),

	.cfg_speed(status[3:1]),
	.cfg_sw1(sw1),
	.cfg_mem(status[19:18]),
	.mem_fits(mem_fits),
	.cfg_iop25(status[20]),
	.cfg_net(net_if),
	.cfg_color(!fit_m),
	.cfg_c251(fit == 3'd2 || fit == 3'd4),
	.cfg_dual(boards),
	.cfg_hdmi_b(hdmi_b),
	.cfg_three(fit == 3'd6),
	.cfg_wide(hb == 2'd3),
	.fb_vbl(fb_vbl),
	.pix_ok(pix_ok),
	.cfg_rot(status[24:23]),
	.cfg_vesa(status[36]),
	.cfg_guard(!status[48]),
	.cfg_cdvol(status[39:38]),
	.sdram_sz(sdram_sz),

	// bootN.rom, at index N * 40h; the ID ROM picked at 1
	.ld_rom(ioctl_download && ioctl_index[15:8] == 8'd0 && ioctl_index[5:0] == 6'd0),
	.ld_pick(ioctl_download && ioctl_index[15:8] == 8'd0 && ioctl_index[5:0] == 6'd1),
	.ld_file(ioctl_index[7:6]),
	.ld_wr(ioctl_wr),
	.ld_addr(ioctl_addr),
	.ld_data(ioctl_dout),
	.ld_wait(ioctl_wait),

	.img_mounted(img_mounted), .img_readonly(img_readonly), .img_size(img_size),
	.sd_lba(lba), .sd_blk_cnt(blk_cnt), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
	.sd_buff_din(buff_din),

	.rtc(rtc), .ps2_key(ps2_key), .ps2_mouse(ps2_mouse),

	.uart_rxd(UART_RXD), .uart_cts_n(UART_CTS), .uart_txd(UART_TXD), .uart_rts_n(UART_RTS),

	.ddr_busy(g_busy), .ddr_burstcnt(g_burst), .ddr_addr(g_addr), .ddr_dout(DDRAM_DOUT),
	.ddr_dout_ready(g_rdy), .ddr_rd(g_rd), .ddr_din(DDRAM_DIN), .ddr_be(g_be), .ddr_we(g_we),

	.color(color), .fb_mode(fb_mode), .fb_wide(fb_wide), .fb_inter(fb_inter), .rot(rot), .fbp_wr(fbp_wr), .fbp_a(fbp_a), .fbp_d(fbp_d),
	.ce_pix(ce_pix), .vid_hs(hs), .vid_vs(vs), .vid_de(de),
	.vid_r(vid_r), .vid_g(vid_g), .vid_b(vid_b),
	.aud_l(AUDIO_L), .aud_r(AUDIO_R),
	.leds(leds), .rom_ok(rom_ok), .running(running), .disk_held(disk_held),

	.sdram_clk(SDRAM_CLK), .sdram_cke(SDRAM_CKE), .sdram_a(SDRAM_A), .sdram_ba(SDRAM_BA),
	.sdram_dq(SDRAM_DQ), .sdram_dqml(SDRAM_DQML), .sdram_dqmh(SDRAM_DQMH), .sdram_ncs(SDRAM_nCS),
	.sdram_nras(SDRAM_nRAS), .sdram_ncas(SDRAM_nCAS), .sdram_nwe(SDRAM_nWE)
);

// The settings of RESET_MASK as of the last reset (power-up, the first CFG
// load and an ID ROM load included).
wire [63:0] taken = status[63:0] & RESET_MASK;
reg  [63:0] applied;
always @(posedge clk) begin
	if (!running) applied <= taken;
	pending <= running && taken != applied;
end

// user LED: the R3000 runs; disk LED: boot0.rom or boot1.rom not in yet, or a disk access
assign LED_USER = running & leds[6];
assign LED_DISK = {1'b0, !rom_ok | (|sd_ack)};

///////////////////////   VIDEO   ////////////////////////////////

assign CLK_VIDEO = clk_pix;
assign CE_PIXEL  = ce_pix;

// With two boards, the one not on VGA_* is in DDR3, 8 bits a pixel, for the
// scaler to show: the NWB-512's copy at 30C00000, the NWB-225A's frame
// memory at 30800000; with both color boards either of them, or both side
// by side, from 31000000; each with its palette. fb_mode changes in HDMI's
// vertical blanking.
// One board on both outputs: no frame buffer, from HDMI's next vertical
// blanking, or a time-out without HDMI.
reg        fb_off;
reg        vbl_q;
reg [21:0] fb_tmo;
always @(posedge clk) begin
	vbl_q  <= fb_vbl;
	fb_tmo <= fb_off == same ? 22'd0 : fb_tmo + 1'd1;
	if (!running || (fb_off != same && (fb_vbl && !vbl_q || &fb_tmo))) fb_off <= same;
end
wire       fb_on, hdmi_color;
news_fbsel fbsel
(
	.clk(clk), .fb_mode(fb_off ? 2'd0 : fb_mode), .color(color), .turn(turn), .inter(fb_inter), .wide(fb_wide),
	.en(fb_on), .format(FB_FORMAT), .width(FB_WIDTH), .height(FB_HEIGHT), .base(FB_BASE), .stride(FB_STRIDE),
	.hdmi_color(hdmi_color)
);
assign FB_EN          = fb_on;
assign FB_FORCE_BLANK = 0;
assign FB_PAL_CLK     = clk;
assign FB_PAL_WR      = fbp_wr;
assign FB_PAL_ADDR    = fbp_a;
assign FB_PAL_DOUT    = fbp_d;

// The OSD's video settings in clk_pix. Scale 1 is V-Integer: 1:1 for each
// board on 1080 lines.
wire [1:0] ar_v, sc_v, bd_v;
wire       dv_v;
news_sync u_s_ar0 (.clk(clk_pix), .d(status[10]), .q(ar_v[0]));
news_sync u_s_ar1 (.clk(clk_pix), .d(status[11]), .q(ar_v[1]));
news_sync u_s_sc0 (.clk(clk_pix), .d(status[34]), .q(sc_v[0]));
news_sync u_s_sc1 (.clk(clk_pix), .d(status[35]), .q(sc_v[1]));
news_sync u_s_bd0 (.clk(clk_pix), .d(status[32]), .q(bd_v[0]));
news_sync u_s_bd1 (.clk(clk_pix), .d(status[33]), .q(bd_v[1]));
news_sync u_s_dv  (.clk(clk_pix), .d(direct_video), .q(dv_v));
wire       vesa_v;
news_sync u_s_ve  (.clk(clk_pix), .d(pix108), .q(vesa_v));
wire [1:0] scale = sc_v;

// The video output is the board's own signal on analog and HDMI alike; the
// border is HDMI's alone, made by the size the scaler draws the picture at.
assign VGA_HS = hs;
assign VGA_VS = vs;
assign VGA_R  = vid_r;
assign VGA_G  = vid_g;
assign VGA_B  = vid_b;
wire [1:0] border = dv_v ? 2'd0 : bd_v;

// Original: square pixels, 816x1024, turned 1024x816, or 1280x1024 of the
// color board, of the one on HDMI; 2560x1024 of both side by side.
wire wide, p_turn;
news_sync u_s_wide (.clk(clk_pix), .d(hdmi_color), .q(wide));
news_sync u_s_turn (.clk(clk_pix), .d(turn), .q(p_turn));
wire fb_on_pix, wide2;
news_sync u_s_fbon (.clk(clk_pix), .d(fb_on), .q(fb_on_pix));
news_sync u_s_wide2 (.clk(clk_pix), .d(fb_wide), .q(wide2));
wire [12:0] arx_f, ary_f;
video_freak video_freak
(
	.CLK_VIDEO(CLK_VIDEO),
	.CE_PIXEL(CE_PIXEL),
	.VGA_VS(VGA_VS),
	.HDMI_WIDTH(HDMI_WIDTH),
	.HDMI_HEIGHT(HDMI_HEIGHT),
	.VGA_DE(VGA_DE),
	.VIDEO_ARX(arx_f),
	.VIDEO_ARY(ary_f),
	.VGA_DE_IN(de),
	.ARX((ar_v == 2'd0) ? (wide2 ? 12'd5 : wide ? 12'd5 : p_turn ? 12'd64 : 12'd51) : {10'd0, ar_v - 2'd1}),
	.ARY((ar_v == 2'd0) ? (wide2 ? 12'd2 : wide ? 12'd4 : p_turn ? 12'd51 : 12'd64) : 12'd0),
	.CROP_SIZE(12'd0),
	.CROP_OFF(5'd0),
	.SCALE({1'b0, fb_on_pix ? 2'd0 : scale})
);

// The board shown from DDR3, or any board with a border, has its size on
// HDMI worked out here; the scaler's black round it is the border. Without
// either, video_freak measures the video output.
wire        fb_abs;
wire [11:0] fb_w, fb_h;
news_fbsize u_fbsize
(
	.clk(clk_pix), .kind(!(fb_on_pix || border != 2'd0) || ar_v != 2'd0 || wide2 ? 2'd0 : wide ? 2'd3 : p_turn ? 2'd2 : 2'd1),
	.border(border), .vesa(vesa_v && !fb_on_pix && !wide), .integer_s(scale != 2'd0), .hdmi_w(HDMI_WIDTH), .hdmi_h(HDMI_HEIGHT),
	.abs(fb_abs), .w(fb_w), .h(fb_h)
);
assign VIDEO_ARX = fb_abs ? {1'b1, fb_w} : arx_f;
assign VIDEO_ARY = fb_abs ? {1'b1, fb_h} : ary_f;

endmodule
