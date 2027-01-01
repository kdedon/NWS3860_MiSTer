// Both SCSI channels, the disks and the CD-ROM on channel 0 and the floppy
// controller, with bus rule checks. Image lanes: 0 disk, 1 MO, 2 floppy, 3 CD-ROM.
`default_nettype none

module tb_scsi #(
  parameter int BYTE_US = 2,
  parameter int RES_US  = 10,
  parameter int STEP_US = 20,
  parameter int POLL_US = 20
) (
  input  logic             clk,
  input  logic             por_n,
  input  logic             rst_n,
  input  logic             guard,
  output logic             held,
  // device select: 0/1 SCSI chip, 2/3 DMAC, 4 floppy; addr[8] = floppy DMA port
  input  logic [4:0]       sel,
  input  logic             we,
  input  logic [8:0]       addr,
  input  logic [7:0]       wd,
  output logic [4:0][7:0]  rd,
  output logic [4:0]       ack,
  output logic [1:0]       irq,
  output logic             firq,
  output logic             fdrq,
  output logic [1:0]       m_req,
  output logic [1:0]       m_we,
  output logic [1:0][24:0] m_addr,
  output logic [1:0][3:0]  m_be,
  output logic [1:0][31:0] m_wdata,
  input  logic [1:0]       m_ack,
  input  logic [31:0]      m_rdata,
  input  logic [3:0]       img_mounted,
  input  logic             img_readonly,
  input  logic [63:0]      img_size,
  output logic [3:0][31:0] sd_lba,
  output logic [3:0][5:0]  sd_blk_cnt,
  output logic [3:0]       sd_rd,
  output logic [3:0]       sd_wr,
  input  logic [3:0]       sd_ack,
  input  logic [13:0]      sd_buff_addr,
  input  logic [7:0]       sd_buff_dout,
  input  logic             sd_buff_wr,
  output logic [3:0][7:0]  sd_buff_din,
  output logic             dk_rd,
  output logic             dk_we,
  output logic [9:0]       dk_addr,
  output logic [7:0]       dk_burst,
  output logic [63:0]      dk_din,
  input  logic             dk_busy,
  input  logic [63:0]      dk_dout,
  input  logic             dk_dout_ready,
  output logic             sd_idle,
  output logic signed [15:0] cd_l,
  output logic signed [15:0] cd_r,
  output logic [2:0]       cd_st,        // the player
  output logic [18:0]      cd_pos,
  output logic             cd_fetch,     // a player access is under way
  output logic             at_commit,    // a write's part is complete: in this clock, or the next
  output logic             to_commit,
  output int               errors,
  output int               n_bytes,
  output int               n_sel [2]     // selections: BSY set after SEL, with SEL
);

  logic [1:0]      drq, dack, cirq, crst, cbsy, csel, catn, cack;
  logic [1:0][7:0] dwd, drd, cdb;
  logic            tbsy, treq, tmsg, tcd, tio;
  logic [7:0]      tdb;

  for (genvar i = 0; i < 2; i++) begin : g
    news_cxd1180 u_chip (.clk, .rst_n, .sel(sel[i]), .we, .addr(addr[2:0]), .wd, .rd(rd[i]), .ack(ack[i]),
      .irq(cirq[i]), .drq(drq[i]), .dack(dack[i]), .dma_wd(dwd[i]), .dma_rd(drd[i]),
      .o_rst(crst[i]), .o_bsy(cbsy[i]), .o_sel(csel[i]), .o_atn(catn[i]), .o_ack(cack[i]), .o_db(cdb[i]),
      .i_bsy(i == 0 && tbsy), .i_req(i == 0 && treq), .i_msg(i == 0 && tmsg), .i_cd(i == 0 && tcd),
      .i_io(i == 0 && tio), .i_db(i == 0 ? tdb : 8'h00));
    news_dmac0266 u_dmac (.clk, .rst_n, .sel(sel[2 + i]), .we, .addr(addr[4:0]), .wd, .rd(rd[2 + i]), .ack(ack[2 + i]),
      .drq(drq[i]), .dack(dack[i]), .dma_wd(dwd[i]), .dma_rd(drd[i]), .irq_in(cirq[i]), .irq(irq[i]),
      .m_req(m_req[i]), .m_we(m_we[i]), .m_addr(m_addr[i]), .m_be(m_be[i]), .m_wdata(m_wdata[i]),
      .m_ack(m_ack[i]), .m_rdata);
  end

  logic [2:0][31:0] k_lba;
  logic [2:0][5:0]  k_cnt;
  logic [2:0]       k_rd, k_wr;
  logic [2:0][7:0]  k_din;
  news_disk u_disk (.clk, .por_n, .rst_n, .guard, .held, .i_rst(crst[0]), .i_bsy(cbsy[0]), .i_sel(csel[0]), .i_atn(catn[0]),
    .i_ack(cack[0]), .i_db(cdb[0]), .o_bsy(tbsy), .o_req(treq), .o_msg(tmsg), .o_cd(tcd), .o_io(tio), .o_db(tdb),
    .img_mounted({img_mounted[3], img_mounted[1:0]}), .img_readonly, .img_size, .sd_lba(k_lba), .sd_blk_cnt(k_cnt),
    .sd_rd(k_rd), .sd_wr(k_wr), .sd_ack({sd_ack[3], sd_ack[1:0]}), .sd_buff_addr, .sd_buff_dout, .sd_buff_wr,
    .sd_buff_din(k_din), .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din, .dk_busy, .dk_dout, .dk_dout_ready,
    .cd_l, .cd_r);
  assign {sd_lba[3], sd_lba[1:0]}           = k_lba;
  assign {sd_blk_cnt[3], sd_blk_cnt[1:0]}   = k_cnt;
  assign {sd_rd[3], sd_rd[1:0]}             = k_rd;
  assign {sd_wr[3], sd_wr[1:0]}             = k_wr;
  assign {sd_buff_din[3], sd_buff_din[1:0]} = k_din;
  assign cd_st    = u_disk.pl_st;
  assign cd_pos   = u_disk.pl_pos;
  assign cd_fetch = u_disk.acc_pl && !u_disk.sd_idle;
  assign sd_idle = u_disk.sd_idle;
  assign at_commit = u_disk.st == 5'd10;
  assign to_commit = u_disk.st == 5'd9 && u_disk.byte_done && u_disk.blk && !u_disk.lst && u_disk.ptr + 16'd1 == u_disk.dlen;

  news_fdc #(.BYTE_US(BYTE_US), .RES_US(RES_US), .STEP_US(STEP_US), .POLL_US(POLL_US)) u_fdc (
    .clk, .por_n, .rst_n, .sel(sel[4]), .we, .dma(addr[8]), .addr(addr[2:0]), .wd, .rd(rd[4]), .ack(ack[4]),
    .irq(firq), .drq(fdrq), .img_mounted(img_mounted[2]), .img_readonly, .img_size, .sd_lba(sd_lba[2]),
    .sd_blk_cnt(sd_blk_cnt[2]), .sd_rd(sd_rd[2]), .sd_wr(sd_wr[2]), .sd_ack(sd_ack[2]), .sd_buff_addr,
    .sd_buff_dout, .sd_buff_wr, .sd_buff_din(sd_buff_din[2]));

  // ------------------------------------------------------------ checks
  logic            p_ok, p_req, p_ack, p_bsy;
  logic [2:0]      p_ph;
  logic [3:0]      p_rd, p_wr, p_sack, p_mnt;
  logic [7:0]      p_db, p_cdb;
  logic [1:0]      p_mreq, p_mack, p_drq, p_dack;
  logic [1:0][61:0] p_m;
  logic [3:0][31:0] p_lba;
  // arbitration and selection: BSY stays up until the driver clears its own
  // BSY bit, then SEL stays up until the target answers
  logic            a_hold, a_wait, a_bit, a_late, icr_wr, p_csel;
  assign icr_wr = sel[0] && we && addr[2:0] == 3'd1 && ack[0];
  initial begin
    errors  = 0;
    n_bytes = 0;
    n_sel   = '{0, 0};
  end
  `define CHK(cond_, text_) if (!(cond_)) begin $display("%0d %s", $time, text_); errors <= errors + 1; end
  // the DDR3 path's terms: pre and post are held until done or again, through a reset too
  logic d_pre, d_post, d_end;
  always_ff @(posedge clk) begin
    d_pre  <= u_disk.u_ddr.pre;
    d_post <= u_disk.u_ddr.post;
    d_end  <= u_disk.u_ddr.done || u_disk.u_ddr.again;
    if (por_n) begin
      if (d_pre && !u_disk.u_ddr.pre)   `CHK(d_end, "DDR3 path: pre let go before done")
      if (d_post && !u_disk.u_ddr.post) `CHK(d_end, "DDR3 path: post let go before done")
    end
  end
  always_ff @(posedge clk) begin
    p_ok   <= rst_n && por_n && !crst[0];
    p_req  <= treq;
    p_ack  <= cack[0];
    p_bsy  <= tbsy;
    p_ph   <= {tmsg, tcd, tio};
    p_db   <= tdb;
    p_cdb  <= cdb[0];
    p_rd   <= sd_rd;
    p_wr   <= sd_wr;
    p_sack <= sd_ack;
    p_mnt  <= img_mounted;
    p_lba  <= sd_lba;
    p_mreq <= m_req;
    p_mack <= m_ack;
    p_drq  <= drq;
    p_dack <= dack;
    for (int i = 0; i < 2; i++) p_m[i] <= {m_we[i], m_addr[i], m_be[i], m_we[i] ? m_wdata[i] : 32'd0};
    if (p_ok && rst_n && !crst[0]) begin
      if (treq && !p_req) begin
        n_bytes <= n_bytes + 1;
        `CHK(!cack[0] && !p_ack, "REQ rises while ACK is up")
        `CHK(tbsy && p_bsy, "REQ without BSY")
        `CHK(p_ph == {tmsg, tcd, tio}, "phase changes with REQ")
        if (tio) `CHK(p_db == tdb, "data changes with REQ")
      end
      if (!treq && p_req) `CHK(p_ack, "REQ falls before ACK")
      if (p_req || p_ack) `CHK(p_ph == {tmsg, tcd, tio}, "phase changes inside a handshake")
      if (p_req && treq && tio) `CHK(p_db == tdb, "data changes while REQ")
      if (cack[0] && !p_ack) begin
        `CHK(treq, "ACK without REQ")
        if (!tio) `CHK(p_cdb == cdb[0], "output data changes with ACK")
      end
      if (cack[0] && p_ack && treq && !tio) `CHK(p_cdb == cdb[0], "output data changes while ACK")
    end
    p_csel <= csel[0];
    if (!rst_n || crst[0]) begin
      {a_hold, a_wait, a_bit, a_late} <= 4'b0;
    end else begin
      if (cbsy[0] && !a_hold && !a_wait) a_hold <= 1'b1;
      if (a_hold) begin
        if (icr_wr && wd[3]) a_bit <= 1'b1;
        if (icr_wr && !wd[3] && wd[2]) a_late <= !a_bit;
        if (icr_wr && !wd[3] && a_bit) begin
          {a_hold, a_wait, a_bit, a_late} <= 4'b0100;
          n_sel[a_late ? 0 : 1] <= n_sel[a_late ? 0 : 1] + 1;
          `CHK(csel[0], "BSY released without SEL")
        end else `CHK(cbsy[0], "gap in BSY before selection")
        `CHK(csel[0] || !p_csel, "gap in SEL")
      end
      if (a_wait) begin
        if (tbsy || (icr_wr && wd == 8'h00)) a_wait <= 1'b0;
        else `CHK(csel[0], "bus free during selection")
      end
    end
    for (int i = 0; i < 2; i++) begin
      if (p_ok && rst_n && p_mreq[i] && !p_mack[i])
        `CHK(m_req[i] && p_m[i] == {m_we[i], m_addr[i], m_be[i], m_we[i] ? m_wdata[i] : 32'd0}, "memory request moves")
      if (p_ok && rst_n && dack[i]) `CHK(p_drq[i] && !p_dack[i], "DMA acknowledge without request")
    end
    for (int i = 0; i < 4; i++) if (por_n) begin
      // a request goes at its ack, or at once with a new image
      if ((p_rd[i] && !sd_rd[i]) || (p_wr[i] && !sd_wr[i])) `CHK(p_sack[i] || p_mnt[i], "image request dropped")
      if (p_mnt[i] && !p_sack[i]) `CHK(!sd_rd[i] && !sd_wr[i], "image request stays after a new image")
      if ((p_rd[i] || p_wr[i]) && !p_sack[i]) `CHK(p_lba[i] == sd_lba[i], "image request moves")
      `CHK(!(sd_rd[i] && sd_wr[i]), "image read and write together")
    end
    if (por_n) begin
      `CHK($onehot0({sd_rd[3], sd_rd[1:0], sd_wr[3], sd_wr[1:0]}), "two disks at once")
      `CHK(!sd_wr[3], "a write to the CD-ROM")
    end
  end

endmodule
`default_nettype wire
