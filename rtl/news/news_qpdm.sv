// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The two Am95C60 QPDMs of the NWB-251, four planes each, working as one
// engine on 8-plane pixels in DDR3: the instructions NEWS-OS uses (Set Color
// and Activity Bits, Block Size, Character Font Base, Line Style and Phase,
// Clipping, Filled Rectangle, Copy Block, Input and Output Block by plane,
// Line, Line Current, Point, Point Current, Move Pen; the rest of the set-up
// instructions are taken and ignored), their FIFOs and status.
//
//  host ports --> instruction FIFO (16) --> decoder --> block engine --+
//      |      --> Block In FIFO (4) ------------------->   line engine --+--> m_* (DDR3)
//      `----- <-- Block Out FIFO (4) <-------------------'
//
// Pixel (x, y) is byte BASE * 8 + 2048 (y mod 1024) + (x mod 2048); bit k of
// it is bit k of the bit operands: chip 0 (QPDM position 0) has bits 3-0,
// chip 1 bits 7-4, the high bit of a chip's nibble is its plane 0.
//
// Ports (off, byte): 00 instruction (W) and chip 0's status (R), 02 Block In
// (W) and Out (R), 04/06 register address and data, both chips; 30-36 the
// same for chip 1 alone, 38-3E for chip 0 alone. Alone, only Set QPDM
// Position is taken as an instruction. A Block In word that finds the FIFO
// full, and a Block Out read that finds it empty while an Output Block is
// to come, are held until there is room or data.
//
// A block (Filled Rectangle, Copy Block, Block I/O) goes a row at a time:
// the source row (DDR3 or host words) is put into eight byte lanes by its
// place in the destination, then the destination is read, combined and
// written back in bursts of up to 32 words. Rows go upwards when the copy
// moves down, so that overlapping operands come out as from an untouched
// source. A block with a corner outside 0-4095 draws nothing (Block I/O
// still moves its words). Lines step the major axis a pixel a time, the minor
// axis when the error term is above 0, through a one-word cache; a pixel
// outside 0-4095 ends the instruction.
`default_nettype none

module news_qpdm #(
  parameter logic [28:0] BASE = 29'h0610_0000     // byte 0x30800000
) (
  input  logic         clk,
  input  logic         por_n,
  input  logic         rst_n,
  input  logic         split,       // no burst across pixel 1280 of a line; steady

  input  logic         sel,
  input  logic         we,
  input  logic [5:1]   off,
  input  logic [15:0]  wd,
  output logic [15:0]  rd,
  output logic         ack,
  output logic         irq,
  input  logic         vs,          // the raster's vertical sync, in clk

  output logic         m_rd,
  output logic         m_we,
  output logic [28:0]  m_addr,
  output logic [7:0]   m_burst,
  output logic [63:0]  m_din,
  output logic [7:0]   m_be,
  input  logic         m_busy,
  input  logic         m_rdy,
  input  logic [63:0]  ddr_dout
);

  typedef logic signed [13:0] crd_t;    // a coordinate as the chips keep it

  localparam logic [6:0] O_SCOL = 7'h20, O_SBLK = 7'h22, O_SFBC = 7'h23, O_SLS = 7'h25, O_SLSP = 7'h26,
                         O_SSCL = 7'h29, O_SACT = 7'h30, O_CCLP = 7'h34, O_DPEL = 7'h36, O_SPOS = 7'h38,
                         O_SSTK = 7'h39, O_LINC = 7'h0C, O_PNTC = 7'h0E, O_MOVE = 7'h40, O_LINE = 7'h4C,
                         O_PNT  = 7'h4E, O_RECT = 7'h50, O_INB  = 7'h58, O_OUTB = 7'h5A, O_COPY = 7'h5C,
                         O_SCLP = 7'h64;

  // One bit of Figure 8-1, all planes of eight pixels at once.
  function automatic logic [63:0] rop(input logic [2:0] f, input logic [63:0] s, input logic [63:0] d,
                                      input logic [63:0] c);
    unique case (f)
      3'd0:    rop = s;
      3'd1:    rop = s | d;
      3'd2:    rop = s & d;
      3'd3:    rop = s ^ d;
      3'd4:    rop = d & ~s;
      3'd5:    rop = (d & ~s) | (s & c);
      3'd6:    rop = d | (s & c);
      default: rop = d ^ (s & c);
    endcase
  endfunction

  // ============================================================ host ports
  logic        acc, both, alone1, alone0, p_ins, p_blk, p_ra, p_rd_, take_in, take_out, out_soon;

  assign acc    = sel && !ack;
  assign both   = off[5:4] == 2'b00;
  assign alone1 = off[5:3] == 3'b110;
  assign alone0 = off[5:3] == 3'b111;
  assign p_ins  = off[2:1] == 2'd0;
  assign p_blk  = off[2:1] == 2'd1;
  assign p_ra   = off[2:1] == 2'd2;
  assign p_rd_  = off[2:1] == 2'd3;

  // FIFOs: instruction 16, Block In 4, Block Out 4.
  // Justification: (reg-a) the words and their pointers.
  (* ramstyle = "MLAB, no_rw_check" *) logic [15:0] iq [16];
  logic [4:0]  iq_w, iq_r;
  logic [15:0] bi [4], bo [4];
  logic [2:0]  bi_w, bi_r, bo_w, bo_r;
  logic        iq_full, iq_empty, bi_full, bi_empty, bo_full, bo_empty, iq_pop, bi_pop, bo_push;
  logic [15:0] iq_q, bi_q, bo_d;

  assign iq_full  = iq_w == (iq_r ^ 5'h10);
  assign iq_empty = iq_w == iq_r;
  assign bi_full  = bi_w == (bi_r ^ 3'h4);
  assign bi_empty = bi_w == bi_r;
  assign bo_full  = bo_w == (bo_r ^ 3'h4);
  assign bo_empty = bo_w == bo_r;
  assign iq_q     = iq[iq_r[3:0]];
  assign bi_q     = bi[bi_r[1:0]];

  logic eng_rst;      // the chips' reset: the board's, or register 27
  logic push_i;
  assign push_i   = acc && we && both && p_ins && !iq_full;
  assign take_in  = acc && we && (both || alone1 || alone0) && p_blk && !bi_full;
  assign take_out = acc && !we && both && p_blk && !bo_empty;

  always_ff @(posedge clk) if (push_i) iq[iq_w[3:0]] <= wd;
  always_ff @(posedge clk) begin
    if (eng_rst) iq_w <= '0;
    else if (push_i) iq_w <= iq_w + 5'd1;
  end
  always_ff @(posedge clk) begin
    if (eng_rst) iq_r <= '0;
    else if (iq_pop) iq_r <= iq_r + 5'd1;
  end
  always_ff @(posedge clk) if (take_in) bi[bi_w[1:0]] <= wd;
  always_ff @(posedge clk) begin
    if (eng_rst) bi_w <= '0;
    else if (take_in) bi_w <= bi_w + 3'd1;
  end
  always_ff @(posedge clk) begin
    if (eng_rst) bi_r <= '0;
    else if (bi_pop) bi_r <= bi_r + 3'd1;
  end
  always_ff @(posedge clk) if (bo_push) bo[bo_w[1:0]] <= bo_d;
  always_ff @(posedge clk) begin
    if (eng_rst) bo_w <= '0;
    else if (bo_push) bo_w <= bo_w + 3'd1;
  end
  always_ff @(posedge clk) begin
    if (eng_rst) bo_r <= '0;
    else if (take_out) bo_r <= bo_r + 3'd1;
  end

  // ------------------------------------------------------------ registers
  // Justification: (reg-a) register address, interrupt enables, requests,
  // the chips' positions.
  logic [5:0]  ra;
  logic [9:0]  ie, req;
  logic [1:0]  pos0, pos1;
  logic        vs_q, idle, dmx_ev, out_blk;
  // the host's side of a block transfer: words a row, the place; DREQ is
  // for these words only
  // Justification: (reg-a) the words of the block transfer still to pass.
  logic        hx_on, hx_out, hx_last, hx_step;
  logic [9:0]  hx_wpr, hx_col;
  logic [13:0] hx_h, hx_row;
  logic [15:0] status;

  always_ff @(posedge clk) begin
    if (!rst_n) ra <= '0;
    else if (acc && we && p_ra) ra <= wd[5:0];
  end
  always_ff @(posedge clk) begin
    if (!rst_n) ie <= '0;
    else if (acc && we && p_rd_ && (both || alone0) && ra == 6'd26) ie <= wd[9:0];
  end
  assign eng_rst = !rst_n || (acc && we && p_rd_ && (both || alone0) && ra == 6'd27);

  always_ff @(posedge clk) vs_q <= vs;
  // FRAMEI, VBLKI: each frame; IDLEI: the engine waits for an instruction;
  // DMXI. Acknowledged through register 30.
  always_ff @(posedge clk) begin
    if (!rst_n) req <= '0;
    else begin
      if (acc && we && p_rd_ && both && ra == 6'd30) req <= req & ~wd[9:0];
      if (vs && !vs_q) req[8] <= 1'b1;
      if (!vs && vs_q) req[5] <= 1'b1;
      if (idle)        req[1] <= 1'b1;
      if (dmx_ev)      req[3] <= 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) {pos1, pos0} <= 4'b0100;
    else if (acc && we && p_ins && wd[6:0] == O_SPOS && wd[15:12] == 4'd0) begin
      if (alone0) pos0 <= wd[11:10];
      if (alone1) pos1 <= wd[11:10];
    end
  end

  assign status = {hx_on && (hx_out ? 3'(bo_w - bo_r) >= 3'd2 || (!bo_empty && hx_last) : 3'(bi_w - bi_r) <= 3'd2),
                   !iq_full, 3'd0, idle, 1'b0, req[8:1], |(req & ie)};
  assign irq    = |(req & ie);

  // A read of Block Out waits while an Output Block is on its way.
  always_ff @(posedge clk) begin
    if (!rst_n) ack <= 1'b0;
    else if (!acc) ack <= 1'b0;
    else if (we)   ack <= !p_blk || !bi_full;
    else           ack <= !(both && p_blk) || !bo_empty || !out_soon;
  end
  always_ff @(posedge clk) begin
    if (p_ins)             rd <= status;
    else if (p_blk)        rd <= bo_empty ? 16'd0 : bo[bo_r[1:0]];
    else if (p_ra)         rd <= {10'd0, ra};
    else                   rd <= 16'd0;
  end

  // ============================================================ decoder
  // The instruction word and up to four operand words; a Line, Line Current
  // or Point with C set on its last Y takes another set.
  typedef enum logic [3:0] {D_OP, D_ARG, D_EXEC, D_WAIT} dst_e;
  dst_e dst;
  logic [15:0] w0;
  logic [15:0] a [4];
  logic [2:0]  na, need;
  logic [6:0]  opc;
  logic        go, done, more;

  assign opc = w0[6:0];
  always_comb begin
    unique case (iq_q[6:0])
      O_SCOL, O_SACT, O_SLSP, O_DPEL:            need = 3'd1;
      O_SBLK, O_SFBC, O_MOVE, O_INB, O_OUTB,
      O_LINC, O_PNT:                             need = 3'd2;
      O_SLS, O_SSTK:                             need = 3'd3;
      O_SSCL:                                    need = iq_q[7] ? 3'd3 : 3'd2;
      O_LINE, O_RECT, O_COPY, O_SCLP:            need = 3'd4;
      default:                                   need = 3'd0;
    endcase
  end
  assign more   = (opc == O_LINE) ? a[3][15] : (opc == O_LINC || opc == O_PNT) ? a[1][15] : 1'b0;
  assign iq_pop = !iq_empty && (dst == D_OP || dst == D_ARG);

  // Justification: (reg-a) the instruction taken and its operands.
  logic [2:0] need_q;
  always_ff @(posedge clk) begin
    if (eng_rst) begin
      dst <= D_OP; na <= '0;
    end else begin
      unique case (dst)
        D_OP: if (!iq_empty) begin
          w0 <= iq_q; need_q <= need; na <= '0;
          dst <= need == 3'd0 ? D_EXEC : D_ARG;
        end
        D_ARG: if (!iq_empty) begin
          a[na[1:0]] <= iq_q; na <= na + 3'd1;
          if (na + 3'd1 == need_q) dst <= D_EXEC;
        end
        D_EXEC: dst <= D_WAIT;
        D_WAIT: if (done) begin
          na <= '0;
          dst <= more ? D_ARG : D_OP;
        end
        default: dst <= D_OP;
      endcase
    end
  end
  assign go   = dst == D_EXEC;
  assign idle = dst == D_OP && iq_empty;

  // A Block Out read waits while the engine has work that may be an Output Block.
  assign out_soon = out_blk || !iq_empty || dst != D_OP;

  // ------------------------------------------------------------ state
  // Justification: (reg-a) the chips' drawing state.
  logic [7:0]  act, col;
  logic [1:0]  fp;
  crd_t        cpp_x, cpp_y, blk_w, blk_h, cl_x0, cl_y0, cl_x1, cl_y1;
  logic        clip_on;
  logic [11:0] ls_dash, ls_space, ls_dot, lsc;
  logic [1:0]  lss;

  // A standard operand address pair: relative mode adds the reference.
  function automatic crd_t ea(input logic [1:0] am, input logic [13:0] v, input crd_t rv);
    ea = (am == 2'b10) ? crd_t'(v + rv) : crd_t'(v);
  endfunction

  crd_t p0x, p0y, p1x, p1y;     // first and second pair, as the instruction takes them
  always_comb begin
    unique case (opc)
      O_LINC: begin
        p0x = cpp_x; p0y = cpp_y;
        p1x = ea(a[0][15:14], a[0][13:0], cpp_x); p1y = ea(a[0][15:14], a[1][13:0], cpp_y);
      end
      O_OUTB, O_INB, O_PNT, O_MOVE, O_SBLK: begin
        p0x = ea(a[0][15:14], a[0][13:0], cpp_x); p0y = ea(a[0][15:14], a[1][13:0], cpp_y);
        p1x = p0x; p1y = p0y;
      end
      default: begin            // the second pair is relative to the first
        p0x = ea(a[0][15:14], a[0][13:0], cpp_x); p0y = ea(a[0][15:14], a[1][13:0], cpp_y);
        p1x = ea(a[2][15:14], a[2][13:0], p0x);   p1y = ea(a[2][15:14], a[3][13:0], p0y);
      end
    endcase
  end

  function automatic logic [7:0] nib(input logic [15:0] w, input logic [1:0] p0, input logic [1:0] p1);
    nib = {4'(w >> {p1, 2'b00}), 4'(w >> {p0, 2'b00})};
  endfunction

  logic       l_abort;          // a pixel of this instruction was outside 0-4095
  logic       dmx_ev_l, blk_busy;
  logic       blk_go, lin_go, pnt_go;
  assign blk_go = go && (opc == O_RECT || opc == O_COPY || opc == O_INB || opc == O_OUTB);
  assign lin_go = go && !l_abort && (opc == O_LINE || opc == O_LINC);
  assign pnt_go = go && !l_abort && (opc == O_PNT || opc == O_PNTC);

  always_ff @(posedge clk) begin
    if (eng_rst) begin
      act <= '0; col <= '0; fp <= '0; clip_on <= 1'b0;
      cpp_x <= '0; cpp_y <= '0; blk_w <= '0; blk_h <= '0;
      cl_x0 <= '0; cl_y0 <= '0; cl_x1 <= '0; cl_y1 <= '0;
      ls_dash <= '0; ls_space <= '0; ls_dot <= '0;
    end else if (go) begin
      unique case (opc)
        O_SCOL:  if (w0[15:12] == 4'd0) col <= nib(a[0], pos0, pos1);
        O_SACT:  if (w0[15:12] == 4'd0) act <= nib(a[0], pos0, pos1);
        O_SBLK:  begin blk_w <= p0x; blk_h <= p0y; end
        O_SFBC:  fp <= w0[15:14];
        O_SLS:   begin ls_dash <= a[0][11:0]; ls_space <= a[1][11:0]; ls_dot <= a[2][11:0]; end
        O_CCLP:  clip_on <= w0[7];
        O_SCLP:  begin
          cl_x0 <= p0x; cl_y0 <= p0y; cl_x1 <= p1x; cl_y1 <= p1y; clip_on <= w0[7];
          cpp_x <= p0x; cpp_y <= p0y;
        end
        O_MOVE, O_PNT: if (!l_abort) begin cpp_x <= p0x; cpp_y <= p0y; end
        O_RECT, O_COPY: begin cpp_x <= p0x; cpp_y <= p0y; end
        O_LINE, O_LINC: if (!l_abort) begin cpp_x <= p1x; cpp_y <= p1y; end
        default: ;
      endcase
    end
  end

  // ============================================================ DDR3 master
  // One user at a time: the block engine (bursts) or the line cache.
  logic        b_rd, b_we, c_rd, c_we, line_mode;
  logic [28:0] b_addr, c_addr;
  logic [7:0]  b_burst, b_be, c_be;
  logic [63:0] b_din, c_din;
  assign m_rd    = line_mode ? c_rd : b_rd;
  assign m_we    = line_mode ? c_we : b_we;
  assign m_addr  = line_mode ? c_addr : b_addr;
  assign m_burst = line_mode ? 8'd1 : b_burst;
  assign m_din   = line_mode ? c_din : b_din;
  assign m_be    = line_mode ? c_be : b_be;

  // ============================================================ block engine
  typedef enum logic [4:0] {B_IDLE, B_SETUP, B_ROW, B_RSEL, B_SRC0, B_SRC, B_SRCW, B_HOST, B_DST0, B_DST, B_DSTW,
                            B_RDL, B_CALC, B_PUT, B_ORD, B_OCALC, B_OPUT, B_NEXT, B_DONE} bst_e;
  bst_e bst;

  // Justification: (reg-a) the operation's geometry, worked out once; the
  // place in the block.
  logic [2:0]  b_op;
  logic        b_src, b_host, b_out, b_si, b_sp, b_up, b_noclip, b_dmx;
  crd_t        d_x, d_y, s_x, s_y, b_w, b_h;
  logic [13:0] row;
  logic [8:0]  ns, nd, k, kd, ck;     // source and destination words, place
  logic [2:0]  rot;
  logic [7:0]  sbase;                 // lane word of source word 0
  logic signed [14:0] lo, hi;         // destination columns drawn
  logic [9:0]  ys, yd;
  logic        row_ok;
  logic [5:0]  chunk;                 // words in the burst, 1-32
  logic [5:0]  got;
  logic [9:0]  owords, oc;            // Output Block: words a row, the word

  function automatic logic signed [14:0] w15(input crd_t v);
    w15 = 15'(v);
  endfunction
  // inside 0-4095
  function automatic logic in4k(input logic signed [14:0] v);
    in4k = v >= 15'sd0 && v <= 15'sd4095;
  endfunction

  logic signed [14:0] cx0, cx1;
  always_comb begin
    cx0 = (b_noclip || !clip_on) ? 15'sd0 : w15(cl_x0) - w15(d_x);
    cx1 = (b_noclip || !clip_on) ? w15(b_w) - 15'sd1 : w15(cl_x1) - w15(d_x);
  end

  // the rows, in the order that keeps the source whole
  crd_t       r_dy;
  logic [9:0] r_sy;
  assign r_dy = crd_t'(b_up ? d_y + b_h - 14'sd1 - crd_t'(row) : d_y + crd_t'(row));
  assign r_sy = 10'(b_up ? s_y + b_h - 14'sd1 - crd_t'(row) : s_y + crd_t'(row));

  // ------------------------------------------------------------ host words
  assign hx_last = hx_col + 10'd1 == hx_wpr && hx_row + 14'd1 == hx_h;
  assign hx_step = hx_on && (hx_out ? take_out : take_in);
  always_ff @(posedge clk) begin
    if (eng_rst) hx_on <= 1'b0;
    else if (blk_go && (opc == O_INB || opc == O_OUTB)) begin
      hx_on  <= blk_w > 14'sd0 && blk_h > 14'sd0;
      hx_out <= opc == O_OUTB;
      hx_wpr <= 10'((w15(blk_w) + 15'sd15) >>> 4);
      hx_h   <= blk_h;
      hx_col <= '0;
      hx_row <= '0;
    end else if (hx_step) begin
      if (hx_last) hx_on <= 1'b0;
      if (hx_col + 10'd1 == hx_wpr) begin hx_col <= '0; hx_row <= hx_row + 14'd1; end
      else hx_col <= hx_col + 10'd1;
    end
  end

  // ------------------------------------------------------------ lanes
  // Eight byte lanes of 256 words: a destination row, by pixel x mod 2048.
  logic [7:0]       ln_we;
  logic [7:0][7:0]  ln_wa, ln_d, ln_q;
  logic [7:0]       ln_ra;
  logic [63:0]      sbeat;
  logic             sput;

  genvar gl;
  generate
    for (gl = 0; gl < 8; gl = gl + 1) begin : g_lane
      (* ramstyle = "M10K, no_rw_check" *) logic [7:0] mem [256];
      always_ff @(posedge clk) if (ln_we[gl]) mem[ln_wa[gl]] <= ln_d[gl];
      always_ff @(posedge clk) ln_q[gl] <= mem[ln_ra];
    end
  endgenerate

  // Source word k, byte j goes to lane (j + rot) mod 8, at word sbase + k, one
  // more where the lane is below rot. Bytes outside the block need no mask:
  // the source row wraps at 2048 pixels as the lanes do, so such a byte holds
  // the pixel that belongs there, and only the block's columns are written.
  always_comb begin
    for (int l = 0; l < 8; l++) begin
      logic [2:0] j;
      j = 3'(l) - rot;
      ln_d[l]  = sbeat[8 * j +: 8];
      ln_wa[l] = sbase + k[7:0] + {7'd0, 3'(l) < rot};
      ln_we[l] = sput;
    end
  end

  // host word: two source words of 8 pixels; bit 15 is the leftmost
  logic [63:0] hbeat;
  always_comb
    for (int j = 0; j < 8; j++) hbeat[8 * j +: 8] = {8{bi_q[15 - j - (k[0] ? 8 : 0)]}};

  // ------------------------------------------------------------ destination
  (* ramstyle = "MLAB, no_rw_check" *) logic [63:0] dbuf [32];
  logic [63:0] dq, sq, res, beat_q;
  logic [7:0]  be_q, dmask;
  // Justification: (reg-b) a beat a clock late into dbuf, off the hold path
  // from the memory port; B_CALC reads the last word two clocks after it comes.
  logic [63:0] dw_d;
  logic [4:0]  dw_a;
  logic        dw_we;
  always_ff @(posedge clk) begin
    dw_we <= m_rdy && bst == B_DSTW;
    dw_a  <= got[4:0];
    dw_d  <= ddr_dout;
  end
  always_ff @(posedge clk) if (dw_we) dbuf[dw_a] <= dw_d;
  assign dq = dbuf[kd[4:0] - ck[4:0]];

  // the source as the planes take it
  always_comb begin
    for (int i = 0; i < 8; i++) begin
      logic [7:0] v;
      v = b_src || b_host ? ln_q[i] : 8'hFF;
      if (b_sp) v = {{4{v[7 - fp]}}, {4{v[3 - fp]}}};
      if (b_si) v = ~v;
      sq[8 * i +: 8] = v;
    end
  end
  // the pixels of word kd that are drawn
  always_comb begin
    for (int i = 0; i < 8; i++) begin
      logic signed [14:0] c;
      c = {3'd0, kd, 3'(i)} - {12'd0, d_x[2:0]};
      dmask[i] = c >= lo && c <= hi;
    end
  end
  assign res = b_host ? sq : rop(b_op, sq, dq, {8{col}});

  // ------------------------------------------------------------ control
  logic b_done;

  always_ff @(posedge clk) begin
    if (!por_n || eng_rst) begin
      bst <= B_IDLE;
    end else begin
      unique case (bst)
        B_IDLE: if (blk_go) bst <= B_SETUP;
        B_SETUP: bst <= B_ROW;
        B_ROW:  bst <= (b_w <= 14'sd0 || b_h <= 14'sd0 || row == 14'(b_h)) ? B_DONE : B_RSEL;
        B_RSEL: begin
          if (b_host)                bst <= B_HOST;
          else if (b_out || (b_src && row_ok)) bst <= B_SRC0;
          else                       bst <= row_ok ? B_DST0 : B_NEXT;
        end
        // bursts of source words, or host words
        B_SRC0: bst <= B_SRC;
        B_SRC:  if (!m_busy) bst <= B_SRCW;
        B_SRCW: if (m_rdy && got + 6'd1 == chunk)
                  bst <= (k + 9'd1 != ns) ? B_SRC0 : b_out ? B_ORD : B_DST0;
        B_HOST: if (!bi_empty && k[0] && k + 9'd1 == ns) bst <= row_ok ? B_DST0 : B_NEXT;
        // a burst of destination words, then the same words written
        B_DST0: bst <= B_DST;
        B_DST:  if (!m_busy) bst <= B_DSTW;
        B_DSTW: if (m_rdy && got + 6'd1 == chunk) bst <= B_RDL;
        B_RDL:  bst <= B_CALC;
        B_CALC: bst <= B_PUT;
        B_PUT:  if (!m_busy) bst <= (kd + 9'd1 == nd) ? B_NEXT : (kd + 9'd1 == ck + {3'd0, chunk}) ? B_DST0 : B_RDL;
        // Output Block: two lane words make a host word
        B_ORD:  bst <= B_OCALC;
        B_OCALC: bst <= kd[0] ? B_OPUT : B_ORD;
        B_OPUT: if (!bo_full) bst <= (oc + 10'd1 == owords) ? B_NEXT : B_ORD;
        B_NEXT: bst <= B_ROW;
        B_DONE: bst <= B_IDLE;
        default: bst <= B_IDLE;
      endcase
    end
  end
  assign b_done = bst == B_DONE;

  always_ff @(posedge clk) begin
    if (bst == B_IDLE && blk_go) begin
      b_src  <= opc == O_COPY || opc == O_OUTB;
      b_host <= opc == O_INB;
      b_out  <= opc == O_OUTB;
      b_op   <= w0[10:8];
      b_si   <= opc == O_COPY && w0[14];
      b_sp   <= opc == O_COPY && w0[15];
      b_noclip <= opc != O_RECT && opc != O_COPY;
      if (opc == O_RECT) begin
        d_x <= p0x; d_y <= p0y; b_w <= crd_t'(p1x - p0x + 14'sd1); b_h <= crd_t'(p1y - p0y + 14'sd1);
      end else begin
        d_x <= opc == O_COPY ? p1x : p0x; d_y <= opc == O_COPY ? p1y : p0y;
        b_w <= blk_w; b_h <= blk_h;
      end
      s_x <= p0x; s_y <= p0y;
      b_up <= opc == O_COPY && p1y > p0y;
    end
  end

  // corners inside 0-4095
  always_ff @(posedge clk) begin
    if (bst == B_SETUP)
      b_dmx <= b_w > 14'sd0 && b_h > 14'sd0 &&
               !(in4k(w15(d_x)) && in4k(w15(d_y)) && in4k(w15(d_x) + w15(b_w) - 15'sd1) && in4k(w15(d_y) + w15(b_h) - 15'sd1)
                 && (!b_src || (in4k(w15(s_x)) && in4k(w15(s_y)) && in4k(w15(s_x) + w15(b_w) - 15'sd1)
                                && in4k(w15(s_y) + w15(b_h) - 15'sd1))));
  end
  assign dmx_ev = (bst == B_RSEL && b_dmx && row == 14'd0) || dmx_ev_l;

  always_ff @(posedge clk) begin
    if (bst == B_SETUP) begin
      // lane rotation and base: target of source byte j of word k is 8k + j - (s_x mod 8) + T0
      logic signed [14:0] t0;
      t0    = b_out ? 15'sd0 : w15(d_x);
      rot   <= 3'(t0 - (b_host ? 15'sd0 : {12'd0, s_x[2:0]}));
      sbase <= 8'((t0 - (b_host ? 15'sd0 : {12'd0, s_x[2:0]})) >>> 3);
      lo    <= b_out ? 15'sd0 : (cx0 > 15'sd0 ? cx0 : 15'sd0);
      hi    <= b_out ? w15(b_w) - 15'sd1 : (cx1 < w15(b_w) - 15'sd1 ? cx1 : w15(b_w) - 15'sd1);
      owords <= 10'((w15(b_w) + 15'sd15) >>> 4);
    end
  end
  // words: source (from s_x), destination (from d_x)
  always_ff @(posedge clk) begin
    if (bst == B_SETUP) begin
      ns <= b_host ? 9'(((w15(b_w) + 15'sd15) >>> 4) << 1) : 9'((w15(b_w) - 15'sd1 + {12'd0, s_x[2:0]}) >>> 3) + 9'd1;
      nd <= b_out ? 9'd0 : 9'((w15(b_w) - 15'sd1 + {12'd0, d_x[2:0]}) >>> 3) + 9'd1;
    end
  end

  always_ff @(posedge clk) begin
    if (bst == B_SETUP) row <= '0;
    else if (bst == B_NEXT) row <= row + 14'd1;
  end
  always_ff @(posedge clk) begin
    if (bst == B_ROW) begin
      ys <= r_sy;
      yd <= r_dy[9:0];
      row_ok <= !b_dmx && (b_noclip || !clip_on || (r_dy >= cl_y0 && r_dy <= cl_y1)) && lo <= hi;
    end
  end

  // place in the row
  logic [8:0] s_room, d_room, s_left, d_left;
  // words to the end of the line, or to pixel 1280
  function automatic logic [8:0] room(input logic [7:0] w);
    return (split && w < 8'd160 ? 9'd160 : 9'd256) - {1'b0, w};
  endfunction
  assign s_left = ns - k;
  assign d_left = nd - kd;
  assign s_room = room(8'(s_x[10:3] + k[7:0]));
  assign d_room = room(8'(d_x[10:3] + kd[7:0]));

  always_ff @(posedge clk) begin
    if (bst == B_RSEL) begin
      k <= '0; kd <= '0; ck <= '0; oc <= '0;
    end else begin
      if ((bst == B_SRCW && m_rdy) || (bst == B_HOST && !bi_empty)) k <= k + 9'd1;
      if (bst == B_DST0) ck <= kd;
      if (bst == B_PUT && !m_busy) kd <= kd + 9'd1;
      if (bst == B_OCALC) kd <= kd + 9'd1;
      if (bst == B_OPUT && !bo_full) oc <= oc + 10'd1;
    end
  end
  always_ff @(posedge clk) begin
    if (bst == B_SRC || bst == B_DST) got <= '0;
    else if (m_rdy) got <= got + 6'd1;
  end
  // burst length: what is left, no more than 32, not past the end of the line
  always_ff @(posedge clk) begin
    if (bst == B_SRC0 || bst == B_DST0) begin
      logic [8:0] l, r;
      l = bst == B_SRC0 ? s_left : d_left;
      r = bst == B_SRC0 ? s_room : d_room;
      if (r < l) l = r;
      chunk <= l > 9'd32 ? 6'd32 : 6'(l);
    end
  end

  assign sbeat   = b_host ? hbeat : ddr_dout;
  assign sput    = (bst == B_SRCW && m_rdy) || (bst == B_HOST && !bi_empty);
  assign bi_pop  = bst == B_HOST && !bi_empty && k[0];
  assign ln_ra   = (bst == B_ORD || bst == B_OCALC) ? 8'(kd) : 8'(d_x[10:3] + kd[7:0]);

  assign b_rd    = bst == B_SRC || bst == B_DST;
  assign b_burst = b_we ? 8'd1 : {2'd0, chunk};
  assign b_addr  = BASE + 29'({bst == B_SRC ? ys : yd,
                               bst == B_SRC ? 8'(s_x[10:3] + k[7:0]) : 8'(d_x[10:3] + kd[7:0])});

  // the word written; the planes not active keep what they had
  always_ff @(posedge clk) begin
    if (bst == B_CALC) begin
      beat_q <= (res & {8{act}}) | (dq & ~{8{act}});
      be_q   <= dmask;
    end
  end
  assign b_we  = bst == B_PUT;
  assign b_din = beat_q;
  assign b_be  = be_q;

  // Output Block: bit 15 - i of a word is pixel 16 oc + i; set where an active
  // plane is; nothing past the block
  logic [15:0] ow;
  always_ff @(posedge clk) begin
    if (bst == B_OCALC)
      for (int i = 0; i < 8; i++)
        ow[kd[0] ? 7 - i : 15 - i] <= |(ln_q[i] & act) && !b_dmx &&
                                      {oc, kd[0], 3'(i)} <= 14'(hi);
  end
  assign bo_d    = ow;
  assign bo_push = bst == B_OPUT && !bo_full;

  assign out_blk = bst != B_IDLE && b_out;

  // ============================================================ line engine
  typedef enum logic [3:0] {L_IDLE, L_SETUP, L_SET2, L_PIX, L_TEST, L_HIT, L_WB, L_RD, L_RDW, L_MOD,
                            L_STEP, L_FLUSH, L_DONE} lst_e;
  lst_e lst;

  // Justification: (reg-a) the stepper, the style counters and the cached word.
  crd_t         lx, ly, ex, ey;
  logic         xmaj, sxn, syn, first, styled, ep, l_pnt, draw;
  logic [13:0]  maj, i_n;
  logic signed [16:0] err, e_inc, e_dec;
  // Justification: (reg-b) the line's spans, a clock before the rest of its
  // setup, which takes their sizes.
  logic signed [14:0] l_dx, l_dy;
  logic [2:0]   l_op;
  logic         cv, cdirty;
  logic [17:0]  ca;
  logic [63:0]  cd;
  logic [7:0]   cbe;
  logic [17:0]  pa;

  assign pa = {ly[9:0], lx[10:3]};

  always_ff @(posedge clk) begin
    if (!por_n || eng_rst) begin
      lst <= L_IDLE;
    end else begin
      unique case (lst)
        L_IDLE:  if (lin_go || pnt_go) lst <= L_SETUP;
        L_SETUP: lst <= L_SET2;
        L_SET2:  lst <= L_PIX;
        L_PIX:   lst <= L_TEST;
        L_TEST: begin
          if (!draw)                                       lst <= L_STEP;
          else if (!in4k(w15(lx)) || !in4k(w15(ly)))       lst <= L_FLUSH;
          else if (clip_on && (lx < cl_x0 || lx > cl_x1 || ly < cl_y0 || ly > cl_y1)) lst <= L_STEP;
          else if (cv && ca == pa)                         lst <= L_MOD;
          else if (cv && cdirty)                           lst <= L_WB;
          else                                             lst <= L_RD;
        end
        L_WB:    if (!m_busy) lst <= L_RD;
        L_RD:    if (!m_busy) lst <= L_RDW;
        L_RDW:   if (m_rdy) lst <= L_MOD;
        L_MOD:   lst <= L_STEP;
        L_STEP:  lst <= (i_n == maj || l_pnt) ? L_FLUSH : L_PIX;
        L_FLUSH: if (!(cv && cdirty) || !m_busy) lst <= L_DONE;
        L_DONE:  lst <= L_IDLE;
        default: lst <= L_IDLE;
      endcase
    end
  end

  assign dmx_ev_l = lst == L_TEST && draw && (!in4k(w15(lx)) || !in4k(w15(ly)));
  always_ff @(posedge clk) begin
    if (eng_rst) l_abort <= 1'b0;
    else if (lst == L_TEST && draw && (!in4k(w15(lx)) || !in4k(w15(ly)))) l_abort <= 1'b1;
    else if (dst == D_WAIT && done && !more) l_abort <= 1'b0;
  end

  // the line
  always_ff @(posedge clk) begin
    if (lst == L_IDLE && (lin_go || pnt_go)) begin
      l_pnt  <= pnt_go;
      first  <= opc != O_LINC;
      styled <= lin_go && w0[12];
      ep     <= w0[11];
      l_op   <= w0[10:8];
      lx     <= pnt_go && opc == O_PNTC ? cpp_x : p0x;
      ly     <= pnt_go && opc == O_PNTC ? cpp_y : p0y;
      ex     <= p1x;
      ey     <= p1y;
    end else if (lst == L_SETUP) begin
      l_dx <= w15(ex) - w15(lx);
      l_dy <= w15(ey) - w15(ly);
    end else if (lst == L_SET2) begin
      logic signed [14:0] adx, ady;
      logic [14:0] mj, mn;
      adx = l_dx < 0 ? -l_dx : l_dx; ady = l_dy < 0 ? -l_dy : l_dy;
      sxn <= l_dx < 0; syn <= l_dy < 0;
      xmaj <= adx >= ady;
      mj = adx >= ady ? adx : ady;
      mn = adx >= ady ? ady : adx;
      maj  <= l_pnt ? 14'd0 : mj[13:0];
      err  <= {1'b0, mn, 1'b0} - {2'd0, mj};
      e_inc <= {1'b0, mn, 1'b0};
      e_dec <= {1'b0, mj, 1'b0};
    end else if (lst == L_STEP && !(i_n == maj || l_pnt)) begin
      if (err > 0) begin
        if (xmaj) ly <= syn ? ly - 14'sd1 : ly + 14'sd1;
        else      lx <= sxn ? lx - 14'sd1 : lx + 14'sd1;
      end
      err <= err + e_inc - (err > 0 ? e_dec : 17'sd0);
      if (xmaj) lx <= sxn ? lx - 14'sd1 : lx + 14'sd1;
      else      ly <= syn ? ly - 14'sd1 : ly + 14'sd1;
    end
  end
  always_ff @(posedge clk) begin
    if (lst == L_SETUP) i_n <= '0;
    else if (lst == L_STEP) i_n <= i_n + 14'd1;
  end

  // draw: the first point of a Line always, of a Line Current never; in a
  // style only in a dash or dot, the last point with EP
  always_ff @(posedge clk) begin
    if (lst == L_PIX) begin
      if (i_n == 14'd0 && !first)     draw <= 1'b0;
      else if (l_pnt || !styled)      draw <= 1'b1;
      else                            draw <= lss[0] || i_n == 14'd0 || (i_n == maj && ep);
    end
  end
  // every pixel visited counts, the first of a Line Current not
  always_ff @(posedge clk) begin
    if (eng_rst) begin
      lss <= 2'd1; lsc <= '0;
    end else if (go && opc == O_SLSP) begin
      lss <= w0[13:12]; lsc <= a[0][11:0];
    end else if (lst == L_PIX && styled && !(i_n == 14'd0 && !first)) begin
      if (lsc == 12'd1) begin
        lss <= lss + 2'd1;
        unique case (2'(lss + 2'd1))
          2'd0, 2'd2: lsc <= ls_space;
          2'd1:       lsc <= ls_dash;
          default:    lsc <= ls_dot;
        endcase
      end else lsc <= lsc - 12'd1;
    end
  end

  // the cached word; its address and data mean nothing without cv, so the
  // chips' reset, which comes from the bus, does not reach them
  always_ff @(posedge clk) begin
    if (!por_n || eng_rst) begin
      cv <= 1'b0; cdirty <= 1'b0; cbe <= '0;
    end else begin
      if (lst == L_RDW && m_rdy) begin cv <= 1'b1; cdirty <= 1'b0; cbe <= '0; end
      if ((lst == L_WB && !m_busy) || (lst == L_FLUSH && !m_busy)) begin cdirty <= 1'b0; cbe <= '0; end
      if (lst == L_DONE) cv <= 1'b0;
      if (lst == L_MOD) begin
        cdirty <= 1'b1;
        cbe[lx[2:0]] <= 1'b1;
      end
    end
  end
  always_ff @(posedge clk) begin
    if (lst == L_RDW && m_rdy) begin ca <= pa; cd <= ddr_dout; end
    if (lst == L_MOD) begin
      logic [7:0] o, s;
      o = cd[8 * lx[2:0] +: 8];
      s = 8'(rop(l_op, 64'hFF, {56'd0, o}, {56'd0, col}));
      cd[8 * lx[2:0] +: 8] <= (s & act) | (o & ~act);
    end
  end

  assign line_mode = lst != L_IDLE;
  assign c_rd   = lst == L_RD;
  assign c_we   = lst == L_WB || (lst == L_FLUSH && cv && cdirty);
  assign c_addr = BASE + {11'd0, c_rd ? pa : ca};
  assign c_din  = cd;
  assign c_be   = cbe;


  // ============================================================ done
  // set-up instructions end at once, drawing when the engine comes to rest
  always_ff @(posedge clk) begin
    if (!por_n || eng_rst) blk_busy <= 1'b0;
    else if (blk_go || lin_go || pnt_go) blk_busy <= 1'b1;
    else if (b_done || lst == L_DONE) blk_busy <= 1'b0;
  end
  assign done = dst == D_WAIT && !blk_busy;

endmodule

`default_nettype wire
