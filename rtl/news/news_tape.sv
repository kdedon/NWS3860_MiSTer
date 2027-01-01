// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// SCSI tape drive at one ID: an Archive VIPER 150 (2150S, QIC-150) as
// NEWS-OS's st driver and the monitor know it, the tape a SIMH .tap image.
//
//   image:  per record  len[31:0] LE | data (padded to even) | len[31:0] LE
//           len 0       a file mark
//           len FFFFFFFF, or no header left: end of data
// Records of 1 to 16 MB - 1 bytes; a length with bits 31:24 set is a bad
// record (MEDIUM ERROR). The position is the byte offset of the next record.
//
// The tape moves with READ (fixed 512-byte blocks, or one record of any
// length with SILI), SPACE (blocks, file marks, end of data; both ways),
// REWIND and LOAD/UNLOAD (both rewind; the tape stays ready). Sense is
// extended, 20 bytes: file mark, end of medium (end of data forward,
// beginning of tape back) and incorrect length, with the residue in the
// information bytes. MODE SELECT takes densities 00, 05, 0F and 10 and block
// lengths 512 and 0 (variable).
//
// WRITE (fixed or one variable record), WRITE FILEMARKS and ERASE (long:
// end of data here) write in place, each followed by an end of data marker;
// the image never grows. They are taken at the beginning of tape, or where a
// forward READ, SPACE or write left the tape, else ILLEGAL REQUEST
// (sequential positioning). A record that leaves less than 12 bytes behind
// it (an end of data marker and two file marks) is not written: NO SENSE with
// end of medium and the residue, as st takes for ENOSPC. File marks need 8.
// A read-only image, or one not of whole 512-byte blocks, is write protected:
// DATA PROTECT, and the WP bit in MODE SENSE. WRITE FILEMARKS of 0 is GOOD.
//
// The drive answers selection once a tape has been mounted, until power-off.
// A new tape (or none), and a SCSI bus reset, rewind and give UNIT ATTENTION;
// resets also restore the mode.
// The target never disconnects. Bus phases and handshake are news_disk's.
//
// The image comes through a 4 KB window of 8 blocks, filled by sd_rd as bytes
// during sd_ack: forward reads put the byte asked for at the window's start,
// backward spacing at its end. Writes go into the window; a written window
// goes back by sd_wr before it moves, before a write command's status, and
// whenever the bus is free. A new tape drops it. The window, its fill and
// write-back survive rst_n.
`default_nettype none

module news_tape #(
  parameter int CLK_MHZ = 100,
  parameter int ID      = 5
) (
  input  logic        clk,
  input  logic        por_n,
  input  logic        rst_n,

  // SCSI bus, 1 = asserted; the outputs are 0 when not driven
  input  logic        i_rst,
  input  logic        i_bsy,
  input  logic        i_sel,
  input  logic        i_atn,
  input  logic        i_ack,
  input  logic [7:0]  i_db,
  output logic        o_bsy,
  output logic        o_req,
  output logic        o_msg,
  output logic        o_cd,
  output logic        o_io,
  output logic [7:0]  o_db,

  // the tape image
  input  logic        img_mounted,
  input  logic        img_readonly,
  input  logic [63:0] img_size,
  output logic [31:0] sd_lba,
  output logic [5:0]  sd_blk_cnt,
  output logic        sd_rd,
  output logic        sd_wr,
  input  logic        sd_ack,
  input  logic [13:0] sd_buff_addr,
  input  logic [7:0]  sd_buff_dout,
  input  logic        sd_buff_wr,
  output logic [7:0]  sd_buff_din
);

  localparam logic [8*28-1:0] NAME = "ARCHIVE VIPER 150  21247-005";

  logic rst;
  assign rst = !rst_n || i_rst;

  // ------------------------------------------------------------ the tape
  // Justification: (reg-a) valid only with the mount pulse; the drive is
  // cabled once it has had a tape; a tape or a bus reset came since the
  // last command (unit attention, and which); the tape is write protected.
  logic        present, cabled, ua, ua_rst, ua_clr, wp;
  logic [31:0] size;
  always_ff @(posedge clk) begin
    if (!por_n) begin
      present <= 1'b0;
      cabled  <= 1'b0;
      ua      <= 1'b0;
      ua_rst  <= 1'b0;
      wp      <= 1'b1;
      size    <= 32'd0;
    end else begin
      if (ua_clr) ua <= 1'b0;
      if (i_rst && present) begin
        ua     <= 1'b1;
        ua_rst <= 1'b1;
      end
      if (img_mounted) begin
        present <= img_size != 64'd0;
        size    <= img_size[63:32] != 32'd0 ? 32'hFFFF_FFFF : img_size[31:0];
        ua      <= 1'b1;
        ua_rst  <= 1'b0;
        wp      <= img_readonly || img_size[63:32] != 32'd0 || img_size[8:0] != 9'd0;
        if (img_size != 64'd0) cabled <= 1'b1;
      end
    end
  end

  // ------------------------------------------------------------ window fill
  //   sd_rd/sd_wr __/~~~~~~~\________
  //   sd_ack      _______/~~~~~~~~\__
  //   fl          IDLE|REQ  |ACT   |IDLE
  // A write-back (fl_w) sends the window's blocks as they are; Main reads
  // them through sd_buff_addr. A new tape cancels one not yet acked.
  typedef enum logic [1:0] {FL_IDLE, FL_REQ, FL_ACT} fl_e;
  fl_e         fl;
  logic        fl_go, wb_go, fl_w, wvalid, dirty;
  logic [22:0] wsec, fl_sec;
  logic [3:0]  wn, fl_n;
  logic [12:0] got;
  logic        w_en, w_fl, s_en;
  logic [11:0] w_a, s_a;
  logic [7:0]  w_d, s_d;

  // Justification: (reg-a) the window: its first block, blocks, bytes
  // arrived; whether it holds the tape (a new tape spoils it, and the fill
  // under way); written since it came; the transfer goes to Main.
  // (reg-b) the buffer write, off the bus from Main or a store.
  always_ff @(posedge clk) begin
    if (!por_n) begin
      fl     <= FL_IDLE;
      fl_w   <= 1'b0;
      wvalid <= 1'b0;
      dirty  <= 1'b0;
      got    <= 13'd0;
      w_en   <= 1'b0;
    end else begin
      w_fl <= fl != FL_IDLE && !fl_w && sd_ack && sd_buff_wr;
      w_en <= (fl != FL_IDLE && !fl_w && sd_ack && sd_buff_wr) || s_en;
      w_a  <= s_en ? s_a : sd_buff_addr[11:0];
      w_d  <= s_en ? s_d : sd_buff_dout;
      if (w_en && w_fl) got <= {1'b0, w_a} + 13'd1;
      if (s_en && !wp) dirty <= 1'b1;
      unique case (fl)
        FL_IDLE: if (fl_go) begin
          fl     <= FL_REQ;
          fl_w   <= 1'b0;
          wsec   <= fl_sec;
          wn     <= fl_n;
          wvalid <= 1'b1;
          got    <= 13'd0;
        end else if (wb_go) begin
          fl   <= FL_REQ;
          fl_w <= 1'b1;
        end
        FL_REQ:  if (img_mounted && fl_w) fl <= FL_IDLE;
                 else if (sd_ack) fl <= FL_ACT;
        FL_ACT:  if (!sd_ack) begin
          fl <= FL_IDLE;
          if (fl_w) dirty <= 1'b0;
        end
        default: fl <= FL_IDLE;
      endcase
      if (img_mounted) begin
        wvalid <= 1'b0;
        dirty  <= 1'b0;
      end
    end
  end

  assign sd_rd       = fl == FL_REQ && !fl_w;
  assign sd_wr       = fl == FL_REQ && fl_w && !wp;
  assign sd_lba      = {9'd0, wsec};
  assign sd_blk_cnt  = {2'd0, wn - 4'd1};

  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] mem [4096];
  logic [11:0] ra;
  logic [7:0]  buf_q;
  always_ff @(posedge clk) begin
    if (w_en) mem[w_a] <= w_d;
    buf_q <= mem[ra];
  end
  assign sd_buff_din = buf_q;

  // ------------------------------------------------------------ byte fetch
  // A byte of the image: f_go with f_a and f_rev, then f_ok with f_q, or
  // f_err for a byte beyond the image or one that a fill did not bring.
  // With f_wr the byte f_d is stored instead (f_err if a new tape came);
  // with f_wb the window goes back first, if written. A written window
  // goes back before it moves, and while the bus is free (idle).
  typedef enum logic [2:0] {F_IDLE, F_CHK, F_MISS, F_CNT, F_RD, F_OUT, F_WB} f_e;
  f_e          fs;
  logic        f_go, f_rev, f_wr, f_wb, f_ok, f_err, fr, fw, fx, idle, fl_free;
  logic [31:0] f_a, fa;
  logic [7:0]  f_q, f_d, fd;
  logic [32:0] off;
  logic        in_win, beyond;
  logic [22:0] nsec, ms;
  assign off    = {1'b0, fa} - {1'b0, wsec, 9'd0};
  assign in_win = wvalid && !off[32] && off[31:12] == 20'd0 && {1'b0, off[11:9]} < wn;
  assign beyond = fa >= size;
  assign nsec   = size[31:9] + {22'd0, size[8:0] != 9'd0};

  // the window is free to fill, write back or store into
  assign fl_free = fl == FL_IDLE && !fl_go && !wb_go;

  // Justification: (reg-a) fetch sequencer, the address in hand, its
  // direction, store or not, its byte; a new tape came during a store.
  // (reg-b) the fill's first block, worked out a clock before its count;
  // the store's buffer write; the read address, Main's during a write-back.
  always_ff @(posedge clk) begin
    f_ok  <= 1'b0;
    f_err <= 1'b0;
    fl_go <= 1'b0;
    wb_go <= 1'b0;
    s_en  <= 1'b0;
    s_a   <= off[11:0];
    s_d   <= fd;
    ra    <= fl_w && fl != FL_IDLE ? sd_buff_addr[11:0] : off[11:0];
    if (img_mounted) fx <= 1'b1;
    if (!por_n || rst) fs <= F_IDLE;
    else begin
      unique case (fs)
        F_IDLE: begin
          fx <= img_mounted;
          if (f_go && f_wb) fs <= F_WB;
          else if (f_go && f_wr && img_mounted) f_err <= 1'b1;
          else if (f_go) begin
            fa <= f_a;
            fr <= f_rev;
            fw <= f_wr;
            fd <= f_d;
            fs <= F_CHK;
          end else if (dirty && idle && fl_free) wb_go <= 1'b1;
        end
        F_CHK: begin
          if (beyond || (fw && (fx || img_mounted))) begin
            f_err <= 1'b1;
            fs    <= F_IDLE;
          end else if (in_win) begin
            if (off[12:0] < got) begin
              if (fw ? fl_free : !fl_w || fl == FL_IDLE) begin
                s_en  <= fw;
                f_ok  <= fw;
                fs    <= fw ? F_IDLE : F_RD;
              end
            end else if (fl_free) begin
              f_err <= 1'b1;
              fs    <= F_IDLE;
            end
          end else if (fl_free) begin
            if (dirty) wb_go <= 1'b1;
            else       fs <= F_MISS;
          end
        end
        F_WB: if (fl_free) begin
          if (dirty) wb_go <= 1'b1;
          else begin
            f_ok <= 1'b1;
            fs   <= F_IDLE;
          end
        end
        F_MISS: begin
          ms <= !fr ? fa[31:9] : fa[31:9] >= 23'd7 ? fa[31:9] - 23'd7 : 23'd0;
          fs <= F_CNT;
        end
        F_CNT: begin
          fl_sec <= ms;
          fl_n   <= nsec - ms >= 23'd8 ? 4'd8 : 4'(nsec - ms);
          fl_go  <= 1'b1;
          fs     <= F_CHK;
        end
        F_RD:  fs <= F_OUT;
        F_OUT: begin
          f_q  <= buf_q;
          f_ok <= 1'b1;
          fs   <= F_IDLE;
        end
        default: fs <= F_IDLE;
      endcase
    end
  end

  // ------------------------------------------------------------ bus engine
  localparam int DLY_W = $clog2(CLK_MHZ / 2 + 1);
  localparam logic [DLY_W-1:0] D_PHASE = DLY_W'(CLK_MHZ / 2);    // 500 ns
  localparam logic [DLY_W-1:0] D_BYTE  = DLY_W'(4);              // covers the reply mux

  typedef enum logic [3:0] {
    S_FREE, S_SEL, S_CMD, S_DEC, S_EXEC, S_DIN, S_DOUT, S_MSEL, S_FIN, S_WB, S_STAT, S_MSGI, S_MSGO, S_REJ, S_OFF
  } state_e;
  // how a tape command ends; RS_EOM: no room to write, RS_POS: not where
  // writing may start
  typedef enum logic [3:0] {RS_GOOD, RS_FM, RS_EOD, RS_BOT, RS_ILI, RS_MED, RS_UA, RS_EOM, RS_POS} res_e;
  typedef enum logic [1:0] {H_SET, H_REQ, H_ACK} hs_e;
  typedef enum logic [1:0] {R_INQ, R_SNS, R_MODE, R_RBL} reply_e;
  typedef enum logic [1:0] {M_FIRST, M_LEN, M_REST} msg_e;
  typedef enum logic [3:0] {X_GO, X_HS, X_HQ, X_HW, X_HD, X_AS, X_ADV, X_RN, X_WS, X_WC, X_WB, X_WN} ex_e;
  // what a write stores next: a header (or file mark), the pad byte, the
  // trailer, the end of data marker
  typedef enum logic [1:0] {K_HDR, K_PAD, K_TRL, K_EOM} wk_e;

  state_e      st, ret;
  hs_e         hs;
  reply_e      kind;
  msg_e        mst;
  ex_e         ex;
  logic [DLY_W-1:0] dly;
  logic [2:0]  phase, phase_q, id_lun, lun;
  logic        xfer, avail, byte_done, chk, rej, idn, swp, chg, tdat, d_ok, f_pend;
  logic        wcmd, mcmd, wbd, wbi, wend, wok;
  wk_e         wk;
  res_e        res;
  logic [31:0] rinfo;
  logic [7:0]  din, op, b1, c2, c3, c4, mlen, dq, reply, reply_q;
  logic [3:0]  ptr;
  logic [7:0]  dptr, dlen;
  logic [23:0] len24;

  // the tape's state: position, settings; sense of the last command
  logic [31:0] pos, rec, info, tlen, q, wa, wneed;
  logic [31:0] hdr;
  logic [23:0] cnt, klen, k;
  logic [1:0]  hb;
  logic        fixed, rev, var_rd, sili;
  logic [2:0]  code;
  logic [7:0]  dens, ms_dens;
  logic        blk512, ms_blk_ok, ms_bl0;
  logic [2:0]  bmode, ms_bmode;
  logic [7:0]  ms_bdl;
  logic [2:0][7:0] ms_bl;
  logic [3:0]  s_key;
  logic [7:0]  s_asc, s_ascq;
  logic        s_fm, s_eom, s_ili, s_val;

  assign chg  = img_mounted || swp;
  assign idle = st == S_FREE;
  assign lun = idn ? id_lun : b1[7:5];
  assign len24 = {c2, c3, c4};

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
  // a record's next byte; none once a new tape has come, which ends the
  // command at H_SET
  assign avail     = tdat ? d_ok && !wend && !chg : 1'b1;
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
  assign {o_msg, o_cd, o_io} = o_bsy ? phase_q : 3'b000;
  always_comb begin
    o_db = 8'h00;
    if (o_bsy && phase_q[0]) begin
      unique case (st)
        S_DIN:   o_db = tdat ? dq : reply_q;
        S_STAT:  o_db = {6'd0, chk, 1'b0};
        S_REJ:   o_db = 8'h07;
        default: o_db = 8'h00;
      endcase
    end
  end

  // ------------------------------------------------------------ decode
  // what a command does first: an error, a reply, a list, the tape, or status
  typedef enum logic [3:0] {
    E_NONE, E_OPCODE, E_FIELD, E_LUN, E_UA, E_RESET, E_NREADY, E_WPROT
  } err_e;
  err_e        d_err;
  logic        d_in, d_out, d_tape;
  reply_e      d_kind;
  logic [7:0]  d_size;
  always_comb begin
    d_err  = E_NONE;
    d_in   = 1'b0;
    d_out  = 1'b0;
    d_tape = 1'b0;
    d_kind = R_INQ;
    d_size = 8'd0;
    unique case (op)
      8'h00, 8'h16, 8'h17, 8'h1E: ;
      8'h01, 8'h1B: d_tape = 1'b1;
      8'h03: begin
        d_in   = 1'b1;
        d_kind = R_SNS;
        d_size = 8'd20;
      end
      8'h05: begin
        d_in   = 1'b1;
        d_kind = R_RBL;
        d_size = 8'd6;
      end
      8'h08: begin
        d_tape = 1'b1;
        if ((b1[1] && b1[0]) || (b1[0] && !blk512)) d_err = E_FIELD;
      end
      8'h11: begin
        d_tape = 1'b1;
        if (b1[2:0] != 3'd0 && b1[2:0] != 3'd1 && b1[2:0] != 3'd3) d_err = E_FIELD;
      end
      8'h12: begin
        d_in   = 1'b1;
        d_size = 8'd36;
      end
      8'h15: d_out = 1'b1;
      8'h1A: begin
        d_in   = 1'b1;
        d_kind = R_MODE;
        d_size = 8'd12;
        if (c2[5:0] != 6'h00 && c2[5:0] != 6'h3F) d_err = E_FIELD;
      end
      8'h0A: begin
        d_tape = 1'b1;
        if (b1[0] && !blk512) d_err = E_FIELD;
      end
      8'h10: begin
        d_tape = 1'b1;
        if (b1[1]) d_err = E_FIELD;
      end
      8'h19: d_tape = 1'b1;
      default: d_err = E_OPCODE;
    endcase
    if (wp && d_err == E_NONE && (op == 8'h0A || op == 8'h19 || (op == 8'h10 && len24 != 24'd0))) d_err = E_WPROT;
    if (op != 8'h03 && op != 8'h12) begin
      if (ua)            d_err = ua_rst ? E_RESET : E_UA;
      else if (!present && d_err != E_OPCODE) d_err = E_NREADY;
    end
    if (lun != 3'd0 && op != 8'h03 && op != 8'h12) d_err = E_LUN;
  end
  assign ua_clr = (st == S_DEC && (d_err == E_UA || d_err == E_RESET)) || (st == S_FIN && res == RS_UA);

  // ------------------------------------------------------------ replies
  function automatic logic [7:0] inq(input logic [5:0] i);
    unique case (i)
      6'd0:    inq = 8'h01;
      6'd1:    inq = 8'h80;
      6'd2:    inq = 8'h01;
      6'd3:    inq = 8'h01;
      6'd4:    inq = 8'd31;
      6'd5, 6'd6, 6'd7: inq = 8'h00;
      default: inq = i < 6'd36 ? NAME[8*(6'd35 - i) +: 8] : 8'h00;
    endcase
  endfunction

  always_comb begin
    reply = 8'h00;
    unique case (kind)
      R_INQ: reply = dptr[5:0] == 6'd0 && lun != 3'd0 ? 8'h7F : inq(dptr[5:0]);
      R_SNS: begin
        unique case (dptr[4:0])
          5'd0:    reply = {s_val, 7'h70};
          5'd2:    reply = {s_fm, s_eom, s_ili, 1'b0, s_key};
          5'd3:    reply = info[31:24];
          5'd4:    reply = info[23:16];
          5'd5:    reply = info[15:8];
          5'd6:    reply = info[7:0];
          5'd7:    reply = 8'd12;
          5'd12:   reply = s_asc;
          5'd13:   reply = s_ascq;
          default: reply = 8'h00;
        endcase
      end
      R_MODE: begin
        unique case (dptr[3:0])
          4'd0:    reply = 8'd11;
          4'd2:    reply = {wp, bmode, 4'd0};
          4'd3:    reply = 8'd8;
          4'd4:    reply = dens == 8'h00 ? 8'h10 : dens;
          4'd10:   reply = {6'd0, blk512, 1'b0};
          default: reply = 8'h00;
        endcase
      end
      R_RBL: begin
        unique case (dptr[2:0])
          3'd2:    reply = 8'h02;
          3'd4:    reply = 8'h02;
          default: reply = 8'h00;
        endcase
      end
      default: reply = 8'h00;
    endcase
  end
  // Justification: (reg-b) the reply mux stays out of the bus read path.
  always_ff @(posedge clk) reply_q <= reply;

  // MODE SELECT's list: header, one block descriptor
  always_comb begin
    ms_bl0    = ms_bl == 24'd0;
    ms_blk_ok = ms_bl0 || ms_bl == 24'd512;
  end

  // the step of a count is done: GOOD after the last
  logic last;
  assign last = cnt == 24'd1;
  // the information bytes: what is left of the count
  logic [31:0] left;
  assign left = var_rd ? tlen : {8'd0, cnt};

  // Justification: (reg-b) the tape's compares a clock early, off the paths
  // into st: the end or the start of the tape at pos, a record past either
  // end, the last of a count, the last byte of a record. X_HS and X_AS give
  // pos and rec a clock to settle; bytes are clocks apart.
  // The room to write is registered too; X_WS gives pos a clock.
  logic [31:0] rem;
  logic        at_end, at_bot, near_bot, rec_over, last_q, k_last, w_fit;
  assign rem = size - pos;
  always_ff @(posedge clk) begin
    w_fit    <= rem >= wneed;
    at_end   <= rem < 32'd4;
    at_bot   <= pos == 32'd0;
    near_bot <= pos < 32'd4;
    rec_over <= rev ? rec > pos : rec > rem;
    last_q   <= last;
    k_last   <= k + 24'd1 == klen;
  end

  // ------------------------------------------------------------ commands
  // Justification: (reg-b) this ID on the bus a clock early, off the path
  // into st; the ID is steady long before the initiator lets BSY go.
  logic sel_hit;
  always_ff @(posedge clk) sel_hit <= i_db[ID] && cabled;

  // Justification: (reg-a) bus and command sequencer; the tape's position
  // and settings; the sense of the last command; the record in hand and how
  // the command ends.
  always_ff @(posedge clk) begin
    f_go <= 1'b0;
    if (rst) begin
      st     <= S_FREE;
      dens   <= 8'h00;
      blk512 <= 1'b1;
      bmode  <= 3'd1;
      {s_key, s_asc, s_ascq} <= '0;
      {s_fm, s_eom, s_ili, s_val} <= 4'b0000;
      info   <= 32'd0;
      f_pend <= 1'b0;
    end else begin
      if (f_ok || f_err) f_pend <= 1'b0;
      if (f_ok && f_pend && wcmd) begin
        wa   <= wa + 32'd1;
        d_ok <= 1'b1;
      end
      unique case (st)
        S_FREE: begin
          swp  <= 1'b0;
          ptr  <= 4'd0;
          dptr <= 8'd0;
          chk  <= 1'b0;
          rej  <= 1'b0;
          idn  <= 1'b0;
          tdat <= 1'b0;
          d_ok <= 1'b0;
          wend <= 1'b0;
          mst  <= M_FIRST;
          ret  <= S_CMD;
          if (i_sel && !i_bsy && sel_hit) st <= S_SEL;
        end

        S_SEL: if (!i_sel) st <= S_CMD;

        // 6 bytes, 10 or 12 for groups 1, 2 and 5
        S_CMD: if (byte_done) begin
          ptr <= ptr + 4'd1;
          unique case (ptr)
            4'd0:    op <= din;
            4'd1:    b1 <= din;
            4'd2:    c2 <= din;
            4'd3:    c3 <= din;
            4'd4:    c4 <= din;
            default: ;
          endcase
          if (ptr != 4'd0 && ptr == (op[7:5] == 3'd5 ? 4'd11 : op[7:5] == 3'd1 || op[7:5] == 3'd2 ? 4'd9 : 4'd5))
            st <= S_DEC;
        end

        S_DEC: begin
          dptr <= 8'd0;
          kind <= d_kind;
          ex   <= X_GO;
          res  <= RS_GOOD;
          mcmd <= d_tape;
          wcmd <= op == 8'h0A || op == 8'h10 || op == 8'h19;
          wbd  <= 1'b0;
          wbi  <= 1'b0;
          // REQUEST SENSE of length 0 gives 4 bytes; READ BLOCK LIMITS has no length
          dlen <= op == 8'h03 && c4 == 8'd0 ? 8'd4 : op == 8'h05 || c4 > d_size ? d_size : c4;
          if (d_err != E_NONE) begin
            chk <= 1'b1;
            {s_fm, s_eom, s_ili, s_val} <= 4'b0000;
            info   <= 32'd0;
            s_ascq <= 8'h00;
            unique case (d_err)
              E_UA:     begin s_key <= 4'h6; s_asc <= 8'h28; end
              E_RESET:  begin s_key <= 4'h6; s_asc <= 8'h29; end
              E_NREADY: begin s_key <= 4'h2; s_asc <= 8'h3A; end
              E_WPROT:  begin s_key <= 4'h7; s_asc <= 8'h27; end
              E_OPCODE: begin s_key <= 4'h5; s_asc <= 8'h20; end
              E_LUN:    begin s_key <= 4'h5; s_asc <= 8'h25; end
              default:  begin s_key <= 4'h5; s_asc <= 8'h24; end
            endcase
            st <= S_STAT;
          end else if (d_in && (op == 8'h03 || op == 8'h05 || c4 != 8'd0)) st <= S_DIN;
          else if (d_out && c4 != 8'd0) begin
            ms_bdl   <= 8'd0;
            ms_bl    <= {8'd0, 6'd0, blk512, 9'd0};
            ms_dens  <= dens;
            ms_bmode <= bmode;
            st       <= S_DOUT;
          end else if (d_tape) st <= S_EXEC;
          else                 st <= S_FIN;
        end

        // replies, or a record's bytes
        S_DIN: begin
          if (tdat && chg && hs == H_SET) begin
            res <= RS_UA;
            st  <= S_FIN;
          end else if (tdat && f_err && f_pend) begin
            res   <= RS_MED;
            rinfo <= left;
            st    <= S_FIN;
          end else begin
            if (tdat && f_ok && f_pend) begin
              dq   <= f_q;
              d_ok <= 1'b1;
            end
            if (tdat && !d_ok && !f_pend && fs == F_IDLE) begin
              f_go   <= 1'b1;
              f_pend <= 1'b1;
            end
            if (byte_done) begin
              dptr <= dptr + 8'd1;
              if (tdat) begin
                d_ok <= 1'b0;
                k    <= k + 24'd1;
                if (k_last) begin
                  tdat <= 1'b0;
                  ex   <= X_RN;
                  st   <= S_EXEC;
                end
              end else if (dptr + 8'd1 == dlen) st <= S_FIN;
            end
          end
        end

        // MODE SELECT's list: buffered mode, then the block descriptor's
        // density and block length
        // a record's bytes, each stored before the next is asked for
        S_DOUT: if (tdat) begin
          if (chg && hs == H_SET) begin
            res <= RS_UA;
            st  <= S_FIN;
          end else if (f_err && f_pend) begin
            res   <= RS_MED;
            rinfo <= left;
            st    <= S_FIN;
          end else if (wend && d_ok) begin
            tdat <= 1'b0;
            hb   <= 2'd0;
            wk   <= !fixed && tlen[0] ? K_PAD : K_TRL;
            ex   <= X_WB;
            st   <= S_EXEC;
          end
          if (byte_done) begin
            f_go   <= 1'b1;
            f_pend <= 1'b1;
            d_ok   <= 1'b0;
            k      <= k + 24'd1;
            wend   <= k_last;
          end
        end else if (byte_done) begin
          dptr <= dptr + 8'd1;
          unique case (dptr)
            8'd2:    ms_bmode <= din[6:4];
            8'd3:    ms_bdl   <= din;
            8'd4:    if (ms_bdl >= 8'd8) ms_dens  <= din;
            8'd9:    if (ms_bdl >= 8'd8) ms_bl[2] <= din;
            8'd10:   if (ms_bdl >= 8'd8) ms_bl[1] <= din;
            8'd11:   if (ms_bdl >= 8'd8) ms_bl[0] <= din;
            default: ;
          endcase
          if (dptr + 8'd1 == c4) st <= S_MSEL;
        end

        S_MSEL: begin
          if (!ms_blk_ok || (ms_dens != 8'h00 && ms_dens != 8'h05 && ms_dens != 8'h0F && ms_dens != 8'h10)) begin
            chk <= 1'b1;
            {s_fm, s_eom, s_ili, s_val} <= 4'b0000;
            {s_key, s_asc, s_ascq} <= {4'h5, 8'h26, 8'h00};
            info <= 32'd0;
            st   <= S_STAT;
          end else begin
            dens   <= ms_dens;
            blk512 <= !ms_bl0;
            bmode  <= ms_bmode;
            st     <= S_FIN;
          end
        end

        // the tape moves: a header (or, backwards, a trailer) at a time
        S_EXEC: if (chg) begin
          res <= RS_UA;
          st  <= S_FIN;
        end else begin
          unique case (ex)
            X_GO: begin
              hb     <= 2'd0;
              fixed  <= b1[0];
              var_rd <= (op == 8'h08 || op == 8'h0A) && !b1[0];
              sili   <= b1[1];
              code   <= op == 8'h11 ? b1[2:0] : 3'd0;
              rev    <= op == 8'h11 && c2[7] && b1[2:0] != 3'd3;
              tlen   <= {8'd0, len24};
              cnt    <= op == 8'h11 && c2[7] ? 24'd0 - len24 : (op == 8'h08 || op == 8'h0A) && !b1[0] ? 24'd1 : len24;
              // a write: the header, the record's length on the tape, the
              // room it needs (end of data marker, two file marks)
              hdr    <= op == 8'h0A ? (b1[0] ? 32'd512 : {8'd0, len24}) : 32'd0;
              rec    <= op == 8'h0A ? (b1[0] ? 32'd520 : 32'd8 + {8'd0, len24} + {31'd0, len24[0]}) : op == 8'h10 ? 32'd4 : 32'd0;
              wneed  <= op == 8'h0A ? (b1[0] ? 32'd532 : 32'd20 + {8'd0, len24} + {31'd0, len24[0]}) : op == 8'h10 ? 32'd8 : 32'd4;
              ex     <= wcmd ? X_WS : X_HQ;
              if (op == 8'h01 || op == 8'h1B) begin
                pos <= 32'd0;
                st  <= S_FIN;
              end else if (op == 8'h19 ? !b1[0] : len24 == 24'd0 && !(op == 8'h11 && b1[2:0] == 3'd3)) st <= S_FIN;
              else if (wcmd && !at_bot && !wok) begin
                res <= RS_POS;
                st  <= S_FIN;
              end
            end

            // a write: room for the next record or mark, then its bytes
            X_WS: ex <= X_WC;
            X_WC: begin
              rinfo <= left;
              wa    <= pos;
              hb    <= 2'd0;
              if (!w_fit) begin
                res <= op == 8'h19 ? RS_GOOD : RS_EOM;
                st  <= S_FIN;
              end else begin
                wk <= op == 8'h19 ? K_EOM : K_HDR;
                ex <= X_WB;
              end
            end
            X_WB: if (f_err && f_pend) begin
              res <= RS_MED;
              st  <= S_FIN;
            end else if (f_ok && f_pend) begin
              hb <= hb + 2'd1;
              if (wk == K_PAD || hb == 2'd3) begin
                hb <= 2'd0;
                unique case (wk)
                  K_HDR: if (op == 8'h0A) begin
                    k    <= 24'd0;
                    klen <= fixed ? 24'd512 : tlen[23:0];
                    wend <= 1'b0;
                    d_ok <= 1'b1;
                    tdat <= 1'b1;
                    st   <= S_DOUT;
                  end else wk <= K_EOM;
                  K_PAD:   wk <= K_TRL;
                  K_TRL:   wk <= K_EOM;
                  default: ex <= X_WN;
                endcase
              end
            end else if (!f_pend && fs == F_IDLE) begin
              f_go   <= 1'b1;
              f_pend <= 1'b1;
            end
            X_WN: begin
              pos <= pos + rec;
              wok <= 1'b1;
              if (op == 8'h19 || last_q) st <= S_FIN;
              else begin
                cnt <= cnt - 24'd1;
                ex  <= X_WS;
              end
            end

            // four bytes at the position (forward) or before it (backward)
            X_HQ: begin
              rinfo <= left;
              if (!rev && hb == 2'd0 && at_end) begin
                res <= code == 3'd3 ? RS_GOOD : RS_EOD;
                st  <= S_FIN;
              end else if (rev && hb == 2'd0 && at_bot) begin
                res <= RS_BOT;
                st  <= S_FIN;
              end else if (rev && hb == 2'd0 && near_bot) begin
                res <= RS_MED;
                st  <= S_FIN;
              end else if (fs == F_IDLE) begin
                f_go   <= 1'b1;
                f_pend <= 1'b1;
                ex     <= X_HW;
              end
            end
            X_HW: if (f_err) begin
              res <= RS_MED;
              st  <= S_FIN;
            end else if (f_ok) begin
              hdr <= {f_q, hdr[31:8]};
              hb  <= hb + 2'd1;
              ex  <= hb == 2'd3 ? X_HD : X_HQ;
            end

            X_HD: begin
              rec <= 32'd8 + hdr + {31'd0, hdr[0]};
              if (hdr == 32'd0) begin
                pos <= rev ? pos - 32'd4 : pos + 32'd4;
                hb  <= 2'd0;
                if (op == 8'h08 || code == 3'd0) begin
                  res <= RS_FM;
                  st  <= S_FIN;
                end else if (code == 3'd1 && last_q) st <= S_FIN;
                else begin
                  if (code == 3'd1) cnt <= cnt - 24'd1;
                  ex <= X_HS;
                end
              end else if (hdr == 32'hFFFF_FFFF && !rev) begin
                res <= code == 3'd3 ? RS_GOOD : RS_EOD;
                st  <= S_FIN;
              end else if (hdr[31:24] != 8'd0) begin
                res <= RS_MED;
                st  <= S_FIN;
              end else ex <= X_AS;
            end

            X_HS: ex <= X_HQ;
            X_AS: ex <= X_ADV;

            // a record: past it, or its bytes
            X_ADV: begin
              hb <= 2'd0;
              if (rec_over) begin
                res <= RS_MED;
                st  <= S_FIN;
              end else if (op == 8'h08) begin
                if (fixed && hdr != 32'd512) begin
                  pos <= pos + rec;
                  res <= RS_ILI;
                  st  <= S_FIN;
                end else begin
                  q    <= pos + 32'd4;
                  k    <= 24'd0;
                  klen <= fixed ? 24'd512 : hdr[23:0] < tlen[23:0] ? hdr[23:0] : tlen[23:0];
                  d_ok <= 1'b0;
                  tdat <= 1'b1;
                  st   <= S_DIN;
                end
              end else begin
                pos <= rev ? pos - rec : pos + rec;
                if (code == 3'd0 && last_q) st <= S_FIN;
                else begin
                  if (code == 3'd0) cnt <= cnt - 24'd1;
                  ex <= X_HS;
                end
              end
            end

            // past the record whose bytes went out
            X_RN: begin
              pos <= pos + rec;
              hb  <= 2'd0;
              if (var_rd) begin
                rinfo <= tlen - hdr;
                res   <= hdr != tlen && !(sili && hdr < tlen) ? RS_ILI : RS_GOOD;
                st    <= S_FIN;
              end else if (last_q) st <= S_FIN;
              else begin
                cnt <= cnt - 24'd1;
                ex  <= X_HS;
              end
            end
            default: ex <= X_GO;
          endcase
        end

        // the sense of how the command ended
        // (a write command's window goes back first)
        S_FIN: if (wcmd && !wbd) begin
          tdat <= 1'b0;
          st   <= S_WB;
        end else begin
          chk    <= res != RS_GOOD;
          s_val  <= res != RS_GOOD && res != RS_UA && res != RS_POS;
          info   <= res == RS_GOOD || res == RS_UA || res == RS_POS ? 32'd0 : rinfo;
          s_fm   <= res == RS_FM;
          s_eom  <= res == RS_EOD || res == RS_BOT || res == RS_EOM;
          s_ili  <= res == RS_ILI;
          tdat   <= 1'b0;
          // writing may follow where the tape went forward
          if (mcmd && !wcmd && res != RS_UA) wok <= !rev && res != RS_MED;
          unique case (res)
            RS_FM:   {s_key, s_asc, s_ascq} <= {4'h0, 8'h00, 8'h01};
            RS_EOD:  {s_key, s_asc, s_ascq} <= {4'h8, 8'h00, 8'h05};
            RS_BOT:  {s_key, s_asc, s_ascq} <= {4'h0, 8'h00, 8'h04};
            RS_MED:  {s_key, s_asc, s_ascq} <= {4'h3, 8'h11, 8'h00};
            RS_UA:   {s_key, s_asc, s_ascq} <= {4'h6, 8'h28, 8'h00};
            RS_EOM:  {s_key, s_asc, s_ascq} <= {4'h0, 8'h00, 8'h02};
            RS_POS:  {s_key, s_asc, s_ascq} <= {4'h5, 8'h3B, 8'h00};
            default: {s_key, s_asc, s_ascq} <= {4'h0, 8'h00, 8'h00};
          endcase
          st <= S_STAT;
        end

        S_WB: if (!f_pend && fs == F_IDLE) begin
          if (wbi) begin
            wbd <= 1'b1;
            st  <= S_FIN;
          end else begin
            f_go   <= 1'b1;
            f_pend <= 1'b1;
            wbi    <= 1'b1;
          end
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

      if (st != S_FREE && img_mounted) swp <= 1'b1;

      // ATN between bytes: take the message, then carry on
      if (xfer && st != S_MSGO && hs == H_SET && !i_ack && i_atn && phase == phase_q && dly == '0) begin
        if (st != S_REJ) ret <= st;
        st <= S_MSGO;
      end
    end
    // a new tape or a bus reset rewinds
    if (!por_n || img_mounted || i_rst) begin
      pos <= 32'd0;
      wok <= 1'b0;
    end
  end

  // the fetch: a header byte, or the next byte of a record
  assign f_a   = st == S_DIN ? q + {8'd0, k} : wcmd ? wa : rev ? pos - 32'd4 + {30'd0, hb} : pos + {30'd0, hb};
  assign f_rev = rev && st != S_DIN;
  // or the byte stored: data, or of a header, pad, trailer or marker
  assign f_wr  = wcmd && st != S_WB;
  assign f_wb  = st == S_WB;
  always_comb begin
    unique case (wk)
      K_EOM:   f_d = st == S_DOUT ? din : 8'hFF;
      K_PAD:   f_d = st == S_DOUT ? din : 8'h00;
      default: f_d = st == S_DOUT ? din : hdr[8 * hb +: 8];
    endcase
  end

  logic unused;
  assign unused = ^{img_size[63:32], sd_buff_addr[13:12], c3, b1[4:3], rec[31:24], hdr[31:24], tlen[31:24], ms_bdl[2:0]};

endmodule
`default_nettype wire
