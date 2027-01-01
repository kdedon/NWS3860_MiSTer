// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Three SCSI targets on one bus: ID 0 hard disk, ID 4 magneto-optical disk,
// ID 6 CD-ROM drive (Sony CDU-541). One target engine serves them all. The
// hard disk answers only with an image; the CD-ROM drive from its first disc
// until power-off; the MO drive from its first disk until a machine reset
// finds it empty.
//
//   selection -> MESSAGE OUT while ATN -> COMMAND -> DATA -> STATUS
//             -> MESSAGE IN (command complete) -> bus free
//
//   REQ  __/~~~\_______/~~    data and phase are steady before REQ;
//   ACK  ____/~~~~\_______    the phase changes only while both are low
//
// The target never disconnects. ATN is honoured between any two bytes.
// Data goes through a 4 KB buffer, up to 8 blocks per image access. A read
// starts sending while the image data still arrives; a write reports its
// status after the last block has been accepted.
//
// The blocks move through DDR3 (kmin_scsi_ddr) with a Main that knows how,
// else as bytes during sd_ack.
//
// A Main that could not read the image says so through DDR3: the READ ends
// with CHECK CONDITION, MEDIUM ERROR, 11h, the sense valid with the first
// block of that access. The blocks before it are sent. Writes always end
// GOOD: Main keeps a write the card refuses and tries it again.
//
// Image state and image accesses survive rst_n: a command waits for an
// access that an earlier reset left running.
//
// A new image (or none) during a command ends it with CHECK CONDITION, UNIT
// ATTENTION, before it asks for more. Its access is dropped unless Main has
// acknowledged it: a Main that switches the file first would serve it from
// the new image.
//
// A new MO or CD-ROM image is a medium change: the next command but INQUIRY
// and REQUEST SENSE ends with UNIT ATTENTION, 28. An MO change counts only
// after the drive's first command since the machine's reset. An empty MO
// drive answers NOT READY, 0A (no disk).
//
// With guard, a new image (or none) for the hard disk after a data command
// since the machine's reset holds it until that reset: held stops the
// processors, and the disk answers INQUIRY and REQUEST SENSE, everything
// else with NOT READY, 3A. The MO and the CD-ROM are never held.
//
// The CD-ROM's image is a disc of 2048-byte sectors in 512-byte blocks,
// with two windows above it:
//   C000_0000  the TOC: 0 first track, 1 last track, 2 mode of the data
//              tracks; track k (1-99) at 4k, the lead-out at 400:
//              {ADR/control, frame[23:0]}
//   8000_0000  frame f, 2352 bytes raw, at block 8000_0000 + 5f
// Blocks are 512 (as NEWS-OS has it), 1024 or 2048 bytes of the sectors, or
// 2336 or 2340 bytes of the raw frames, chosen by MODE SELECT. Its audio is
// played by news_cdda. Replies that need the TOC are made in the buffer
// first: the TOC is read to E00h, the reply is written from 0.
`default_nettype none

module news_disk #(
  parameter int CLK_MHZ = 100
) (
  input  logic             clk,
  input  logic             por_n,
  input  logic             rst_n,
  input  logic             guard,
  output logic             held,

  // SCSI bus, 1 = asserted
  input  logic             i_rst,
  input  logic             i_bsy,
  input  logic             i_sel,
  input  logic             i_atn,
  input  logic             i_ack,
  input  logic [7:0]       i_db,
  output logic             o_bsy,
  output logic             o_req,
  output logic             o_msg,
  output logic             o_cd,
  output logic             o_io,
  output logic [7:0]       o_db,

  // images: 0 hard disk, 1 magneto-optical, 2 CD-ROM
  input  logic [2:0]       img_mounted,
  input  logic             img_readonly,
  input  logic [63:0]      img_size,
  output logic [2:0][31:0] sd_lba,
  output logic [2:0][5:0]  sd_blk_cnt,
  output logic [2:0]       sd_rd,
  output logic [2:0]       sd_wr,
  input  logic [2:0]       sd_ack,
  input  logic [13:0]      sd_buff_addr,
  input  logic [7:0]       sd_buff_dout,
  input  logic             sd_buff_wr,
  output logic [2:0][7:0]  sd_buff_din,

  // DDR3: 64-bit words of the disks' area
  output logic             dk_rd,
  output logic             dk_we,
  output logic [9:0]       dk_addr,
  output logic [7:0]       dk_burst,
  output logic [63:0]      dk_din,
  input  logic             dk_busy,
  input  logic [63:0]      dk_dout,
  input  logic             dk_dout_ready,

  // the CD-ROM drive's audio output
  output logic signed [15:0] cd_l,
  output logic signed [15:0] cd_r
);

  // ------------------------------------------------------------ fixed replies
  localparam logic [8*28-1:0] HD_NAME = "SEAGATE ST41520N        1.00";
  localparam logic [8*28-1:0] MO_NAME = "SONY    SMO-C501        1.00";
  localparam logic [8*28-1:0] CD_NAME = "SONY    CD-ROM CDU-541  1.0a";
  localparam logic [31:0]     BIG_BLOCKS = 32'd2711908;       // 2099 * 17 * 76
  localparam logic [1:0]      T_HD = 2'd0, T_MO = 2'd1, T_CD = 2'd2;
  localparam logic [31:0]     W_RAW = 32'h8000_0000, W_TOC = 32'hC000_0000;
  localparam logic [11:0]     TOC_AT = 12'hE00;

  // 000 INQUIRY disk, 040 INQUIRY MO, 080 INQUIRY CD-ROM, then mode pages
  // 8 4 3 2 1 0: 100 any disk, 180 the 1.3 GB disk, 200 MO
  (* ramstyle = "M10K" *) logic [7:0] rom [1024];
  initial begin
    for (int i = 0; i < 1024; i++) rom[i] = 8'h00;
    for (int i = 0; i < 2; i++) begin
      rom[64*i + 2] = 8'h05;
      rom[64*i + 3] = 8'h01;
      rom[64*i + 4] = 8'd52;
    end
    rom[128] = 8'h05;  rom[129] = 8'h80;  rom[130] = 8'h01;  rom[131] = 8'h01;  rom[132] = 8'd31;
    for (int i = 0; i < 28; i++) begin
      rom[8 + i]   = HD_NAME[8*(27 - i) +: 8];
      rom[72 + i]  = MO_NAME[8*(27 - i) +: 8];
      rom[136 + i] = CD_NAME[8*(27 - i) +: 8];
    end
    for (int i = 256; i < 640; i += 128) begin
      rom[i]      = 8'h08;  rom[i + 1]  = 8'h0A;                        // caching
      rom[i + 12] = 8'h84;  rom[i + 13] = 8'h16;                        // geometry
      rom[i + 36] = 8'h83;  rom[i + 37] = 8'h16;  rom[i + 48] = 8'h02;  // format, 512 bytes
      rom[i + 60] = 8'h02;  rom[i + 61] = 8'h0E;                        // disconnect
      rom[i + 76] = 8'h01;  rom[i + 77] = 8'h0A;  rom[i + 78] = 8'h26;  // error recovery
      rom[i + 88] = 8'h80;  rom[i + 89] = 8'h02;                        // unit attention
    end
    // heads, rpm; tracks per volume, sectors per track; cylinders
    rom[273] = 8'd16;  rom[288] = 8'h0E;  rom[289] = 8'h10;  rom[303] = 8'd64;
    rom[401] = 8'd17;  rom[416] = 8'h0E;  rom[417] = 8'h10;  rom[431] = 8'd76;
    rom[422] = 8'h8B;  rom[423] = 8'h63;  rom[399] = 8'h08;  rom[400] = 8'h33;
    rom[529] = 8'd1;   rom[544] = 8'h09;  rom[545] = 8'h60;  rom[559] = 8'd31;
    rom[550] = 8'h48;  rom[551] = 8'hF6;  rom[527] = 8'h48;  rom[528] = 8'hF6;
  end

  // ------------------------------------------------------------ image state
  // Justification: (reg-a) valid only with the mount pulse, so kept here;
  // the drive is cabled once it has had a disc; a disc came since the last
  // command (unit attention).
  logic [2:0]       present;
  logic [1:0]       wprot;
  logic [2:0][31:0] blocks;
  logic             big, cd_on, ua;
  logic             cd_eject, ua_clr;         // from the commands
  logic             cd_mnt_q;                 // the mount pulse lasts some clocks
  always_ff @(posedge clk) cd_mnt_q <= img_mounted[2];
  always_ff @(posedge clk) begin
    if (!por_n) begin
      present <= 3'b000;
      wprot   <= 2'b00;
      big     <= 1'b0;
      cd_on   <= 1'b0;
      ua      <= 1'b0;
    end else begin
      if (ua_clr)   ua         <= 1'b0;
      if (cd_eject) present[2] <= 1'b0;
      for (int i = 0; i < 3; i++) if (img_mounted[i]) begin
        present[i] <= img_size[40:9] != 32'd0;
        blocks[i]  <= img_size[40:9];
      end
      for (int i = 0; i < 2; i++) if (img_mounted[i]) wprot[i] <= img_readonly;
      if (img_mounted[0]) big <= img_size[40:9] == BIG_BLOCKS;
      if (img_mounted[2] && img_size[40:9] != 32'd0) cd_on <= 1'b1;
      if (img_mounted[2] && !cd_mnt_q && img_size[40:9] != 32'd0) ua <= 1'b1;
    end
  end

  // ------------------------------------------------------------ bus engine
  localparam int DLY_W = $clog2(CLK_MHZ / 2 + 1);
  localparam logic [DLY_W-1:0] D_PHASE = DLY_W'(CLK_MHZ / 2);    // 500 ns
  localparam logic [DLY_W-1:0] D_BYTE  = DLY_W'(4);              // covers the reply ROM

  typedef enum logic [4:0] {
    S_FREE, S_SEL, S_CMD, S_DEC0, S_DEC1, S_DEC2, S_DEC3, S_PREP, S_DIN, S_DOUT, S_COMMIT, S_NEXT,
    S_STAT, S_MSGI, S_MSGO, S_REJ, S_OFF, S_TOC, S_BLD, S_MSEL
  } state_e;
  typedef enum logic [1:0] {H_SET, H_REQ, H_ACK} hs_e;
  typedef enum logic [2:0] {R_INQ, R_SNS, R_CAP, R_MODE, R_DIAG, R_DEF} reply_e;
  typedef enum logic [3:0] {
    N_NONE, N_OPCODE, N_RANGE, N_FIELD, N_LUN, N_WPROT, N_CHANGE, N_NREADY, N_PARAM, N_PREVENT, N_MODE,
    N_NODISK, N_RDERR
  } sense_e;
  typedef enum logic [1:0] {M_FIRST, M_LEN, M_REST} msg_e;
  typedef enum logic [2:0] {K_NONE, K_TOC, K_POS, K_MODE, K_PLAY} cdk_e;

  state_e           st, ret;
  hs_e              hs;
  reply_e           kind;
  msg_e             mst;
  sense_e           sns [3];      // sense of the last command, per target
  sense_e           sns_q;        // reported by REQUEST SENSE
  logic [31:0]      sns_lba [3];  // the block of a read error, per target
  logic [31:0]      sns_lba_q;
  logic [DLY_W-1:0] dly;
  logic [2:0]       phase, phase_q;
  logic [1:0]       tgt;
  logic             xfer, avail, byte_done, chk, blk, bld, wr, lst, rej, idn, sd_idle, sd_w, rst, arrived;
  logic [2:0]       id_lun, lun;
  logic [7:0]       din, op, b1, b6, mlen;
  logic [31:0]      lba;
  logic [15:0]      len, ptr, dlen;
  logic [32:0]      sum;
  logic [12:0]      got;
  logic [6:0]       pg_off, pg_len;
  logic             pg_ok, rw, over, sd_start, swp, t_go;
  logic [7:0]       buf_q, rom_q, reply, reply_q;

  assign rst = !rst_n || i_rst;

  // {MSG, C/D, I/O}
  always_comb begin
    xfer  = 1'b1;
    phase = phase_q;
    unique case (st)
      S_CMD:         phase = 3'b010;
      S_DIN:         phase = 3'b001;
      S_DOUT:        phase = 3'b000;
      S_STAT:        phase = 3'b011;
      S_MSGO:        phase = 3'b110;
      S_MSGI, S_REJ: phase = 3'b111;
      default:       xfer  = 1'b0;
    endcase
  end

  always_comb begin
    unique case (st)
      S_DIN:   avail = !blk || arrived;
      S_CMD:   avail = sd_idle;
      S_STAT:  avail = !(sd_w && !sd_idle);    // a write cut short by a new image
      default: avail = 1'b1;
    endcase
  end

  // Justification: (reg-b) also gives buf_q its clock before REQ; dly covers
  // the clock after ptr moves.
  always_ff @(posedge clk) arrived <= ptr[12:0] < got;

  assign byte_done = xfer && hs == H_ACK && !i_ack;

  always_ff @(posedge clk) begin
    if (rst || st == S_FREE) begin
      hs      <= H_SET;
      dly     <= D_PHASE;
      phase_q <= 3'b000;
    end else begin
      phase_q <= phase;
      if (phase != phase_q || !xfer || st == S_SEL) dly <= D_PHASE;
      else if (byte_done)                           dly <= D_BYTE;
      else if (dly != '0)                           dly <= dly - 1'b1;
      unique case (hs)
        H_SET: if (xfer && avail && phase == phase_q && dly == '0 && !i_ack && (!i_atn || st == S_MSGO)) hs <= H_REQ;
        H_REQ: if (i_ack)  hs <= H_ACK;
        H_ACK: if (!i_ack) hs <= H_SET;
        default:           hs <= H_SET;
      endcase
    end
    if (hs == H_REQ && i_ack) din <= i_db;
  end

  assign o_bsy = st != S_FREE && st != S_OFF;
  assign o_req = hs == H_REQ && o_bsy;
  assign {o_msg, o_cd, o_io} = phase_q;
  always_comb begin
    o_db = 8'h00;
    if (phase_q[0]) begin
      unique case (st)
        S_DIN:   o_db = blk || bld ? buf_q : reply_q;
        S_STAT:  o_db = {6'd0, chk, 1'b0};
        S_REJ:   o_db = 8'h07;
        default: o_db = 8'h00;
      endcase
    end
  end

  // ------------------------------------------------------------ CD-ROM settings
  // Justification: (reg-a) the block length (0 512, 1 1024, 2 2048, 3 2336,
  // 4 2340), removal prevented, page 01's DCR, page 0E's ports; back to
  // their defaults with a reset.
  logic [2:0]       bsc;
  logic             prevent, dcr;
  logic [3:0][1:0]  psel;
  logic [3:0][7:0]  pvol;
  logic [1:0]       cu;           // blocks of the sectors: 512 << cu
  logic             craw;         // blocks of the raw frames
  logic [11:0]      cbs;          // bytes in a block
  logic [4:0]       roff;         // where a raw block begins in the frame
  logic [31:0]      ccap;         // blocks on the disc
  always_comb begin
    cu   = bsc == 3'd1 ? 2'd1 : bsc == 3'd2 ? 2'd2 : 2'd0;
    craw = bsc >= 3'd3;
    unique case (bsc)
      3'd1:    cbs = 12'd1024;
      3'd2:    cbs = 12'd2048;
      3'd3:    cbs = 12'd2336;
      3'd4:    cbs = 12'd2340;
      default: cbs = 12'd512;
    endcase
    roff = bsc == 3'd4 ? 5'd12 : 5'd16;
    ccap = craw ? blocks[2] >> 2 : blocks[2] >> cu;
  end

  // Justification: (reg-a) the MO drive answers; it has had a command since
  // the machine's reset; a disk came since (unit attention).
  logic mo_mnt_q, mo_live, mo_seen, mo_ua, mo_ua_clr;
  always_ff @(posedge clk) mo_mnt_q <= img_mounted[1];
  always_ff @(posedge clk) begin
    if (!por_n)                                       mo_live <= 1'b0;
    else if (img_mounted[1] && img_size[40:9] != 32'd0) mo_live <= 1'b1;
    else if (!rst_n && !present[1])                   mo_live <= 1'b0;
  end
  always_ff @(posedge clk) begin
    if (!rst_n)                          mo_seen <= 1'b0;
    else if (st == S_SEL && tgt == T_MO) mo_seen <= 1'b1;
  end
  always_ff @(posedge clk) begin
    if (!rst_n)                             mo_ua <= 1'b0;
    else if (img_mounted[1] && !mo_mnt_q)   mo_ua <= mo_seen && img_size[40:9] != 32'd0;
    else if (mo_ua_clr)                     mo_ua <= 1'b0;
  end

  // ------------------------------------------------------------ commands
  // Justification: (reg-b) the IDs on the bus a clock early, off the path
  // into st; the ID is steady long before the initiator lets BSY go.
  logic       sel_hit;
  logic [1:0] sel_tgt;
  always_ff @(posedge clk) begin
    sel_hit <= (i_db[0] && (present[0] || held)) || (i_db[4] && mo_live) || (i_db[6] && cd_on);
    sel_tgt <= i_db[0] && (present[0] || held) ? T_HD : i_db[4] && mo_live ? T_MO : T_CD;
  end

  logic [1:0]  eu;                // this command's target: cu, or 0
  logic        eraw;
  logic [31:0] cap;
  logic [3:0]  chunk, nblk;       // blocks of the command, of the image, in one access
  logic [3:0]  umax;
  assign eu    = tgt == T_CD ? cu : 2'd0;
  assign eraw  = tgt == T_CD && craw;
  assign cap   = tgt == T_CD ? ccap : blocks[tgt];
  assign lun   = idn ? id_lun : b1[7:5];
  assign umax  = eraw ? 4'd1 : 4'd8 >> eu;
  assign chunk = len > {12'd0, umax} ? umax : len[3:0];
  assign nblk  = eraw ? 4'd5 : chunk << eu;
  assign rw    = op == 8'h08 || op == 8'h28 || op == 8'h0A || op == 8'h2A || op == 8'h2E;

  // page code is in byte 2 of the command
  always_comb begin
    pg_ok  = 1'b1;
    pg_off = 7'd0;
    pg_len = 7'd12;
    unique case (lba[13:8])
      6'h00:   begin pg_off = 7'd88; pg_len = 7'd4;  end
      6'h01:   begin pg_off = 7'd76; pg_len = 7'd12; end
      6'h02:   begin pg_off = 7'd60; pg_len = 7'd16; end
      6'h03:   begin pg_off = 7'd36; pg_len = 7'd24; end
      6'h04:   begin pg_off = 7'd12; pg_len = 7'd24; end
      6'h08:   begin pg_off = 7'd0;  pg_len = 7'd12; end
      6'h3F:   begin pg_off = 7'd0;  pg_len = 7'd92; end
      default: pg_ok = 1'b0;
    endcase
  end

  // what to do with a command: reply of a given size, list to drop, or status
  logic         d_in, d_out;
  reply_e       d_kind;
  sense_e       d_err;
  cdk_e         d_cdk;
  logic [15:0]  d_size, d_alloc, size_q, alloc_q;
  always_comb begin
    d_in    = 1'b0;
    d_out   = 1'b0;
    d_kind  = R_INQ;
    d_err   = N_NONE;
    d_cdk   = K_NONE;
    d_size  = 16'd0;
    d_alloc = len;
    if (tgt != T_CD) begin
      unique case (op)
        8'h00, 8'h01, 8'h16, 8'h17, 8'h1B, 8'h1E, 8'h35: ;
        8'h03: begin
          d_in    = 1'b1;
          d_kind  = R_SNS;
          d_size  = 16'd18;
          d_alloc = len == 16'd0 ? 16'd4 : len;
        end
        8'h04: begin
          d_out  = b1[4];
          d_size = 16'd4;
          if (wprot[tgt[0]]) d_err = N_WPROT;
        end
        8'h07: begin
          d_out  = 1'b1;
          d_size = 16'd4;
          if (wprot[tgt[0]]) d_err = N_WPROT;
        end
        8'h08, 8'h28, 8'h0B, 8'h2B: if (over) d_err = N_RANGE;
        8'h2F: begin
          if (b1[1])     d_err = N_FIELD;
          else if (over) d_err = N_RANGE;
        end
        8'h0A, 8'h2A, 8'h2E: begin
          if (wprot[tgt[0]]) d_err = N_WPROT;
          else if (over)     d_err = N_RANGE;
        end
        8'h12: begin
          d_in   = 1'b1;
          d_size = 16'd56;
        end
        8'h15: begin
          d_out  = 1'b1;
          d_size = len;
        end
        8'h1D: begin
          d_out  = 1'b1;
          d_size = {lba[7:0], len[7:0]};
        end
        8'h1A: begin
          d_in   = 1'b1;
          d_kind = R_MODE;
          d_size = {9'd0, pg_len} + 16'd12;
          if (!pg_ok) d_err = N_FIELD;
        end
        8'h1C: begin
          d_in    = 1'b1;
          d_kind  = R_DIAG;
          d_size  = 16'd7;
          d_alloc = {lba[7:0], len[7:0]};
        end
        8'h25: begin
          d_in    = 1'b1;
          d_kind  = R_CAP;
          d_size  = 16'd8;
          d_alloc = 16'd8;
        end
        8'h37: begin
          d_in   = 1'b1;
          d_kind = R_DEF;
          d_size = 16'd4;
        end
        default: d_err = N_OPCODE;
      endcase
      if (tgt == T_MO && op != 8'h03 && op != 8'h12) begin
        if (mo_ua)            d_err = N_CHANGE;
        else if (!present[1]) d_err = N_NODISK;
      end
    end else begin
      unique case (op)
        8'h00, 8'h1E, 8'hC5, 8'h4B: ;
        8'h1B: if (len[1] && !len[0] && prevent) d_err = N_PREVENT;
        8'hC0: if (prevent) d_err = N_PREVENT;
        8'h03: begin
          d_in    = 1'b1;
          d_kind  = R_SNS;
          d_size  = 16'd18;
          d_alloc = len == 16'd0 ? 16'd4 : len;
        end
        8'h12: begin
          d_in   = 1'b1;
          d_size = 16'd36;
        end
        8'h15: begin
          d_out  = 1'b1;
          d_size = len;
        end
        8'h1A: begin
          d_cdk = K_MODE;
          if (lba[13:8] != 6'h00 && lba[13:8] != 6'h01 && lba[13:8] != 6'h0E && lba[13:8] != 6'h3F) d_err = N_FIELD;
        end
        8'h25: begin
          d_in    = 1'b1;
          d_kind  = R_CAP;
          d_size  = 16'd8;
          d_alloc = 16'd8;
        end
        8'h08, 8'h28, 8'h0B, 8'h2B: if (over) d_err = N_RANGE;
        8'hC1, 8'h43: d_cdk = K_TOC;
        8'hC2, 8'hC4: d_cdk = K_POS;
        8'h42: begin
          d_cdk = K_POS;
          if (lba[30] && (lba[23:16] == 8'd0 || lba[23:16] > 8'd3)) d_err = N_FIELD;
        end
        8'hC3, 8'h44: begin
          d_cdk = K_POS;
          if (over) d_err = N_RANGE;
        end
        8'hC6, 8'hC7, 8'hC8, 8'h45, 8'h47, 8'h48: d_cdk = K_PLAY;
        default: d_err = N_OPCODE;
      endcase
      if (op != 8'h03 && op != 8'h12) begin
        if (ua)               d_err = N_CHANGE;
        else if (!present[2]) d_err = N_NREADY;
      end
    end
    if (lun != 3'd0 && op != 8'h03 && op != 8'h12) d_err = N_LUN;
    if (held && tgt == T_HD && op != 8'h03 && op != 8'h12) d_err = N_NREADY;
  end

  // Justification: (reg-a) the hard disk has had a data command since the
  // machine's reset; held, a new image after that with guard, until the
  // reset.
  logic used, use_ev;
  assign use_ev = st == S_DEC3 && tgt == T_HD && (rw || op == 8'h2F || op == 8'h04 || op == 8'h07);
  always_ff @(posedge clk) begin
    if (!rst_n)      used <= 1'b0;
    else if (use_ev) used <= 1'b1;
  end
  always_ff @(posedge clk) begin
    if (!rst_n)                                           held <= 1'b0;
    else if (guard && img_mounted[0] && (used || use_ev)) held <= 1'b1;
  end

  // Justification: (reg-b) op, lba and len are steady from S_DEC1 on, so in
  // S_DEC3 these equal d_size and d_alloc.
  always_ff @(posedge clk) begin
    size_q  <= d_size;
    alloc_q <= d_alloc;
  end

  // the CD-ROM's immediate actions, in S_DEC3 without an error
  logic act, p_pause, p_resume, p_stop, p_seen;
  logic b_go, b_fin, b_play;
  sense_e b_err;
  logic [15:0] b_size;
  logic [18:0] b_start, b_end;
  assign act      = st == S_DEC3 && tgt == T_CD && d_err == N_NONE;
  assign ua_clr   = (st == S_DEC3 && tgt == T_CD && d_err == N_CHANGE) ||
                    (st == S_STAT && tgt == T_CD && sns[2] == N_CHANGE);
  assign mo_ua_clr = (st == S_DEC3 && tgt == T_MO && d_err == N_CHANGE) ||
                     (st == S_STAT && byte_done && tgt == T_MO && sns[1] == N_CHANGE);
  assign cd_eject = act && ((op == 8'h1B && len[1] && !len[0]) || op == 8'hC0);
  assign p_pause  = act && ((op == 8'hC5 && b1[4]) || (op == 8'h4B && !len[0]));
  assign p_resume = act && ((op == 8'hC5 && !b1[4]) || (op == 8'h4B && len[0]));
  assign p_stop   = (act && ((op == 8'h1B && !len[0]) || op == 8'hC0 || rw)) || img_mounted[2];
  assign b_go     = act && d_cdk != K_NONE && (toc_ok || d_cdk == K_MODE);

  always_ff @(posedge clk) begin
    if (rst) begin
      bsc     <= 3'd0;
      prevent <= 1'b0;
      dcr     <= 1'b0;
      psel    <= {2'd0, 2'd0, 2'd2, 2'd1};
      pvol    <= {8'h00, 8'h00, 8'hFF, 8'hFF};
    end else begin
      if (act && op == 8'h1E) prevent <= len[0];
      if (st == S_MSEL && !(ms_hasbl && !ms_blok)) begin
        if (ms_hasbl) bsc <= ms_bsc;
        if (ms_has01) dcr <= ms_dcr;
        if (ms_has0e) begin
          psel <= ms_sel;
          pvol <= ms_vol;
        end
      end
    end
  end

  // TOC in the buffer: gone with a new disc or any data through the buffer
  logic toc_ok;
  always_ff @(posedge clk) begin
    if (!por_n || img_mounted[2] || st == S_PREP)        toc_ok <= 1'b0;
    else if (st == S_TOC && t_go && sd_idle && !swp)     toc_ok <= 1'b1;
  end

  // MODE SELECT's list, for the CD-ROM
  logic [15:0]      ms_pp, ms_at;       // next page, this page
  logic [5:0]       ms_code;
  logic [7:0]       ms_bdl;
  logic [23:0]      ms_bl;
  logic             ms_hasbl, ms_has01, ms_has0e, ms_blok, ms_dcr;
  logic [2:0]       ms_bsc;
  logic [3:0][1:0]  ms_sel;
  logic [3:0][7:0]  ms_vol;
  logic [15:0]      ms_q;
  assign ms_q = ptr - ms_at;
  always_comb begin
    ms_blok = 1'b1;
    ms_bsc  = 3'd0;
    unique case (ms_bl)
      24'd512:  ms_bsc = 3'd0;
      24'd1024: ms_bsc = 3'd1;
      24'd2048: ms_bsc = 3'd2;
      24'd2336: ms_bsc = 3'd3;
      24'd2340: ms_bsc = 3'd4;
      default:  ms_blok = 1'b0;
    endcase
  end
  always_ff @(posedge clk) begin
    if (st == S_DEC3) begin
      {ms_hasbl, ms_has01, ms_has0e} <= 3'b000;
      ms_pp   <= 16'd4;
      ms_at   <= 16'hFFF0;
      ms_code <= 6'h00;
      ms_sel  <= psel;
      ms_vol  <= pvol;
    end else if (st == S_DOUT && byte_done && tgt == T_CD && !blk) begin
      if (ptr == 16'd3) begin
        ms_bdl <= din;
        ms_pp  <= 16'd4 + {8'd0, din};
      end
      if (ms_bdl >= 8'd8 && ptr >= 16'd9 && ptr <= 16'd11) begin
        ms_bl <= {ms_bl[15:0], din};
        if (ptr == 16'd11) ms_hasbl <= 1'b1;
      end
      if (ptr == ms_pp && ptr > 16'd3) begin
        ms_code <= din[5:0];
        ms_at   <= ptr;
      end
      if (ptr == ms_at + 16'd1) ms_pp <= ms_at + 16'd2 + {8'd0, din};
      if (ms_code == 6'h01 && ms_q == 16'd2) begin
        ms_dcr   <= din[0];
        ms_has01 <= 1'b1;
      end
      if (ms_code == 6'h0E && ms_q >= 16'd8 && ms_q <= 16'd15) begin
        if (!ms_q[0]) ms_sel[ms_q[2:1]] <= din[1:0];
        else          ms_vol[ms_q[2:1]] <= din;
        if (ms_q == 16'd15) ms_has0e <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      st  <= S_FREE;
      sns[0] <= N_NONE; sns[1] <= N_NONE; sns[2] <= N_NONE;
    end else begin
      unique case (st)
        S_FREE: begin
          swp  <= 1'b0;
          ptr  <= 16'd0;
          chk  <= 1'b0;
          blk  <= 1'b0;
          bld  <= 1'b0;
          lst  <= 1'b0;
          rej  <= 1'b0;
          idn  <= 1'b0;
          t_go <= 1'b0;
          mst  <= M_FIRST;
          ret  <= S_CMD;
          if (i_sel && !i_bsy && sel_hit) begin
            tgt <= sel_tgt;
            st  <= S_SEL;
          end
        end

        S_SEL: if (!i_sel) st <= S_CMD;

        // the command's fields: lba and len in the order both formats share
        S_CMD: if (byte_done) begin
          ptr <= ptr + 16'd1;
          unique case (ptr[3:0])
            4'd0: begin
              op  <= din;
              len <= 16'd0;
            end
            4'd1: begin
              b1  <= din;
              lba <= {27'd0, din[4:0]};
            end
            4'd2, 4'd3: lba <= {lba[23:0], din};
            4'd4: begin
              if (op[7:5] == 3'd0) len <= {8'd0, din};
              else                 lba <= {lba[23:0], din};
            end
            4'd5:       if (op[7:5] != 3'd0) lba <= {lba[23:0], din};
            4'd6:       b6 <= din;
            4'd7, 4'd8: len <= {len[7:0], din};
            default: ;
          endcase
          if (ptr[3:0] == (op[7:5] == 3'd5 ? 4'd11 :
                           (op[7:5] == 3'd1 || op[7:5] == 3'd2 || op[7:5] == 3'd7 ||
                            (op[7:5] == 3'd6 && tgt == T_CD)) ? 4'd9 : 4'd5))
            st <= S_DEC0;
        end

        S_DEC0: begin
          sns_q     <= sns[tgt];
          sns_lba_q <= sns_lba[tgt];
          wr    <= op == 8'h0A || op == 8'h2A || op == 8'h2E;
          if (op[7:5] == 3'd0 && rw && len == 16'd0) len <= 16'd256;
          st <= S_DEC1;
        end

        S_DEC1: begin
          sum <= op == 8'h25                  ? {1'b0, cap} - 33'd1 :
                 (op == 8'h0B || op == 8'h2B || op == 8'hC3 || op == 8'h44) ? {1'b0, lba} + 33'd1 :
                                                {1'b0, lba} + {17'd0, len};
          st  <= S_DEC2;
        end

        S_DEC2: begin
          over <= sum > {1'b0, cap};
          st   <= S_DEC3;
        end

        S_DEC3: begin
          ptr      <= 16'd0;
          kind     <= d_kind;
          sns[tgt] <= d_err;
          dlen     <= (d_in && alloc_q < size_q) ? alloc_q : size_q;
          lst      <= op == 8'h04 || op == 8'h07;
          chk      <= d_err != N_NONE;
          if (d_err != N_NONE)                        st <= S_STAT;
          else if (tgt == T_CD && d_cdk != K_NONE)    st <= b_go ? S_BLD : S_TOC;
          else if (rw && len != 16'd0)                st <= S_PREP;
          else if (d_in && alloc_q != 16'd0)          st <= S_DIN;
          else if (d_out && size_q != 16'd0)          st <= S_DOUT;
          else                                        st <= S_STAT;
        end

        // the TOC into the buffer, then the command again
        S_TOC: begin
          if (swp) begin
            chk      <= 1'b1;
            sns[tgt] <= N_CHANGE;
            st       <= S_STAT;
          end else if (!t_go) begin
            if (sd_idle) t_go <= 1'b1;
          end else if (sd_idle) begin
            t_go <= 1'b0;
            st   <= S_DEC1;
          end
        end

        // a reply made in the buffer, or an audio command carried out
        S_BLD: if (b_fin) begin
          ptr <= 16'd0;
          bld <= 1'b1;
          if (swp || b_err != N_NONE) begin
            chk      <= 1'b1;
            sns[tgt] <= swp ? N_CHANGE : b_err;
            st       <= S_STAT;
          end else begin
            dlen <= len < b_size ? len : b_size;
            st   <= b_size == 16'd0 || len == 16'd0 ? S_STAT : S_DIN;
          end
        end

        // up to 8 blocks at a time; a raw block is a frame
        S_PREP: begin
          blk  <= 1'b1;
          ptr  <= eraw ? {11'd0, roff} : 16'd0;
          dlen <= eraw ? {11'd0, roff} + {4'd0, cbs} : {3'd0, nblk, 9'd0};
          if (sd_idle) st <= wr ? S_DOUT : S_DIN;
        end

        S_DIN: if (byte_done) begin
          ptr <= ptr + 16'd1;
          if (ptr + 16'd1 == dlen) st <= blk ? S_NEXT : S_STAT;
        end else if (blk && a_bad && sd_idle) begin
          chk          <= 1'b1;
          sns[tgt]     <= N_RDERR;
          sns_lba[tgt] <= lba;
          st           <= S_STAT;
        end

        S_DOUT: if (byte_done) begin
          ptr <= ptr + 16'd1;
          if (lst && ptr == 16'd2) lba[7:0] <= din;
          if (lst && ptr == 16'd3) begin
            lst  <= 1'b0;
            dlen <= {lba[7:0], din} + 16'd4;
            if ({lba[7:0], din} == 16'd0) st <= S_STAT;
          end else if (ptr + 16'd1 == dlen) st <= blk ? S_COMMIT : tgt == T_CD ? S_MSEL : S_STAT;
        end

        S_MSEL: begin
          if (ms_hasbl && !ms_blok) begin
            chk      <= 1'b1;
            sns[tgt] <= N_PARAM;
          end
          st <= S_STAT;
        end

        // until the image side takes the chunk: a CD-DA frame may be on its way
        S_COMMIT: if (sd_idle) st <= S_NEXT;

        S_NEXT: if (sd_idle) begin
          lba <= lba + {28'd0, chunk};
          len <= len - {12'd0, chunk};
          st  <= len == {12'd0, chunk} ? S_STAT : S_PREP;
        end

        S_STAT: if (byte_done) st <= S_MSGI;
        S_MSGI: if (byte_done) st <= S_OFF;
        S_REJ:  if (byte_done) st <= ret;

        S_MSGO: if (byte_done) begin
          unique case (mst)
            M_LEN: begin
              mlen <= din;
              mst  <= M_REST;
            end
            M_REST: begin
              mlen <= mlen - 8'd1;
              if (mlen == 8'd1) mst <= M_FIRST;
            end
            default: begin
              if (din[7]) begin
                idn    <= 1'b1;
                id_lun <= din[2:0];
              end else if (din == 8'h01) begin
                mst <= M_LEN;
                rej <= 1'b1;
              end else if (din != 8'h05 && din != 8'h07 && din != 8'h08) rej <= 1'b1;
            end
          endcase
          if (!i_atn) begin
            mst <= M_FIRST;
            rej <= 1'b0;
            st  <= rej || (mst == M_FIRST && !din[7] && din != 8'h05 && din != 8'h07 && din != 8'h08) ? S_REJ : ret;
          end
          // ABORT, BUS DEVICE RESET
          if (mst == M_FIRST && (din == 8'h06 || din == 8'h0C)) st <= S_OFF;
        end

        S_OFF:   st <= S_FREE;
        default: st <= S_FREE;
      endcase

      if (st != S_FREE && img_mounted[tgt]) swp <= 1'b1;
      // a new image: no more accesses, status between two bytes
      if (swp && blk && (st == S_PREP || st == S_COMMIT || (st == S_NEXT && sd_idle) ||
                         ((st == S_DIN || st == S_DOUT) && (byte_done || (hs == H_SET && (dly != '0 || !avail)))))) begin
        chk      <= 1'b1;
        sns[tgt] <= N_CHANGE;
        st       <= S_STAT;
      end

      // ATN between bytes: take the message, then carry on
      if (xfer && st != S_MSGO && hs == H_SET && !i_ack && i_atn && phase == phase_q && dly == '0) begin
        if (st != S_REJ) ret <= st;
        st <= S_MSGO;
      end
    end
  end

  // ------------------------------------------------------------ replies
  logic [9:0]  rom_a;
  logic [6:0]  pg_pos;
  logic [31:0] bc;
  logic [11:0] bsz;
  assign bc     = blocks[tgt];
  assign bsz    = tgt == T_CD ? cbs : 12'd512;
  assign pg_pos = pg_off + ptr[6:0] - 7'd12;
  assign rom_a  = kind == R_INQ ? {2'b00, tgt, ptr[5:0]}
                                : {tgt == T_MO ? 3'd4 : big ? 3'd3 : 3'd2, pg_pos};
  always_ff @(posedge clk) rom_q <= rom[rom_a];

  always_comb begin
    reply = 8'h00;
    unique case (kind)
      R_INQ: reply = ptr[5:0] == 6'd0 && lun != 3'd0 ? 8'h7F : rom_q;
      R_SNS: begin
        unique case (ptr[4:0])
          5'd0:    reply = sns_q == N_RDERR ? 8'hF0 : 8'h70;
          5'd2:    reply = sns_q == N_NONE ? 8'h00 : sns_q == N_WPROT ? 8'h07 : sns_q == N_CHANGE ? 8'h06 :
                           sns_q == N_NREADY || sns_q == N_NODISK ? 8'h02 :
                           sns_q == N_RDERR ? 8'h03 : 8'h05;
          5'd3:    reply = sns_q == N_RDERR ? sns_lba_q[31:24] : 8'h00;
          5'd4:    reply = sns_q == N_RDERR ? sns_lba_q[23:16] : 8'h00;
          5'd5:    reply = sns_q == N_RDERR ? sns_lba_q[15:8]  : 8'h00;
          5'd6:    reply = sns_q == N_RDERR ? sns_lba_q[7:0]   : 8'h00;
          5'd7:    reply = 8'h0A;
          5'd12: begin
            unique case (sns_q)
              N_OPCODE:  reply = 8'h20;
              N_RANGE:   reply = 8'h21;
              N_FIELD:   reply = 8'h24;
              N_LUN:     reply = 8'h25;
              N_PARAM:   reply = 8'h26;
              N_WPROT:   reply = 8'h27;
              N_CHANGE:  reply = 8'h28;
              N_NREADY:  reply = 8'h3A;
              N_NODISK:  reply = 8'h0A;
              N_PREVENT: reply = 8'h53;
              N_MODE:    reply = 8'h64;
              N_RDERR:   reply = 8'h11;
              default:   reply = 8'h00;
            endcase
          end
          5'd13:   reply = sns_q == N_PREVENT ? 8'h02 : 8'h00;
          default: reply = 8'h00;
        endcase
      end
      R_CAP: begin
        unique case (ptr[2:0])
          3'd0:    reply = sum[31:24];
          3'd1:    reply = sum[23:16];
          3'd2:    reply = sum[15:8];
          3'd3:    reply = sum[7:0];
          3'd6:    reply = {4'd0, bsz[11:8]};
          3'd7:    reply = bsz[7:0];
          default: reply = 8'h00;
        endcase
      end
      R_MODE: begin
        unique case (ptr[6:0])
          7'd0:    reply = {1'b0, pg_len} + 8'd11;
          7'd2:    reply = {wprot[tgt[0]], 7'd0};
          7'd3:    reply = 8'h08;
          7'd5:    reply = bc[23:16];
          7'd6:    reply = bc[15:8];
          7'd7:    reply = bc[7:0];
          7'd10:   reply = 8'h02;
          7'd1, 7'd4, 7'd8, 7'd9, 7'd11: reply = 8'h00;
          default: begin
            reply = rom_q;
            // 16 heads of 64 sectors: cylinders, then tracks
            if (tgt == T_HD && !big) begin
              unique case (pg_pos)
                7'd14:   reply = {2'd0, bc[31:26]};
                7'd15:   reply = bc[25:18];
                7'd16:   reply = bc[17:10];
                7'd38:   reply = bc[21:14];
                7'd39:   reply = bc[13:6];
                default: ;
              endcase
            end
          end
        endcase
      end
      R_DIAG:  reply = ptr[2:0] == 3'd1 ? 8'h06 : 8'h00;
      R_DEF:   reply = ptr[1:0] == 2'd1 ? {3'd0, lba[28:24]} : 8'h00;
      default: reply = 8'h00;
    endcase
  end
  // Justification: (reg-b) the reply mux stays out of the bus read path.
  always_ff @(posedge clk) reply_q <= reply;

  // ------------------------------------------------------------ CD-ROM replies made in the buffer
  //   header of the TOC (and lead-out, for a scan); for a scan each track
  //   from the first to the last; then conversions to time; then bytes
  typedef enum logic [3:0] {
    B_IDLE, B_RD, B_HDR, B_LO, B_SCAN, B_PASS, B_TENT, B_CV, B_TWR, B_THDR, B_PCV, B_WR, B_PLAY, B_FIN
  } bst_e;
  bst_e        bst, b_ret, c_ret;
  logic [2:0]  rj;
  logic [11:0] r_base, br_a, bw_a;
  logic [31:0] w32;
  logic        bw_we;
  logic [7:0]  bw_d, wi, wn;
  logic [7:0]  t_first, t_last, t_mode, k, tk_end, strk;
  logic [18:0] lo, spos, s_start, s_dlim, s_end, pstart, pend;
  logic [7:0]  s_trk;
  logic [3:0]  s_ctl;
  logic        s_dlf, s_found, bytrk, msf, cv_step, pass2, tcv;
  logic [11:0] wo;                // where the next TOC entry goes
  logic [19:0] cv_x;
  logic [6:0]  cv_m, a_m, r_m;
  logic [5:0]  cv_s, a_s, r_s;
  logic [6:0]  a_f, r_f;
  logic [3:0]  ci;
  logic [2:0]  pst;
  cdk_e        bk;

  // frames of a block address and back, in this drive's blocks
  function automatic logic [31:0] units(input logic [18:0] f);
    units = craw ? {13'd0, f} : {13'd0, f} << (2'd2 - cu);
  endfunction
  function automatic logic [18:0] frames(input logic [31:0] b);
    logic [31:0] x;
    x = craw ? b : b >> (2'd2 - cu);
    frames = x[31:19] != 13'd0 ? 19'h7FFFF : x[18:0];
  endfunction
  // M:S:F as frames, from three bytes: M * 4500 + S * 75 + F
  function automatic logic [21:0] msf_x(input logic [23:0] t);
    msf_x = ({14'd0, t[23:16]} << 12) + ({14'd0, t[23:16]} << 8) + ({14'd0, t[23:16]} << 7) +
            ({14'd0, t[23:16]} << 4) + ({14'd0, t[23:16]} << 2) +
            ({14'd0, t[15:8]} << 6) + ({14'd0, t[15:8]} << 3) + ({14'd0, t[15:8]} << 1) + {14'd0, t[15:8]} +
            {14'd0, t[7:0]};
  endfunction
  // less 150, within 19 bits
  function automatic logic [18:0] msf_fr(input logic [21:0] x);
    msf_fr = x < 22'd150 ? 19'd0 : x - 22'd150 > 22'h7FFFF ? 19'h7FFFF : 19'(x - 22'd150);
  endfunction

  // Justification: (reg-b) a command's start and end frames, from op, lba,
  // b6 and len in two steps: the sums of M:S:F, then the limits. These are
  // steady from S_DEC1 on, so the frames are ready in S_DEC3 with b_go.
  logic        f_msf;
  logic [21:0] fs_x, fe_x;
  logic [18:0] f_start, f_end;
  assign f_msf = op == 8'hC7 || op == 8'h47;
  always_ff @(posedge clk) begin
    fs_x    <= msf_x(lba[23:0]);
    fe_x    <= msf_x({b6, len});
    f_start <= f_msf ? msf_fr(fs_x) : frames(lba);
    f_end   <= f_msf ? msf_fr(fe_x) :
               frames(lba + {16'd0, len} + (craw ? 32'd0 : (32'd1 << (2'd2 - cu)) - 32'd1));
  end

  logic [18:0] e_lba;
  logic [3:0]  e_ctl;
  logic        aft, cur;
  logic [31:0] a_u, r_u;
  logic [20:0] r_uq;
  logic [7:0]  sony_st, scsi_st, h_mode;
  assign e_lba = w32[18:0];
  assign e_ctl = w32[27:24];
  assign cur   = bytrk ? k == strk : e_lba <= spos;
  assign aft   = bytrk ? k > strk  : e_lba > spos;
  assign a_u   = units(spos);
  // Justification: (reg-b) the relative time off the path into the buffer;
  // spos and s_start are last set in B_SCAN, two clocks or more before B_WR.
  // units() shifts 19 bits by 2 at most.
  logic [20:0] r_un;
  assign r_un  = 21'(units(spos >= s_start ? spos - s_start : 19'd0));
  always_ff @(posedge clk) r_uq <= r_un;
  assign r_u   = {11'd0, r_uq};
  assign h_mode = s_ctl[2] ? t_mode : 8'd0;
  always_comb begin
    unique case (pst)
      3'd1:    begin sony_st = 8'd0; scsi_st = 8'h11; end
      3'd2:    begin sony_st = 8'd1; scsi_st = 8'h12; end
      3'd3:    begin sony_st = 8'd3; scsi_st = 8'h13; end
      3'd4:    begin sony_st = 8'd4; scsi_st = 8'h14; end
      default: begin sony_st = 8'd5; scsi_st = 8'h15; end
    endcase
  end

  // a byte of a reply made at once
  logic [4:0]  mq;
  logic [15:0] mpg;
  logic [7:0]  mode_n;
  assign mode_n = lba[13:8] == 6'h01 ? 8'd20 : lba[13:8] == 6'h0E ? 8'd28 : lba[13:8] == 6'h3F ? 8'd36 : 8'd12;
  function automatic logic [7:0] p0e(input logic [3:0] q);
    unique case (q)
      4'd0:    p0e = 8'h0E;
      4'd1:    p0e = 8'h0E;
      4'd2:    p0e = 8'h04;
      4'd8, 4'd10, 4'd12, 4'd14: p0e = {6'd0, psel[q[2:1]]};
      4'd9, 4'd11, 4'd13, 4'd15: p0e = pvol[q[2:1]];
      default: p0e = 8'h00;
    endcase
  endfunction
  function automatic logic [7:0] b32(input logic [31:0] v, input logic [1:0] i);
    unique case (i)
      2'd0:    b32 = v[31:24];
      2'd1:    b32 = v[23:16];
      2'd2:    b32 = v[15:8];
      default: b32 = v[7:0];
    endcase
  endfunction
  always_comb begin
    bw_d = 8'h00;
    mq   = wi[4:0] - 5'd12;
    mpg  = 16'd0;
    if (bst == B_TWR) begin
      // a TOC entry, the C1 form or the SCSI-2 one
      if (op == 8'hC1) begin
        unique case (wi[2:0])
          3'd0:    bw_d = k == 8'd100 ? 8'hAA : k;
          3'd1:    bw_d = {4'h1, e_ctl};
          default: bw_d = b32(units(e_lba), 2'(wi[2:0] - 3'd2));
        endcase
      end else begin
        unique case (wi[2:0])
          3'd1:    bw_d = {4'h1, e_ctl};
          3'd2:    bw_d = k == 8'd100 ? 8'hAA : k;
          3'd4:    bw_d = msf ? 8'h00 : b32(units(e_lba), 2'd0);
          3'd5:    bw_d = msf ? {1'b0, a_m} : b32(units(e_lba), 2'd1);
          3'd6:    bw_d = msf ? {2'b0, a_s} : b32(units(e_lba), 2'd2);
          3'd7:    bw_d = msf ? {1'b0, a_f} : b32(units(e_lba), 2'd3);
          default: bw_d = 8'h00;
        endcase
      end
    end else if (bst == B_THDR) begin
      mpg = {4'd0, wo} - 16'd2;
      unique case (wi[1:0])
        2'd0:    bw_d = mpg[15:8];
        2'd1:    bw_d = mpg[7:0];
        2'd2:    bw_d = t_first;
        default: bw_d = t_last;
      endcase
    end else if (bk == K_MODE) begin
      if (wi < 8'd12) begin
        unique case (wi[3:0])
          4'd0:    bw_d = mode_n - 8'd1;
          4'd2:    bw_d = 8'h80;
          4'd3:    bw_d = 8'h08;
          4'd10:   bw_d = {4'd0, cbs[11:8]};
          4'd11:   bw_d = cbs[7:0];
          default: bw_d = 8'h00;
        endcase
      end else if (lba[13:8] == 6'h0E) bw_d = p0e(mq[3:0]);
      else if (lba[13:8] == 6'h3F && mq >= 5'd8) bw_d = p0e(4'(mq - 5'd8));
      else begin
        unique case (mq[2:0])
          3'd0:    bw_d = 8'h01;
          3'd1:    bw_d = 8'h06;
          3'd2:    bw_d = {7'd0, dcr};
          3'd3:    bw_d = 8'h01;
          default: bw_d = 8'h00;
        endcase
      end
    end else begin
      unique case (op)
        8'hC2: begin
          unique case (wi[3:0])
            4'd0:    bw_d = {4'h1, s_ctl};
            4'd1:    bw_d = s_trk;
            4'd2:    bw_d = 8'd1;
            4'd3:    bw_d = r_u[23:16];
            4'd4:    bw_d = r_u[15:8];
            4'd5:    bw_d = r_u[7:0];
            4'd6:    bw_d = a_u[23:16];
            4'd7:    bw_d = a_u[15:8];
            default: bw_d = a_u[7:0];
          endcase
        end
        8'hC4: begin
          mpg = {8'd0, wi} - 16'd10;
          if (wi >= 8'd10) bw_d = wi[0] ? pvol[mpg[2:1]] : {6'd0, psel[mpg[2:1]]};
          else begin
            unique case (wi[3:0])
              4'd3:    bw_d = 8'd14;
              4'd4:    bw_d = sony_st;
              4'd5:    bw_d = {4'h1, s_ctl};
              4'd6, 4'd7, 4'd8, 4'd9: bw_d = b32(a_u, 2'(wi[3:0] - 4'd6));
              default: bw_d = 8'h00;
            endcase
          end
        end
        8'hC3: begin
          unique case (wi[1:0])
            2'd0:    bw_d = {1'b0, a_m};
            2'd1:    bw_d = {2'b0, a_s};
            2'd2:    bw_d = {1'b0, a_f};
            default: bw_d = h_mode;
          endcase
        end
        8'h44: begin
          unique case (wi[2:0])
            3'd0:    bw_d = h_mode;
            3'd4:    bw_d = msf ? 8'h00 : a_u[31:24];
            3'd5:    bw_d = msf ? {1'b0, a_m} : a_u[23:16];
            3'd6:    bw_d = msf ? {2'b0, a_s} : a_u[15:8];
            3'd7:    bw_d = msf ? {1'b0, a_f} : a_u[7:0];
            default: bw_d = 8'h00;
          endcase
        end
        default: begin       // 42
          unique case (wi)
            8'd1:    bw_d = scsi_st;
            8'd3:    bw_d = !lba[30] ? 8'd0 : lba[23:16] == 8'd1 ? 8'd12 : 8'd20;
            8'd4:    bw_d = lba[23:16];
            8'd5:    bw_d = lba[23:16] == 8'd1 ? {4'h1, s_ctl} : 8'h00;
            8'd6:    bw_d = lba[23:16] == 8'd1 ? s_trk : 8'h00;
            8'd7:    bw_d = lba[23:16] == 8'd1 ? 8'd1 : 8'h00;
            8'd8:    bw_d = lba[23:16] != 8'd1 ? 8'h00 : msf ? 8'h00 : a_u[31:24];
            8'd9:    bw_d = lba[23:16] != 8'd1 ? 8'h00 : msf ? {1'b0, a_m} : a_u[23:16];
            8'd10:   bw_d = lba[23:16] != 8'd1 ? 8'h00 : msf ? {2'b0, a_s} : a_u[15:8];
            8'd11:   bw_d = lba[23:16] != 8'd1 ? 8'h00 : msf ? {1'b0, a_f} : a_u[7:0];
            8'd12:   bw_d = lba[23:16] != 8'd1 ? 8'h00 : msf ? 8'h00 : r_u[31:24];
            8'd13:   bw_d = lba[23:16] != 8'd1 ? 8'h00 : msf ? {1'b0, r_m} : r_u[23:16];
            8'd14:   bw_d = lba[23:16] != 8'd1 ? 8'h00 : msf ? {2'b0, r_s} : r_u[15:8];
            8'd15:   bw_d = lba[23:16] != 8'd1 ? 8'h00 : msf ? {1'b0, r_f} : r_u[7:0];
            default: bw_d = 8'h00;
          endcase
        end
      endcase
    end
  end

  logic [6:0]  cv_mb;
  logic [5:0]  cv_sb;
  logic [19:0] cv_k;
  always_comb begin
    cv_mb = 7'd0;
    cv_sb = 6'd0;
    if (ci < 4'd7) begin
      cv_mb = 7'd1 << (3'd6 - ci[2:0]);
      cv_k  = 20'd4500 << (3'd6 - ci[2:0]);
    end else begin
      cv_sb = 6'd1 << (4'd12 - ci);
      cv_k  = 20'd75 << (4'd12 - ci);
    end
  end
  assign cv_step = cv_x >= cv_k;

  assign br_a  = r_base + {9'd0, rj};
  assign bw_we = bst == B_TWR || bst == B_THDR || bst == B_WR;
  assign bw_a  = bst == B_TWR ? wo + {4'd0, wi} : {4'd0, wi};
  assign b_fin = bst == B_FIN;

  always_ff @(posedge clk) begin
    b_play <= 1'b0;
    p_seen <= 1'b0;
    if (rst) bst <= B_IDLE;
    else begin
      unique case (bst)
        B_IDLE: if (b_go) begin
          bk     <= d_cdk;
          b_err  <= N_NONE;
          msf    <= b1[1];
          pst    <= pl_st;
          wi     <= 8'd0;
          wo     <= 12'd4;
          bytrk  <= op == 8'hC6 || op == 8'h48;
          strk   <= lba[15:8];
          spos   <= op == 8'hC3 || op == 8'h44 || op == 8'hC8 || op == 8'h45 || f_msf ? f_start : pl_pos;
          tcv    <= 1'b0;
          r_base <= TOC_AT;
          rj     <= 3'd0;
          b_ret  <= B_HDR;
          bst    <= d_cdk == K_MODE ? B_WR : B_RD;
          wn     <= mode_n;
        end

        // four bytes from r_base: each comes a clock after its address
        B_RD: begin
          rj <= rj + 3'd1;
          if (rj != 3'd0) w32 <= {w32[23:0], buf_q};
          if (rj == 3'd4) begin
            rj  <= 3'd0;
            bst <= b_ret;
          end
        end

        B_HDR: begin
          t_first <= w32[31:24];
          t_last  <= w32[23:16];
          t_mode  <= w32[15:8];
          if (bk == K_TOC) begin
            k   <= (op == 8'hC1 ? lba[7:0] : b6) == 8'hAA ? 8'd100 :
                   (op == 8'hC1 ? lba[7:0] : b6) < w32[31:24] ? w32[31:24] : (op == 8'hC1 ? lba[7:0] : b6);
            bst <= B_TENT;
            if ((op == 8'hC1 ? lba[7:0] : b6) > w32[23:16] && (op == 8'hC1 ? lba[7:0] : b6) != 8'hAA) begin
              b_err <= N_FIELD;
              bst   <= B_FIN;
            end
          end else begin
            r_base <= TOC_AT + 12'd400;
            b_ret  <= B_LO;
            bst    <= B_RD;
            // the end track: the last for none, or one out of order
            tk_end <= (op == 8'hC6 ? len[7:0] : len[15:8]) == 8'd0 ||
                      (op == 8'hC6 ? len[7:0] : len[15:8]) < lba[15:8] ||
                      (op == 8'hC6 ? len[7:0] : len[15:8]) > w32[23:16] ? w32[23:16] :
                      (op == 8'hC6 ? len[7:0] : len[15:8]);
          end
        end

        B_LO: begin
          lo      <= e_lba;
          s_dlim  <= e_lba;
          s_end   <= e_lba;
          s_trk   <= t_first;
          s_start <= 19'd0;
          s_ctl   <= 4'd0;
          {s_dlf, s_found} <= 2'b00;
          k       <= t_first;
          r_base  <= TOC_AT + {2'd0, t_first, 2'b00};
          b_ret   <= B_SCAN;
          bst     <= t_first == 8'd0 || t_first > t_last ? B_PASS : B_RD;
        end

        B_SCAN: begin
          if (cur) begin
            s_trk   <= k;
            s_start <= e_lba;
            s_ctl   <= e_ctl;
            s_found <= 1'b1;
          end
          if (aft && e_ctl[2] && !s_dlf) begin
            s_dlim <= e_lba;
            s_dlf  <= 1'b1;
          end
          if (bytrk && k == tk_end + 8'd1) s_end <= e_lba;
          if (k >= t_last || k >= 8'd99) bst <= B_PASS;
          else begin
            k      <= k + 8'd1;
            r_base <= r_base + 12'd4;
            bst    <= B_RD;
          end
        end

        B_PASS: begin
          if (bk == K_PLAY) begin
            pstart <= bytrk ? s_start : spos;
            pend   <= bytrk ? s_end : f_end;
            bst    <= bytrk && !s_found ? B_FIN : B_PLAY;
            if (bytrk && !s_found) b_err <= N_FIELD;
          end else begin
            cv_x  <= {1'b0, spos} + 20'd150;
            ci    <= 4'd0;
            pass2 <= 1'b0;
            {cv_m, cv_s} <= '0;
            c_ret <= B_PCV;
            bst   <= B_CV;
          end
        end

        // the start in an audio track before the lead-out; the end at the
        // next data track
        B_PLAY: begin
          if (pstart >= lo)        b_err  <= N_RANGE;
          else if (s_ctl[2])       b_err  <= N_MODE;
          else if (pend < pstart)  b_err  <= N_FIELD;
          else if ((pend < s_dlim ? pend : s_dlim) > pstart) b_play <= 1'b1;
          pend   <= pend < s_dlim ? pend : s_dlim;
          b_size <= 16'd0;
          bst    <= B_FIN;
        end

        // M, S, F by subtraction
        B_CV: begin
          if (cv_step) begin
            cv_x <= cv_x - cv_k;
            cv_m <= cv_m | cv_mb;
            cv_s <= cv_s | cv_sb;
          end
          ci <= ci + 4'd1;
          if (ci == 4'd12) bst <= c_ret;
        end

        // after the conversion of the absolute time, the relative one
        B_PCV: begin
          if (!pass2) begin
            {a_m, a_s, a_f} <= {cv_m, cv_s, cv_x[6:0]};
            pass2 <= 1'b1;
            cv_x  <= {1'b0, spos >= s_start ? spos - s_start : 19'd0};
            ci    <= 4'd0;
            {cv_m, cv_s} <= '0;
            c_ret <= B_PCV;
            bst   <= B_CV;
          end else begin
            {r_m, r_s, r_f} <= {cv_m, cv_s, cv_x[6:0]};
            wi  <= 8'd0;
            wn  <= op == 8'hC2 ? 8'd9 : op == 8'hC4 ? 8'd18 : op == 8'hC3 ? 8'd4 : op == 8'h44 ? 8'd8 :
                   !lba[30] ? 8'd4 : lba[23:16] == 8'd1 ? 8'd16 : 8'd24;
            bst <= B_WR;
          end
        end

        // TOC: an entry, its time, its bytes
        B_TENT: begin
          r_base <= TOC_AT + {2'd0, k, 2'b00};
          b_ret  <= B_TWR;
          bst    <= B_RD;
          wi     <= 8'd0;
          tcv    <= 1'b0;
        end

        B_TWR: begin
          if (msf && op != 8'hC1 && wi == 8'd0 && !tcv) begin
            // its time first
            tcv   <= 1'b1;
            cv_x  <= {1'b0, e_lba} + 20'd150;
            ci    <= 4'd0;
            {cv_m, cv_s} <= '0;
            c_ret <= B_TWR;
            bst   <= B_CV;
          end else begin
            if (wi == 8'd0 && tcv) {a_m, a_s, a_f} <= {cv_m, cv_s, cv_x[6:0]};
            wi <= wi + 8'd1;
            if (wi == (op == 8'hC1 ? 8'd5 : 8'd7)) begin
              wo  <= wo + (op == 8'hC1 ? 12'd6 : 12'd8);
              k   <= k == t_last ? 8'd100 : k + 8'd1;
              bst <= k == 8'd100 ? B_THDR : B_TENT;
              wi  <= 8'd0;
            end
          end
        end

        B_THDR: begin
          wi <= wi + 8'd1;
          if (wi == 8'd3) begin
            b_size <= {4'd0, wo};
            bst    <= B_FIN;
          end
        end

        B_WR: begin
          wi <= wi + 8'd1;
          if (wi + 8'd1 == wn) begin
            b_size <= {8'd0, wn};
            p_seen <= op == 8'h42 || op == 8'hC4;
            bst    <= B_FIN;
          end
        end

        B_FIN:   bst <= B_IDLE;
        default: bst <= B_IDLE;
      endcase
    end
  end
  assign b_start = pstart;
  assign b_end   = pend;

  // ------------------------------------------------------------ buffer, image access
  //   sd_rd/sd_wr ______/~~~~~~~~~\_______________
  //   sd_ack      _____________/~~~~~~~~~~\_______
  //   sdst        PRE   | REQ     | ACT    | POST
  // The request, and a write's data, are in DDR3 before sd_rd or sd_wr. An
  // ack without bytes is followed by the look at Main's reply there. The
  // CD-ROM's TOC and the player's frames take the same way.
  typedef enum logic [2:0] {D_IDLE, D_PRE, D_REQ, D_ACT, D_POST} sd_e;
  sd_e         sdst;
  logic [1:0]  sd_tgt;
  logic        bytes, a_swp, acc_pl, acc_toc, toc_start, pl_go;
  logic        a_bad;          // Main could not read for the last access of a command
  logic [31:0] acc_lba;
  logic [3:0]  acc_n;
  logic        dd_bytes, dd_done, dd_again, dd_we, dd_bad;
  logic [11:0] dd_addr;
  logic [7:0]  dd_d;
  logic        f_req;
  logic [18:0] f_frame;

  assign sd_idle   = sdst == D_IDLE;
  assign sd_start  = ((st == S_PREP && !wr) || st == S_COMMIT) && sd_idle && !swp;
  assign toc_start = st == S_TOC && !t_go && sd_idle && !swp;
  assign pl_go     = f_req && sd_idle && present[2] && st != S_PREP && st != S_COMMIT && st != S_TOC;

  always_ff @(posedge clk) begin
    if (!por_n) begin
      sdst    <= D_IDLE;
      sd_tgt  <= T_HD;
      sd_w    <= 1'b0;
      acc_pl  <= 1'b0;
      acc_toc <= 1'b0;
      a_bad   <= 1'b0;
    end else begin
      unique case (sdst)
        D_IDLE: if ((sd_start || toc_start) && rst_n) begin
          sdst    <= D_PRE;
          sd_tgt  <= tgt;
          sd_w    <= wr && !toc_start;
          a_swp   <= img_mounted[tgt];
          a_bad   <= 1'b0;
          acc_pl  <= 1'b0;
          acc_toc <= toc_start;
          acc_lba <= toc_start ? W_TOC : tgt != T_CD ? lba : craw ? W_RAW + (lba << 2) + lba : lba << cu;
          acc_n   <= toc_start ? 4'd1 : nblk;
        end else if (pl_go && rst_n) begin
          sdst    <= D_PRE;
          sd_tgt  <= T_CD;
          sd_w    <= 1'b0;
          a_swp   <= img_mounted[2];
          acc_pl  <= 1'b1;
          acc_toc <= 1'b0;
          acc_lba <= W_RAW + {11'd0, f_frame, 2'b00} + {13'd0, f_frame};
          acc_n   <= 4'd5;
        end
        // not asked for yet: dropped after a new image
        D_PRE:   if (dd_done) sdst <= a_swp || img_mounted[sd_tgt] ? D_IDLE : D_REQ;
        D_REQ: begin
          bytes <= 1'b0;
          if (img_mounted[sd_tgt])  sdst <= D_IDLE;
          else if (sd_ack[sd_tgt]) sdst <= D_ACT;
        end
        D_ACT: begin
          if (sd_buff_addr[13:1] != 13'd0) bytes <= 1'b1;
          if (!sd_ack[sd_tgt]) sdst <= bytes ? D_IDLE : D_POST;
        end
        // asked again by bytes, unless a new image came meanwhile (D_PRE)
        D_POST: if (dd_done) begin
          sdst <= D_IDLE;
          if (!acc_pl && !sd_w) a_bad <= dd_bad;
        end else if (dd_again) sdst <= D_PRE;
        default: sdst <= D_IDLE;
      endcase
      if (sdst != D_IDLE && img_mounted[sd_tgt]) a_swp <= 1'b1;
    end
  end

  assign dd_bytes = sdst == D_ACT && !sd_ack[sd_tgt] && bytes;

  // the power-up reset, as for the image access, so that no burst is cut
  kmin_scsi_ddr u_ddr (
    .clk, .rst_n(por_n),
    .pre(sdst == D_PRE), .post(sdst == D_POST), .words(dd_bytes), .done(dd_done), .again(dd_again), .on(), .bad(dd_bad),
    .wr(sd_w), .slot(sd_tgt == T_CD ? 3'd3 : {2'b00, sd_tgt[0]}), .lba(acc_lba), .n(acc_n),
    .x_addr(dd_addr), .x_we(dd_we), .x_d(dd_d), .x_q(buf_q),
    .dk_act(), .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din, .dk_busy, .dk_dout, .dk_dout_ready
  );

  // Justification: (reg-b) the buffer's image side, from either path, off
  // the buffer's address and write enable.
  logic        sd_fill;
  logic [11:0] sd_a;
  logic [7:0]  sd_d;
  always_ff @(posedge clk) begin
    sd_fill <= sdst == D_POST ? dd_we
                              : (sdst == D_REQ || sdst == D_ACT) && !sd_w && sd_ack[sd_tgt] && sd_buff_wr;
    sd_a    <= sdst == D_PRE || sdst == D_POST ? dd_addr : sd_buff_addr[11:0];
    sd_d    <= sdst == D_POST ? dd_d : sd_buff_dout;
  end

  always_ff @(posedge clk) begin
    if (sd_start)                 got <= 13'd0;
    else if (sd_fill && !acc_pl)  got <= {1'b0, sd_a} + 13'd1;
  end

  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] mem [4096];
  logic        mem_we, b_fill;
  logic [11:0] mem_wa, mem_ra;
  logic [7:0]  mem_wd;
  assign b_fill = sd_fill && !acc_pl;
  assign mem_we = b_fill || (byte_done && st == S_DOUT && blk) || bw_we;
  assign mem_wa = b_fill ? sd_a + (acc_toc ? TOC_AT : 12'd0) : bw_we ? bw_a : ptr[11:0];
  assign mem_wd = b_fill ? sd_d : bw_we ? bw_d : din;
  assign mem_ra = sd_w && !sd_idle ? sd_a : st == S_BLD ? br_a : ptr[11:0];
  always_ff @(posedge clk) begin
    if (mem_we) mem[mem_wa] <= mem_wd;
    buf_q <= mem[mem_ra];
  end

  always_comb begin
    for (int i = 0; i < 3; i++) begin
      sd_lba[i]      = acc_lba;
      sd_blk_cnt[i]  = {2'd0, acc_n - 4'd1};
      sd_rd[i]       = sdst == D_REQ && !sd_w && sd_tgt == 2'(i);
      sd_wr[i]       = sdst == D_REQ &&  sd_w && sd_tgt == 2'(i);
      sd_buff_din[i] = buf_q;
    end
  end

  // ------------------------------------------------------------ CD-DA
  logic [2:0]  pl_st;
  logic [18:0] pl_pos;
  logic        f_done, f_drop;
  assign f_done = acc_pl && ((dd_bytes) || (sdst == D_POST && dd_done));
  assign f_drop = acc_pl && ((sdst == D_PRE && dd_done && (a_swp || img_mounted[sd_tgt])) ||
                             (sdst == D_REQ && img_mounted[sd_tgt]));
  news_cdda #(.CLK_HZ(CLK_MHZ * 1000000)) u_cdda (
    .clk, .por_n, .rst_n(!rst),
    .c_play(b_play), .c_start(b_start), .c_end(b_end), .c_pause(p_pause), .c_resume(p_resume),
    .c_stop(p_stop), .c_seen(p_seen),
    .sel0(psel[0]), .sel1(psel[1]), .vol0(pvol[0]), .vol1(pvol[1]),
    .status(pl_st), .pos(pl_pos),
    .f_req, .f_frame, .f_go(pl_go && sd_idle && !(sd_start || toc_start) && rst_n),
    .f_we(sd_fill && acc_pl), .f_addr(sd_a), .f_d(sd_d), .f_done, .f_drop,
    .aud_l(cd_l), .aud_r(cd_r)
  );

  logic unused;
  assign unused = ^{psel[3:2], pvol[3:2], lba[29:24]};

endmodule
`default_nettype wire
