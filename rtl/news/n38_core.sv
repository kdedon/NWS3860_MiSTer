// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The NWS-3860: R3000A/R3010A, 68030 I/O processor, both address maps and
// the devices.
//
//   u_r3000 -- u_cpu_io ----------------------------- r_*    \
//                 | run, interrupts, 100 Hz                   > memory
//   u_iop ---- u_iop_io ----------------------------- im_*   /
//                 |-- d_* device bus: floppy, SCSI 0/1, DMAC 0/1 (d0_*, d1_*),
//                 |   keyboard and mouse, SCC, RTC, LANCE and its RAM, ID ROM
//                 `-- expansion slots: the frame buffers that are fitted, NWB-512
//                     (fs_*, fg_*) and NWB-225A (fd_* to DDR3, its fonts on fg_*)
//
// With two boards one shows on vid_*, the other through the scaler's frame
// buffer mode: the NWB-225A's picture as it is in DDR3, the NWB-512's as a
// copy there (mf_*). Its palette comes out on fbp_*. Which is which changes
// while running (news_swap). With cfg_two the boards are the NWB-225A and
// the NWB-251 instead, both in u_fbc (news_cswap); with cfg_three as well
// the NWB-512, on vid_*, and both color boards behind the scaler, one or
// both side by side.
//
// POWERON written 0 stops both processors until the next reset. So does a
// changed hard disk image with cfg_guard (news_disk): their pipelines stop,
// and bus cycles under way end.
`default_nettype none

module n38_core
  import n38_pkg::*;
#(
  parameter int IREFILL  = 4,     // cache refill, words: the board's own is not known
  parameter int DREFILL  = 4,
  parameter int PCLK_NUM = 768    // serial clock: PCLK_NUM / 15625 of clk; more only to shorten a simulation
) (
  input  logic        clk,
  input  logic        clk_pix,
  input  logic        pix_en,       // clk_pix: the NWB-512's raster runs
  input  logic        ce,
  input  logic        ce_next,
  input  logic        por_n,
  input  logic        rst_n,
  input  logic [7:0]  cfg_sw1,
  input  logic [2:0]  cfg_bank,        // last 16 MB of main memory
  input  logic        cfg_iop25,       // 68030 at 25 MHz, not 20
  input  logic        cfg_color,      // one board: NWB-225A, else NWB-512; changes only in reset
  input  logic [1:0]  cfg_dual,        // both boards, if not 0; changes only in reset
  input  logic        cfg_c251,        // the color board is an NWB-251, not an NWB-225A; changes only in reset
  input  logic        cfg_two,         // NWB-225A and NWB-251, with cfg_color, without cfg_dual; ditto
  input  logic        cfg_three,       // with cfg_two the NWB-512 too, on vid_*; changes only in reset
  input  logic        cfg_wide,        // two: both through the scaler, side by side
  input  logic        cfg_hdmi_b,      // two: the NWB-251 through the scaler, else the NWB-225A
  input  logic        cfg_hdmi,        // both: the NWB-225A through the scaler, else the NWB-512
  input  logic        fb_vbl,          // HDMI's vertical blanking, synchronised
  input  logic        pix_ok,          // the pixel clock is set as vid_color asks, synchronised
  output logic        vid_color,      // vid_* shows the NWB-225A
  output logic [1:0]  fb_mode,         // the scaler shows: 0 nothing, 1 the NWB-512, 2 the NWB-225A, 3 the NWB-251
  output logic        fb_wide,         // with 2 or 3: both color boards, side by side
  input  logic [1:0]  cfg_rot,         // NWB-512 turned: 0 no, 1 clockwise, 2 the other way
  output logic [1:0]  rot,             // cfg_rot as shown: taken in reset and as the NWB-512's blanking starts
  input  logic        cfg_vesa,        // NWB-512 in the raster of VESA 1280x1024 at 108 MHz
  input  logic        cfg_guard,       // a changed hard disk stops the machine
  input  logic [1:0]  cfg_cdvol,       // CD audio: 0, -6, -12, -18 dB
  output logic        disk_held,

  output logic        fs_req,
  output logic [26:2] fs_addr,
  output logic [3:0]  fs_burst,
  input  logic        fs_ack,
  output logic        d0_req,
  output logic        d0_we,
  output logic [26:2] d0_addr,
  output logic [3:0]  d0_be,
  output logic [31:0] d0_wdata,
  input  logic        d0_ack,
  output logic        d1_req,
  output logic        d1_we,
  output logic [26:2] d1_addr,
  output logic [3:0]  d1_be,
  output logic [31:0] d1_wdata,
  input  logic        d1_ack,
  output logic        im_req,
  output logic        im_we,
  output logic        im_tas,
  output logic [26:2] im_addr,
  output logic [3:0]  im_be,
  output logic [3:0]  im_burst,
  output logic [31:0] im_wdata,
  input  logic        im_ack,
  output logic        fg_req,
  output logic        fg_we,
  output logic [26:2] fg_addr,
  output logic [3:0]  fg_be,
  output logic [3:0]  fg_burst,
  output logic [31:0] fg_wdata,
  input  logic        fg_ack,
  input  logic        mem_last,
  input  logic [31:0] mem_rdata,
  output logic        r_req,
  output logic        r_we,
  output logic        r_tas,
  output logic [26:2] r_addr,
  output logic [3:0]  r_be,
  output logic [3:0]  r_burst,
  output logic [31:0] r_wdata,
  input  logic        r_ack,
  input  logic        r_last,
  input  logic [31:0] r_rdata,
  output logic        r_rst_n,

  input  logic        idrom_we,
  input  logic [7:0]  idrom_addr,
  input  logic [7:0]  idrom_data,

  input  logic [4:0]       img_mounted,
  input  logic             img_readonly,
  input  logic [63:0]      img_size,
  output logic [4:0][31:0] sd_lba,
  output logic [4:0][5:0]  sd_blk_cnt,
  output logic [4:0]       sd_rd,
  output logic [4:0]       sd_wr,
  input  logic [4:0]       sd_ack,
  input  logic [13:0]      sd_buff_addr,
  input  logic [7:0]       sd_buff_dout,
  input  logic             sd_buff_wr,
  output logic [4:0][7:0]  sd_buff_din,
  input  logic [64:0]      rtc,
  input  logic [10:0]      ps2_key,
  input  logic [24:0]      ps2_mouse,
  // Ethernet frames without FCS, a byte with valid and ready
  output logic             net_tx_valid,
  output logic [7:0]       net_tx_data,
  output logic             net_tx_last,
  output logic             net_tx_abort,
  input  logic             net_tx_ready,
  input  logic             net_rx_valid,
  input  logic [7:0]       net_rx_data,
  input  logic             net_rx_last,
  output logic             net_rx_ready,
  input  logic             ser_rxd,
  input  logic             ser_cts,
  output logic             ser_txd,
  output logic             ser_rts,
  output logic [7:0]       leds,
  output logic signed [15:0] aud_l, aud_r,

  input  logic        fd_busy,
  input  logic        fd_dout_ready,
  input  logic [63:0] fd_dout,
  output logic        fd_rd,
  output logic        fd_we,
  output logic [28:0] fd_addr,
  output logic [7:0]  fd_burst,
  output logic [63:0] fd_din,
  output logic [7:0]  fd_be,

  // DDR3 for the disks: 64-bit words of their area
  output logic        dk_rd,
  output logic        dk_we,
  output logic [9:0]  dk_addr,
  output logic [7:0]  dk_burst,
  output logic [63:0] dk_din,
  input  logic        dk_busy,
  input  logic [63:0] dk_dout,
  input  logic        dk_dout_ready,

  // DDR3 for the NWB-512's copy: writes
  output logic        mf_we,
  output logic [28:0] mf_addr,
  output logic [7:0]  mf_burst,
  output logic [63:0] mf_din,
  input  logic        mf_busy,

  // the palette of the copy in DDR3, written on clk
  output logic        fbp_wr,
  output logic [8:0]  fbp_a,           // 256-511: the NWB-251's, right of 1280
  output logic [23:0] fbp_d,

  output logic        ce_pix,
  output logic        vid_hs,
  output logic        vid_vs,
  output logic        vid_de,
  output logic [7:0]  vid_r,
  output logic [7:0]  vid_g,
  output logic [7:0]  vid_b
);

  // Justification: (reg-a) the machine has switched itself off.
  logic power_on, off;
  always_ff @(posedge clk) begin
    if (!rst_n)         off <= 1'b0;
    else if (!power_on) off <= 1'b1;
  end

  // ======================================================== I/O processor
  logic        i_req, i_we, i_ack, i_berr, i_avec, i_rmw, i_reset_out;
  logic [31:2] i_addr;
  logic [3:0]  i_be;
  logic [31:0] i_wdata, i_rdata;
  logic [2:0]  i_fc, i_ipl;
  logic        o_ce, o_halted;
  logic [31:0] o_pc;

  n38_iop_cpu u_iop (
    .clk, .rst_n(rst_n && !off), .fast(cfg_iop25), .hold(disk_held),
    .i_req, .i_we, .i_addr, .i_be, .i_wdata, .i_fc, .i_rmw,
    .i_ack, .i_berr, .i_avec, .i_rdata, .i_ipl, .i_reset_out,
    .o_ce, .o_halted, .o_pc
  );

  logic [ND-1:0]       d_sel, d_ack;
  logic                c_nak;          // the color board does not answer
  logic                d_we;
  logic [19:0]         d_addr;
  logic                d_a20, d_slotc;
  logic [1:0]          d_be;
  logic [15:0]         d_wd;
  logic [ND-1:0][15:0] d_rd;

  logic        bell_low;
  logic        dual;         // the NWB-512 and a color board
  logic        irq_fdc, drq_fdc, irq_slot, irq_sound, irq_lance, irq_scc, irq_kb, irq_ms;
  logic [1:0]  irq_scsi;
  logic        cpu_run, iop_int, cpu_int, tick100, idx_div;
  logic [1:0]  iop_led, cpu_led;
  logic [7:0]  pr_data;
  logic        pr_strobe;

  n38_iop_io u_iop_io (
    .clk, .rst_n, .cfg_bank, .cfg_sw1, .cfg_color, .cfg_both(dual),
    .i_req, .i_we, .i_addr, .i_be, .i_wdata, .i_fc, .i_ack, .i_berr, .i_avec, .i_rdata, .i_ipl,
    .im_req, .im_we, .im_tas, .im_addr, .im_be, .im_wdata, .im_ack, .mem_rdata,
    .d_sel, .d_we, .d_addr, .d_a20, .d_slotc, .d_be, .d_wd, .d_ack, .d_nak(c_nak && slot_c), .d_rd,
    .irq_fdc, .drq_fdc, .irq_slot(irq_slot || irq_sound), .irq_lance, .irq_scsi, .irq_scc, .irq_kb, .irq_ms,
    .cpu_run, .iop_int, .cpu_int, .tick100,
    .power_on, .idx_div, .led(iop_led), .bell_low,
    // nothing on the parallel port: not busy, no fault
    .pr_data, .pr_strobe, .pr_busy(1'b0), .pr_fault(1'b0),
    .ser_dsr_n(2'b10), .ser_ri_n(2'b11)
  );
  assign im_burst      = 4'd1;
  assign d_ack[D_PLAT] = 1'b0;
  assign d_rd[D_PLAT]  = 16'd0;

  // ======================================================== R3000
  logic        bus_req, bus_we, bus_ifetch, bus_cached, bus_ack, bus_last, bus_berr;
  logic [31:2] bus_paddr;
  logic [3:0]  bus_be;
  logic [31:0] bus_wdata, bus_rdata;
  logic [5:0]  bus_burst;
  logic        cpu_rst_n, cpu_go, wb_empty, wb_berr;
  logic [5:0]  int_req;

  logic        tr_valid, tr_exc, tr_irq, tr_fpirq, tr_rd_we, tr_hi_we, tr_lo_we;
  logic        tr_md_start, tr_md_div, tr_md_done, tr_mem_re, tr_mem_we, tr_uncached, tr_cpcond0;
  logic [4:0]  tr_exc_code, tr_rd;
  logic [5:0]  tr_random, tr_ip;
  logic [3:0]  tr_mem_be;
  logic [31:0] tr_pc, tr_instr, tr_rd_data, tr_hi, tr_lo, tr_mem_addr, tr_mem_wdata, tr_ld_data;
  logic [31:0] tr_sr, tr_cause, tr_epc, tr_badvaddr, tr_entryhi, tr_entrylo, tr_index, tr_context;

  r3000_r3010 #(
    .ICACHE_BITS (16),
    .DCACHE_BITS (16),
    .WB_DEPTH    (4),
    .IREFILL     (IREFILL),
    .DREFILL     (DREFILL),
    .BIG_ENDIAN  (1'b1),
    .FPU_INT     (3)
  ) u_r3000 (
    .clk, .en(ce), .rst_n(cpu_rst_n), .ce(cpu_go),
    .cfg_prid        (16'h0230),      // R3000A
    .cfg_fcr0        (16'h0340),      // R3010A
    .cfg_pws_inval   (1'b0),
    .cfg_refill1     (1'b0),
    .cfg_icache_bits (5'd16),
    .cfg_dcache_bits (5'd16),
    .cfg_wb_depth    (4'd4),
    .cfg_wb_order    (1'b0),
    .int_req, .cpcond0(!wb_empty), .wb_empty, .wb_berr,
    .bus_req, .bus_we, .bus_paddr, .bus_be, .bus_wdata, .bus_burst, .bus_ifetch, .bus_cached,
    .bus_ack, .bus_last, .bus_rdata, .bus_berr,
    .tr_valid, .tr_pc, .tr_instr, .tr_exc, .tr_irq, .tr_fpirq, .tr_exc_code, .tr_rd_we, .tr_rd,
    .tr_rd_data, .tr_hi_we, .tr_lo_we, .tr_md_start, .tr_md_div, .tr_md_done, .tr_hi, .tr_lo,
    .tr_mem_re, .tr_mem_we, .tr_mem_addr, .tr_mem_wdata, .tr_mem_be, .tr_ld_data, .tr_uncached,
    .tr_cpcond0, .tr_random, .tr_ip, .tr_sr, .tr_cause, .tr_epc, .tr_badvaddr, .tr_entryhi,
    .tr_entrylo, .tr_index, .tr_context
  );

  n38_cpu_io u_cpu_io (
    .clk, .ce, .rst_n, .cfg_bank, .disk_held, .cpu_go,
    .cpu_run(cpu_run && !off), .iop_int, .cpu_int, .tick100, .cpu_rst_n, .int_req, .led(cpu_led),
    .bus_req, .bus_we, .bus_paddr, .bus_be, .bus_wdata, .bus_burst,
    .bus_ack, .bus_last, .bus_rdata, .bus_berr,
    .r_req, .r_we, .r_tas, .r_addr, .r_be, .r_wdata, .r_burst, .r_ack, .r_last, .r_rdata
  );
  assign r_rst_n = cpu_rst_n;

  // ======================================================== keyboard, clock
  logic       beep;
  logic [7:0] beep_len;
  news_hid u_hid (
    .clk, .rst_n, .sel(d_sel[D_HID]), .we(d_we), .addr(d_addr[2:0]), .wd(d_wd[7:0]),
    .rd(d_rd[D_HID][7:0]), .ack(d_ack[D_HID]), .kb_irq(irq_kb), .ms_irq(irq_ms),
    .beep, .beep_len, .ps2_key, .ps2_mouse
  );
  assign d_rd[D_HID][15:8] = 8'd0;

  news_sound u_sound (
    .clk, .rst_n, .sel(d_sel[D_SOUND]), .we(d_we), .addr(d_addr[2:0]), .wd(d_wd[7:0]),
    .rd(d_rd[D_SOUND][7:0]), .ack(d_ack[D_SOUND]), .irq(irq_sound),
    .beep(beep && beep_len != 8'd0), .beep_high(!bell_low), .aud_l(snd_l), .aud_r(snd_r)
  );

  logic signed [15:0] snd_l, snd_r, cd_l, cd_r;
  news_mix u_mix (.clk, .cd_att(cfg_cdvol), .snd_l, .snd_r, .cd_l, .cd_r, .aud_l, .aud_r);
  assign d_rd[D_SOUND][15:8] = 8'd0;

  news_rtc62421 u_rtc (
    .clk, .por_n, .rst_n, .sel(d_sel[D_RTC]), .we(d_we), .addr(d_addr[3:0]), .wd(d_wd[7:0]),
    .rd(d_rd[D_RTC][7:0]), .ack(d_ack[D_RTC]), .h_rtc(rtc)
  );
  assign d_rd[D_RTC][15:8] = 8'd0;

  // ======================================================== ID ROM
  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] idrom [256];
  logic [7:0] id_q;
  logic       id_ack, id_rd;
  always_ff @(posedge clk) begin
    if (idrom_we) idrom[idrom_addr] <= idrom_data;
    id_q <= idrom[d_addr[7:0]];
  end
  always_ff @(posedge clk) begin
    id_rd  <= rst_n && d_sel[D_IDROM] && !id_rd && !id_ack;
    id_ack <= rst_n && id_rd;
  end
  assign d_rd[D_IDROM]  = {8'd0, id_q};
  assign d_ack[D_IDROM] = id_ack;

  // ======================================================== SCC
  // PCLK and RTxC are 4.9152 MHz: 768 / 15625 of 100 MHz.
  // Justification: (reg-a) the fraction carried between clocks.
  logic [13:0] pfrac;
  logic       pclk, pclk_lo;
  always_ff @(posedge clk) begin
    pclk    <= pfrac >= 14'(15625 - PCLK_NUM);
    pclk_lo <= pfrac >= 14'd7500 && pfrac < 14'(7500 + PCLK_NUM);
    if (!rst_n)                             pfrac <= 14'd0;
    else if (pfrac >= 14'(15625 - PCLK_NUM))  pfrac <= pfrac - 14'(15625 - PCLK_NUM);
    else                                    pfrac <= pfrac + 14'(PCLK_NUM);
  end

  // Interrupt acknowledge: RR2 of channel B, the vector with the pending
  // source in it, read through the register pointer. c_ptr follows the
  // pointer; one that software had set is read off first and set again.
  typedef enum logic [2:0] {V_IDLE, V_FLUSH, V_PTR, V_READ, V_BACK, V_DONE} vec_e;
  vec_e       vst;
  logic [2:0] vnext;
  logic [3:0] c_ptr, v_ptr;
  logic       scc_sel, scc_we, scc_ch, scc_dat, scc_rdy, v_act, v_gap;
  logic [7:0] scc_wd, scc_rd, v_vec;
  logic [1:0] scc_txd, scc_rts_n, scc_dtr_n;
  logic [7:0] scc_dbg;
  logic       scc_drdy;

  assign v_act = vst != V_IDLE && vst != V_DONE;
  always_comb begin
    scc_sel = d_sel[D_SCC] && !d_addr[2];
    scc_we  = d_we;
    scc_ch  = d_addr[1];
    scc_dat = d_addr[0];
    scc_wd  = d_wd[7:0];
    if (v_act) begin
      scc_sel = !v_gap;
      scc_we  = vst == V_PTR || vst == V_BACK;
      scc_ch  = 1'b0;
      scc_dat = 1'b0;
      scc_wd  = vst == V_PTR ? 8'h02 : {4'd0, v_ptr[3], v_ptr[2:0]};
    end
  end

  always_comb begin
    unique case (vst)
      V_FLUSH: vnext = V_PTR;
      V_PTR:   vnext = V_READ;
      V_READ:  vnext = v_ptr != 4'd0 ? V_BACK : V_DONE;
      default: vnext = V_DONE;
    endcase
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      vst   <= V_IDLE;
      v_gap <= 1'b0;
      c_ptr <= 4'd0;
    end else begin
      v_gap <= v_act && scc_rdy;
      if (vst == V_IDLE) begin
        if (d_sel[D_SCC] && d_addr[2]) vst <= c_ptr != 4'd0 ? V_FLUSH : V_PTR;
      end else if (vst == V_DONE) vst <= V_IDLE;
      else if (scc_rdy) vst <= vec_e'(vnext);

      if (scc_rdy && scc_sel && !scc_ch && !scc_dat)
        c_ptr <= (scc_we && c_ptr == 4'd0) ? {scc_wd[5:3] == 3'd1, scc_wd[2:0]} : 4'd0;
    end
  end
  always_ff @(posedge clk) begin
    if (vst == V_IDLE) v_ptr <= c_ptr;
    if (vst == V_READ && scc_rdy) v_vec <= scc_rd;
  end

  kmin_scc u_scc (
    .clk, .hw_reset(!rst_n), .pclk_rise(pclk),
    .sel(scc_sel), .we(scc_we), .ch(scc_ch), .dat(scc_dat), .wd(scc_wd), .rdy(scc_rdy), .rd(scc_rd),
    .irq(irq_scc), .dbg_int(scc_dbg),
    .dsel(1'b0), .dwe(1'b0), .ddat(1'b0), .dwd(8'd0), .drdy(scc_drdy),
    .rxd({ser_rxd, 1'b1}), .cts_n({!ser_cts, 1'b1}), .dcd_n(2'b01),
    .rxc_rise({2{pclk}}), .rxc_fall({2{pclk_lo}}),
    .txd(scc_txd), .rts_n(scc_rts_n), .dtr_n(scc_dtr_n)
  );
  assign d_rd[D_SCC]  = {8'd0, vst == V_DONE ? v_vec : scc_rd};
  assign d_ack[D_SCC] = vst == V_DONE || (vst == V_IDLE && scc_rdy);

  always_ff @(posedge clk) begin
    ser_txd <= scc_txd[1];
    ser_rts <= !scc_rts_n[1];
  end

  // ======================================================== LANCE
  // Its RAM: port a the processor, port b the chip. Data bits 15:8 are the
  // even byte. Byte swap (CSR3 bit 2, set on this machine) puts a buffer's
  // even bytes there too; without it they are in bits 7:0.
  logic        l_sel, l_ack, l_dreq, l_dwe, l_dbuf, l_dack, l_irq, bswp, rap3;
  logic [15:0] l_rd, l_dwd, l_drd;
  logic [23:0] l_da, l_dbs;
  logic        l_txv, l_txl, l_rxr;
  logic [7:0]  l_txd;
  logic        lr_ack, lr_rd, b_go, b_lane, l_drdq;
  logic [1:0]  a_we, b_we;
  logic [7:0]  b_wd [2];

  assign l_sel = d_sel[D_LANCE] && !l_ack;
  kmin_lance u_lance (
    .clk, .reset_n(rst_n),
    .sel(l_sel), .we(d_we), .rap_sel(d_addr[1]), .wd(d_wd), .rd(l_rd), .irq(l_irq),
    .dma_req(l_dreq), .dma_we(l_dwe), .dma_buf(l_dbuf), .dma_addr(l_da), .dma_bstart(l_dbs),
    .dma_wdata(l_dwd), .dma_ack(l_dack), .dma_err(1'b0), .dma_rdata(l_drd),
    .tx_valid(l_txv), .tx_data(l_txd), .tx_last(l_txl), .tx_abort(net_tx_abort), .tx_ready(net_tx_ready),
    .rx_valid(net_rx_valid), .rx_data(net_rx_data), .rx_last(net_rx_last), .rx_ready(l_rxr)
  );
  assign {net_tx_valid, net_tx_data, net_tx_last, net_rx_ready} = {l_txv, l_txd, l_txl, l_rxr};
  assign irq_lance = l_irq;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      l_ack <= 1'b0;
      rap3  <= 1'b0;
      bswp  <= 1'b0;
    end else begin
      l_ack <= l_sel;
      if (l_sel && d_we && d_addr[1]) rap3 <= d_wd[1:0] == 2'd3;
      if (l_sel && d_we && !d_addr[1] && rap3) bswp <= d_wd[2];
    end
  end
  logic [15:0] l_rdq;
  always_ff @(posedge clk) if (l_sel) l_rdq <= l_rd;
  assign d_rd[D_LANCE]  = l_rdq;
  assign d_ack[D_LANCE] = l_ack;

  // [1] = even byte, data bits 15:8
  assign a_we   = (d_sel[D_LRAM] && d_we && !lr_rd && !lr_ack) ? d_be : 2'b00;
  assign b_lane = !l_da[0] ^ !bswp;
  assign b_go   = l_dreq && !l_drdq && !l_dack;
  always_comb begin
    b_we    = (b_go && l_dwe) ? (l_dbuf ? (b_lane ? 2'b10 : 2'b01) : 2'b11) : 2'b00;
    b_wd[1] = l_dbuf ? l_dwd[7:0] : l_dwd[15:8];
    b_wd[0] = l_dwd[7:0];
  end
  always_ff @(posedge clk) begin
    lr_rd  <= rst_n && d_sel[D_LRAM] && !lr_rd && !lr_ack;
    lr_ack <= rst_n && lr_rd;
    l_drdq <= rst_n && b_go;
    l_dack <= rst_n && l_drdq;
  end

  logic [15:0] lr_a, lr_b;
  news_dpram8 #(.AW(13)) u_lram1 (.clk,
    .a_we(a_we[1]), .a_addr(d_addr[13:1]), .a_wd(d_wd[15:8]), .a_rd(lr_a[15:8]),
    .b_we(b_we[1]), .b_addr(l_da[13:1]), .b_wd(b_wd[1]), .b_rd(lr_b[15:8]));
  news_dpram8 #(.AW(13)) u_lram0 (.clk,
    .a_we(a_we[0]), .a_addr(d_addr[13:1]), .a_wd(d_wd[7:0]), .a_rd(lr_a[7:0]),
    .b_we(b_we[0]), .b_addr(l_da[13:1]), .b_wd(b_wd[0]), .b_rd(lr_b[7:0]));
  assign l_drd         = l_dbuf ? {8'd0, b_lane ? lr_b[15:8] : lr_b[7:0]} : lr_b;
  assign d_rd[D_LRAM]  = lr_a;
  assign d_ack[D_LRAM] = lr_ack;

  assign leds = {rst_n && !off, cpu_rst_n, iop_led, 2'b00, cpu_led};

  // ======================================================== storage, frame buffer
  logic [1:0]       sc_drq, sc_dack, sc_irq;
  logic [1:0][7:0]  sc_dwd, sc_drd;
  logic [1:0]       h_rst, h_bsy, h_sel, h_atn, h_ack;      // driven by the controllers
  logic [1:0][7:0]  h_db;
  logic [1:0]       dm_req, dm_we, dm_ack;
  logic [1:0][26:2] dm_addr;
  logic [1:0][3:0]  dm_be;
  logic [1:0][31:0] dm_wdata;
  logic             t_bsy, t_req, t_msg, t_cd, t_io;        // driven by the disks and the tape
  logic [7:0]       t_db;
  logic             k_bsy, k_req, k_msg, k_cd, k_io, q_bsy, q_req, q_msg, q_cd, q_io;
  logic [7:0]       k_db, q_db;
  assign {t_bsy, t_req, t_msg, t_cd, t_io} = {k_bsy, k_req, k_msg, k_cd, k_io} | {q_bsy, q_req, q_msg, q_cd, q_io};
  assign t_db = k_db | q_db;

  // Channel 0 has the disks and the tape; channel 1 goes to a connector with
  // nothing on it.
  genvar c;
  generate for (c = 0; c < 2; c++) begin : g_scsi
    news_cxd1180 u_scsi (
      .clk, .rst_n, .sel(d_sel[D_SCSI0 + c]), .we(d_we), .addr(d_addr[2:0]), .wd(d_wd[7:0]),
      .rd(d_rd[D_SCSI0 + c][7:0]), .ack(d_ack[D_SCSI0 + c]), .irq(sc_irq[c]),
      .drq(sc_drq[c]), .dack(sc_dack[c]), .dma_wd(sc_dwd[c]), .dma_rd(sc_drd[c]),
      .o_rst(h_rst[c]), .o_bsy(h_bsy[c]), .o_sel(h_sel[c]), .o_atn(h_atn[c]), .o_ack(h_ack[c]),
      .o_db(h_db[c]),
      .i_bsy(c == 0 && t_bsy), .i_req(c == 0 && t_req), .i_msg(c == 0 && t_msg),
      .i_cd(c == 0 && t_cd), .i_io(c == 0 && t_io), .i_db(c == 0 ? t_db : 8'd0)
    );
    assign d_rd[D_SCSI0 + c][15:8] = 8'd0;

    news_dmac0266 u_dmac (
      .clk, .rst_n, .sel(d_sel[D_DMA0 + c]), .we(d_we), .addr(d_addr[4:0]), .wd(d_wd[7:0]),
      .rd(d_rd[D_DMA0 + c][7:0]), .ack(d_ack[D_DMA0 + c]),
      .drq(sc_drq[c]), .dack(sc_dack[c]), .dma_wd(sc_dwd[c]), .dma_rd(sc_drd[c]),
      .irq_in(sc_irq[c]), .irq(irq_scsi[c]),
      .m_req(dm_req[c]), .m_we(dm_we[c]), .m_addr(dm_addr[c]), .m_be(dm_be[c]), .m_wdata(dm_wdata[c]),
      .m_ack(dm_ack[c]), .m_rdata(mem_rdata)
    );
    assign d_rd[D_DMA0 + c][15:8] = 8'd0;
  end endgenerate
  assign {d1_req, d0_req}     = dm_req;
  assign {d1_we, d0_we}       = dm_we;
  assign {d1_addr, d0_addr}   = dm_addr;
  assign {d1_be, d0_be}       = dm_be;
  assign {d1_wdata, d0_wdata} = dm_wdata;
  assign dm_ack               = {d1_ack, d0_ack};

  // images: 0 hard disk, 1 magneto-optical, 2 floppy, 3 CD-ROM, 4 tape
  logic [2:0][31:0] k_lba;
  logic [2:0][5:0]  k_cnt;
  logic [2:0]       k_rd, k_wr;
  logic [2:0][7:0]  k_din;
  news_disk u_disk (
    .clk, .por_n, .rst_n, .guard(cfg_guard), .held(disk_held),
    .i_rst(h_rst[0]), .i_bsy(h_bsy[0]), .i_sel(h_sel[0]), .i_atn(h_atn[0]), .i_ack(h_ack[0]), .i_db(h_db[0]),
    .o_bsy(k_bsy), .o_req(k_req), .o_msg(k_msg), .o_cd(k_cd), .o_io(k_io), .o_db(k_db),
    .img_mounted({img_mounted[3], img_mounted[1:0]}), .img_readonly, .img_size,
    .sd_lba(k_lba), .sd_blk_cnt(k_cnt), .sd_rd(k_rd), .sd_wr(k_wr),
    .sd_ack({sd_ack[3], sd_ack[1:0]}), .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din(k_din),
    .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din, .dk_busy, .dk_dout, .dk_dout_ready,
    .cd_l, .cd_r
  );
  assign {sd_lba[3], sd_lba[1:0]}           = k_lba;
  assign {sd_blk_cnt[3], sd_blk_cnt[1:0]}   = k_cnt;
  assign {sd_rd[3], sd_rd[1:0]}             = k_rd;
  assign {sd_wr[3], sd_wr[1:0]}             = k_wr;
  assign {sd_buff_din[3], sd_buff_din[1:0]} = k_din;

  news_tape u_tape (
    .clk, .por_n, .rst_n,
    .i_rst(h_rst[0]), .i_bsy(h_bsy[0]), .i_sel(h_sel[0]), .i_atn(h_atn[0]), .i_ack(h_ack[0]), .i_db(h_db[0]),
    .o_bsy(q_bsy), .o_req(q_req), .o_msg(q_msg), .o_cd(q_cd), .o_io(q_io), .o_db(q_db),
    .img_mounted(img_mounted[4]), .img_readonly, .img_size,
    .sd_lba(sd_lba[4]), .sd_blk_cnt(sd_blk_cnt[4]), .sd_rd(sd_rd[4]), .sd_wr(sd_wr[4]), .sd_ack(sd_ack[4]),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din(sd_buff_din[4])
  );

  news_fdc u_fdc (
    .clk, .por_n, .rst_n, .sel(d_sel[D_FDC]), .we(d_we), .dma(d_addr[8]), .addr(d_addr[2:0]),
    .wd(d_wd[7:0]), .rd(d_rd[D_FDC][7:0]), .ack(d_ack[D_FDC]), .irq(irq_fdc), .drq(drq_fdc),
    .img_mounted(img_mounted[2]), .img_readonly, .img_size,
    .sd_lba(sd_lba[2]), .sd_blk_cnt(sd_blk_cnt[2]), .sd_rd(sd_rd[2]), .sd_wr(sd_wr[2]), .sd_ack(sd_ack[2]),
    .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din(sd_buff_din[2])
  );
  assign d_rd[D_FDC][15:8] = 8'd0;

  // A board that is not fitted stays in reset and has no address.
  logic                   fit_m, fit_c, slot_c;
  logic [1:0]             f_ack, f_irq, f_hs, f_vs, f_de;       // [1] NWB-225A
  logic [1:0][15:0]       f_rd;
  logic [1:0][2:0][7:0]   f_rgb;
  logic                   m_req, m_we, c_req, p_color, c_under;
  logic [26:2]            m_addr, c_addr;
  logic [28:0]            c_daddr;
  logic [3:0]             m_be, m_burst;
  logic                   m_hold, c_pwr;
  logic [9:0]             m_xline, c_xline, m_line;
  logic [4:0]             m_x;
  logic                   m_twe, m_copy;
  logic [31:0]            m_td;
  logic [1:0]             m_dim;
  logic [7:0]             c_pa;
  logic [23:0]            c_pd;
  logic                   m_ext, c_ext, m_park, c_park, m_parked, c_parked, m_ovs, c_ovs;
  logic                   m_xvs, c_xvs, m_xhold, c_xhold, m_at, c_at, c_scan;
  logic                   c_pb, two_b;
  logic [1:0]             sw_mode, two_mode;

  // three boards: the NWB-512 on vid_*, both color boards behind the scaler
  assign dual   = cfg_dual != 2'd0 || cfg_three;
  assign fit_m  = !cfg_color || dual;
  assign fit_c  = cfg_color || dual;
  assign slot_c = dual ? d_slotc : cfg_color;

  // which board is where
  news_swap u_swap (
    .clk, .rst_n, .dual, .one_c(cfg_color), .want_c(cfg_hdmi || cfg_three),
    .m_vs(m_ovs), .c_vs(c_ovs), .m_parked, .c_parked, .m_park, .c_park, .m_ext, .c_ext,
    .m_at, .c_at, .m_xvs, .m_hold(m_xhold), .c_hold(c_xhold),
    .pix_ok, .vbl(fb_vbl), .vid_c(vid_color), .fb_mode(sw_mode)
  );
  news_cswap u_cswap (.clk, .rst_n, .on(cfg_two), .want_b(cfg_hdmi_b), .want_w(cfg_wide), .vbl(fb_vbl), .vid_b(two_b),
                      .fb_mode(two_mode), .fb_wide);
  assign fb_mode = cfg_two ? two_mode : sw_mode;

  // the rasters of the boards behind the scaler
  news_vtiming u_vtm (.clk, .on(dual), .mono(1'b1), .hold(m_xhold), .line(m_xline), .vs(m_xvs), .at(m_at));
  news_vtiming u_vtc (.clk, .on(dual), .mono(1'b0), .hold(c_xhold), .line(c_xline), .vs(c_xvs), .at(c_at));

  news_nwb512 u_fb (
    .clk, .clk_pix, .pix_en, .rst_n(rst_n && fit_m), .sel(d_sel[D_SLOT] && fit_m && !slot_c), .we(d_we), .addr(d_addr),
    .be(d_be), .wd(d_wd), .rd(f_rd[0]), .ack(f_ack[0]), .irq(f_irq[0]),
    .fs_req, .fs_addr, .fs_burst, .fs_ack,
    .fg_req(m_req), .fg_we(m_we), .fg_addr(m_addr), .fg_be(m_be), .fg_wdata, .fg_burst(m_burst),
    .fg_ack(fg_ack && !fg_own), .mem_last, .mem_rdata,
    .ext(m_ext), .ext_line(m_xline), .ext_vs(m_xvs), .park(m_park), .parked(m_parked), .own_vs(m_ovs), .copy(m_copy),
    .rot(cfg_rot), .rot_on(rot), .vesa(cfg_vesa), .fs_hold(m_hold),
    .tap_we(m_twe), .tap_line(m_line), .tap_x(m_x), .tap_data(m_td), .dim(m_dim),
    .ce_pix, .vid_hs(f_hs[0]), .vid_vs(f_vs[0]), .vid_de(f_de[0]),
    .vid_r(f_rgb[0][2]), .vid_g(f_rgb[0][1]), .vid_b(f_rgb[0][0])
  );

  // Justification: (reg-b) the scan-out wanted: on the video output, or
  // getting there.
  always_ff @(posedge clk) c_scan <= dual ? !c_ext || c_park : cfg_color;

  news_nwb225 u_fbc (
    .clk, .clk_pix, .por_n, .rst_n(rst_n && fit_c), .qpdm(cfg_c251 && !cfg_two), .both(cfg_two), .alt(two_b), .on(c_scan), .ext(c_ext), .ext_vs(c_xvs),
    .park(c_park), .parked(c_parked), .own_vs(c_ovs),
    .sel(d_sel[D_SLOT] && fit_c && slot_c), .we(d_we), .addr({d_a20, d_addr}), .be(d_be), .wd(d_wd),
    .rd(f_rd[1]), .ack(f_ack[1]), .nak(c_nak), .irq(f_irq[1]),
    .fg_req(c_req), .fg_addr(c_addr), .fg_ack(fg_ack && fg_own), .mem_rdata,
    .ddr_busy(fd_busy), .ddr_dout_ready(fd_dout_ready), .ddr_dout(fd_dout), .ddr_rd(fd_rd), .ddr_we(fd_we),
    .ddr_addr(c_daddr), .ddr_burst(fd_burst), .ddr_din(fd_din), .ddr_be(fd_be), .under(c_under),
    .pal_wr(c_pwr), .pal_b(c_pb), .pal_a(c_pa), .pal_d(c_pd),
    .vid_hs(f_hs[1]), .vid_vs(f_vs[1]), .vid_de(f_de[1]),
    .vid_r(f_rgb[1][2]), .vid_g(f_rgb[1][1]), .vid_b(f_rgb[1][0])
  );

  news_cmap u_cmap (.inter(cfg_two), .a(c_daddr), .p(fd_addr));

  assign d_rd[D_SLOT]  = f_rd[slot_c];
  assign d_ack[D_SLOT] = f_ack[slot_c];
  assign irq_slot      = dual ? |f_irq : f_irq[cfg_color];

  logic fg_own;
  news_fgshare u_fgs (.clk, .rst_n, .both(dual), .color(cfg_color), .m_req, .c_req, .own(fg_own));
  assign fg_req   = fg_own ? c_req  : m_req;
  assign fg_we    = !fg_own && m_we;
  assign fg_addr  = fg_own ? c_addr : m_addr;
  assign fg_be    = fg_own ? 4'hF   : m_be;
  assign fg_burst = fg_own ? 4'd1   : m_burst;

  news_sync u_p_color (.clk(clk_pix), .d(vid_color), .q(p_color));
  always_ff @(posedge clk_pix) begin
    {vid_hs, vid_vs, vid_de} <= {f_hs[p_color], f_vs[p_color], f_de[p_color]};
    {vid_r, vid_g, vid_b}    <= f_rgb[p_color];
  end

  // ------------------------------------------------------------ to the scaler
  news_monofb u_mf (
    .clk, .rst_n(por_n), .on(m_copy),
    .t_we(m_twe && m_copy), .t_line(m_line), .t_x(m_x), .t_data(m_td), .hold(m_hold),
    .ddr_we(mf_we), .ddr_addr(mf_addr), .ddr_burst(mf_burst), .ddr_din(mf_din), .ddr_busy(mf_busy)
  );

  news_fbpal u_pal (
    .clk, .rst_n(por_n), .mono(fb_mode == 2'd1), .color(fb_mode[1]), .alt(fb_mode == 2'd3), .wide(fb_wide), .dim(m_dim),
    .pwr(c_pwr), .pb(c_pb), .pa(c_pa), .pd(c_pd), .wr(fbp_wr), .a(fbp_a), .d(fbp_d)
  );

  logic unused;
  assign unused = ^{c_under, c_xline, ce_next, i_rmw, i_reset_out, o_ce, o_halted, o_pc, idx_div, pr_data, pr_strobe, bus_ifetch, bus_cached,
                    wb_berr, scc_txd[0], scc_rts_n[0], scc_dtr_n, scc_dbg, scc_drdy, l_da[23:14], l_dbs,
                    l_txv, l_txd, l_txl, l_rxr, tr_valid, tr_exc, tr_irq, tr_fpirq, tr_rd_we, tr_hi_we, tr_lo_we,
                    tr_md_start, tr_md_div, tr_md_done, tr_mem_re, tr_mem_we, tr_uncached, tr_cpcond0, tr_exc_code, tr_rd,
                    tr_random, tr_ip, tr_mem_be, tr_pc, tr_instr, tr_rd_data, tr_hi, tr_lo, tr_mem_addr, tr_mem_wdata,
                    tr_ld_data, tr_sr, tr_cause, tr_epc, tr_badvaddr, tr_entryhi, tr_entrylo, tr_index, tr_context,
                    h_rst[1], h_bsy[1], h_sel[1], h_atn[1], h_ack[1], h_db[1]};

endmodule
`default_nettype wire
