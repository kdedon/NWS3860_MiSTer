// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// NWB-225A color frame buffer board with its NWB-280 expansion: 2048 x 1024
// pixels of 8 planes, 1280 x 1024 shown, the raster operation engine of the
// NWB-512 once per plane, a Bt458 palette, a 1 MB font ROM.
//
//  device port -- fifo(1) --> registers --> engine --> m_* --+
//       |                                                    +--> ddr_* (DDR3)
//       |                          news_fbscan <--> s_* -----+
//       |                               `==> clk_pix --> news_ramdac --> vid_*
//       +---- palette ------------------------------------------^
//       +---- font ROM reads --> fg_* (shared SDRAM)
//
// Byte map (2 MB), 16-bit registers. addr[20] = 0 is the font ROM, 1 the
// registers. Raster commands carry data in the address too: A12-A1 is Y, A13
// loads the shift count, A14 starts.
//   00000  W  destination, D11-0 X      18000  W  one pixel, D11-0 X
//   20000  W  source                    40000  W  limit X, rows - 1
//             A14 = 0 read by the host, 1 write; A16 = 1 source is the memory
//   60000  W  mode: A4 X up, A5 Y up, A7 one source word per row,
//             A9 data register, A10 function of plane A3-A1, A11 pixel mode
//   70000  W  a source word for all planes, or the start of a read
//          R  the next word of plane A3-A1
//   80000  R  0 request, 1 executing, 2 vsync, 3 vsync and 4 done interrupts,
//             5 version, 6 color, 7 only 4 planes
//          W  0 engine on, 3 and 4 interrupt enables
//   A0000  W  D15-D8 protected planes
//   C0000  palette chip: 0 address, 2 color, 4 control
//   E0000  W  seven set-up words, not used
//
// A row works through DDR3 bursts of up to 16 words of 16 pixels, read ahead
// in the direction of the copy. The drivers choose that direction so that
// no source is overwritten before it is read; a copy in the other direction
// (a pattern smeared over a row) gives other results than word by word.
// The destination is read only if a function or a protected plane needs it.
//
// With qpdm the board is an NWB-251 in slot SLOT instead: two QPDMs
// (news_qpdm) on the same frame memory, scan-out, palette and font ROM.
// Byte map (2 MB window, as for the NWB-225A):
//   SLOT * 20000          ROM, our own (the board's is not known): 00000107
//                         at 0, board ID 1 at 20; 80000000 at 24 marks the
//                         one directory entry as no module, so the monitor
//                         leaves the board alone and its console stays on
//                         the NWB-512
//   SLOT * 20000 + 10000  00-0E both QPDMs, 30-3E one of them (news_qpdm);
//                         10 palette address, 12 color, 14 control, 16
//                         overlay; 20 control: W 0 nothing, 1 font ROM in
//                         view, 2 QPDMs in reset; R 2 vertical sync
//   100000                font ROM, while control bit 1 is set
// Anything else is not answered (nak): a bus error, as at an empty slot. The
// font ROM ignores writes.
//
// With both the board is the NWB-225A and an NWB-251 at once, a pair Sony
// never had: the NWB-251 answers in slot 7 alone, ROM 0-3F and registers
// 10000-1003E, without its font view; the NWB-225A everywhere else. The
// NWB-251's frame memory is at BASE2. The engine and the QPDMs take the
// memory port in turn, the scan-out shows BASE2 with alt, through the
// NWB-251's Bt458; both boards take their vsync from it. pal_b marks the
// NWB-251's palette writes.
//
// por_n resets what talks to the DDR3, so that no burst is cut off; rst_n
// is the machine's reset. With ext, vsync comes from ext_vs, a raster counted
// in clk, which ext changes to and from at the end of a vertical sync of
// both; pal_* repeat the palette's writes for a copy elsewhere. With park
// the own raster runs to the end of its vertical sync and stays there.
`default_nettype none

module news_nwb225 #(
  parameter logic [28:0] BASE  = 29'h0610_0000,   // byte 0x30800000, 2 MB
  parameter logic [28:0] BASE2 = 29'h061C_0000,   // byte 0x30E00000, the NWB-251's with both
  parameter logic [3:0]  SLOT  = 4'd0             // NWB-251
) (
  input  logic         clk,
  input  logic         clk_pix,
  input  logic         por_n,
  input  logic         rst_n,
  input  logic         qpdm,        // an NWB-251; changes only in reset
  input  logic         both,        // NWB-225A and NWB-251; ditto, and not with qpdm
  input  logic         alt,         // both: the scan-out shows the NWB-251
  input  logic         on,          // scan-out
  input  logic         ext,
  input  logic         ext_vs,
  input  logic         park,
  output logic         parked,
  output logic         own_vs,      // the own raster's vsync, in clk

  input  logic         sel,
  input  logic         we,
  input  logic [20:0]  addr,
  input  logic [1:0]   be,
  input  logic [15:0]  wd,
  output logic [15:0]  rd,
  output logic         ack,
  output logic         nak,         // NWB-251: no answer, the access gets a bus error
  output logic         irq,

  output logic         fg_req,
  output logic [26:2]  fg_addr,
  input  logic         fg_ack,
  input  logic [31:0]  mem_rdata,

  input  logic         ddr_busy,
  input  logic         ddr_dout_ready,
  input  logic [63:0]  ddr_dout,
  output logic         ddr_rd,
  output logic         ddr_we,
  output logic [28:0]  ddr_addr,
  output logic [7:0]   ddr_burst,
  output logic [63:0]  ddr_din,
  output logic [7:0]   ddr_be,
  output logic         under,       // a line came late
  output logic         pal_wr,
  output logic         pal_b,       // that color is the NWB-251's
  output logic [7:0]   pal_a,
  output logic [23:0]  pal_d,

  output logic         vid_hs,
  output logic         vid_vs,
  output logic         vid_de,
  output logic [7:0]   vid_r,
  output logic [7:0]   vid_g,
  output logic [7:0]   vid_b
);

  // 16 pixels of 8 planes; pixel 0 is the leftmost
  typedef logic [15:0][7:0] word_t;

  // {f(1,1), f(1,0), f(0,1), f(0,0)} of (source, destination): the logic
  // functions of a 74181.
  function automatic logic [3:0] truth(input logic [3:0] f);
    unique case (f)
      4'h0:    truth = 4'b0011;
      4'h1:    truth = 4'b0001;
      4'h2:    truth = 4'b0010;
      4'h3:    truth = 4'b0000;
      4'h4:    truth = 4'b0111;
      4'h5:    truth = 4'b0101;
      4'h6:    truth = 4'b0110;
      4'h7:    truth = 4'b0100;
      4'h8:    truth = 4'b1011;
      4'h9:    truth = 4'b1001;
      4'hA:    truth = 4'b1010;
      4'hB:    truth = 4'b1000;
      4'hC:    truth = 4'b1111;
      4'hD:    truth = 4'b1101;
      4'hE:    truth = 4'b1110;
      default: truth = 4'b1100;
    endcase
  endfunction

  typedef enum logic [4:0] {
    E_IDLE, E_HOST, E_RDW,                         // take commands
    E_SETUP, E_SIZE, E_MASK, E_ROW,
    E_LOAD, E_SRC, E_SHIFT, E_OUT,
    E_PIX, E_DREAD, E_DST, E_EXEC, E_DONE
  } est_e;
  est_e est;

  // ------------------------------------------------------------ device port
  // A byte write puts the byte on both lanes, as the 68030 does.
  logic [15:0] wd16;
  logic        acc, is_cmd, is_ctl, is_data, is_mask, is_pal, is_font;
  logic        cmd_push, ctl_we, rd_take;

  // Justification: (reg-a) control register, protected planes, the
  // one-command fifo.
  logic [2:0]  ctl;          // {done enable, vsync enable, engine on}
  logic [7:0]  prot;
  logic        ff_v;
  logic [18:1] ff_a;
  logic [15:0] ff_d;
  logic        ff_pop;

  logic        rdw_v, font_hit, vs_s, vs_q, vs_in;
  logic [15:0] rdw, font_w;
  logic [7:0]  pal_rd;
  logic        st_req, st_exec, int_vs, int_done;

  // NWB-251 (below)
  logic        q_acc, q_rom, q_reg, q_font, q_pal, q_ctl, q_qp, q_irq, q_qack, f_acc, q_side, q_hit;
  logic [15:0] q_rd, q_qrd;
  logic [7:0]  pal_rd2;

  assign wd16    = {be[1] ? wd[15:8] : wd[7:0], be[0] ? wd[7:0] : wd[15:8]};
  assign acc     = sel && !ack && !q_side;
  assign is_font = q_side ? q_font : !addr[20];
  assign is_cmd  = addr[20:19] == 2'b10;
  assign is_data = addr[20:16] == 5'h17;
  assign is_ctl  = addr[20:16] == 5'h18;
  assign is_mask = addr[20:16] == 5'h1A;
  assign is_pal  = q_side ? q_pal : addr[20:16] == 5'h1C;

  assign cmd_push = acc && we && is_cmd && ctl[0] && !ff_v;
  assign ctl_we   = acc && we && is_ctl;
  assign rd_take  = acc && !we && is_data && rdw_v && !ff_v;

  always_ff @(posedge clk) begin
    if (!rst_n) ack <= 1'b0;
    else if (q_acc) ack <= q_qp ? q_qack : q_font ? we || font_hit : q_rom || q_reg;
    else if (!acc) ack <= 1'b0;
    else if (we)   ack <= !(is_cmd && ctl[0] && ff_v);
    else if (is_data) ack <= !ff_v && (rdw_v || est == E_IDLE || est == E_HOST);
    else if (is_font) ack <= font_hit;
    else              ack <= 1'b1;
  end

  always_ff @(posedge clk) begin
    if (q_side)       rd <= q_rd;
    else if (is_data) rd <= rdw_v ? rdw : 16'd0;
    else if (is_font) rd <= font_w;
    else if (is_ctl)  rd <= {8'd0, 3'b010, int_done, int_vs, vs_q, st_exec, st_req};
    else if (is_pal)  rd <= {8'd0, pal_rd};
    else              rd <= 16'd0;
  end

  always_ff @(posedge clk) begin
    if (!rst_n)      ctl <= '0;
    else if (ctl_we) ctl <= {wd16[4:3], wd16[0]};
  end
  always_ff @(posedge clk) begin
    if (!rst_n)                    prot <= '0;
    else if (acc && we && is_mask) prot <= wd16[15:8];
  end

  always_ff @(posedge clk) begin
    if (!rst_n || !ctl[0]) ff_v <= 1'b0;
    else if (cmd_push)     ff_v <= 1'b1;
    else if (ff_pop)       ff_v <= 1'b0;
  end

  always_ff @(posedge clk) begin
    if (cmd_push) begin
      ff_a <= addr[18:1];
      ff_d <= wd16;
    end
  end

  // ------------------------------------------------------------ registers
  logic        take, c_dst, c_pix, c_src, c_lim, c_mode, c_data, c_go;
  logic        reading, host_word, read_go;
  logic        off, quiet;

  // Justification: (reg-a) what the host has written.
  logic [11:0] dst_x, dst_y, src_x, src_y, lim_x, lim_y;
  logic [3:0]  shift;
  logic [3:0]  func [8];
  logic [15:0] data_r;
  logic        x_up, y_up, single_src, dot, from_fb, to_fb, exec;
  logic        row_end, op_end;

  // Justification: (reg-a) abort: the engine was switched off and has not
  // come to rest; it outlives a quick off and on.
  logic abort;
  always_ff @(posedge clk) begin
    if (!rst_n || (ctl_we && !wd16[0])) abort <= 1'b1;
    else if (est == E_IDLE && quiet)    abort <= 1'b0;
  end

  assign off     = !ctl[0] || abort;
  assign take    = !off && ff_v && (est == E_IDLE || est == E_HOST || est == E_RDW);
  assign ff_pop  = take;
  assign c_dst   = take && ff_a[18:17] == 2'b00;
  assign c_pix   = c_dst && ff_a[16] && dot;
  assign c_src   = take && ff_a[18:17] == 2'b01;
  assign c_lim   = take && ff_a[18:17] == 2'b10;
  assign c_mode  = take && ff_a[18:16] == 3'b110;
  assign c_data  = take && ff_a[18:16] == 3'b111;
  assign c_go    = ff_a[14] && (c_dst || c_src || c_lim);

  assign reading   = from_fb && !to_fb;
  assign host_word = c_data && !reading && est == E_HOST;
  assign read_go   = c_data && reading;

  always_ff @(posedge clk) begin
    if (off)               dst_x <= '0;
    else if (c_dst)        dst_x <= ff_d[11:0];
    else if (op_end)       dst_x[3:0] <= '0;
  end
  always_ff @(posedge clk) begin
    if (off)               src_x <= '0;
    else if (c_src)        src_x <= ff_d[11:0];
    else if (op_end)       src_x[3:0] <= '0;
  end
  always_ff @(posedge clk) begin
    if (off)               dst_y <= '0;
    else if (c_dst)        dst_y <= ff_a[12:1];
    else if (row_end)      dst_y <= dst_y + {{11{!y_up}}, 1'b1};
  end
  always_ff @(posedge clk) begin
    if (off)               src_y <= '0;
    else if (c_src)        src_y <= ff_a[12:1];
    else if (row_end)      src_y <= src_y + {{11{!y_up}}, 1'b1};
  end
  always_ff @(posedge clk) begin
    if (off)               lim_x <= '0;
    else if (c_lim)        lim_x <= ff_d[11:0];
  end
  always_ff @(posedge clk) begin
    if (off)               lim_y <= '0;
    else if (c_lim)        lim_y <= ff_a[12:1];
    else if (row_end && lim_y != '0) lim_y <= lim_y - 12'd1;
  end
  always_ff @(posedge clk) begin
    if (off)                             shift <= '0;
    else if (c_dst && ff_a[13])          shift <= ff_d[3:0] - src_x[3:0];
    else if (c_src && ff_a[13])          shift <= dst_x[3:0] - ff_d[3:0];
  end
  always_ff @(posedge clk) begin
    if (off)                             {from_fb, to_fb} <= 2'b00;
    else if (c_lim)                      {from_fb, to_fb} <= {!ff_a[14] || ff_a[16], ff_a[14]};
  end
  always_ff @(posedge clk) begin
    if (off)                             {dot, single_src, y_up, x_up} <= 4'b0000;
    else if (c_mode)                     {dot, single_src, y_up, x_up} <= {ff_a[11], ff_a[7], ff_a[5:4]};
  end
  always_ff @(posedge clk) begin
    if (off)                             for (int p = 0; p < 8; p++) func[p] <= '0;
    else if (c_mode && ff_a[10])         func[ff_a[3:1]] <= ff_d[3:0];
  end
  always_ff @(posedge clk) begin
    if (off)                                         data_r <= '1;
    else if (c_mode && ff_a[9] && !ff_a[10])         data_r <= ff_d;
  end

  // Each plane's truth table; a protected plane keeps what it has.
  // Justification: (reg-b) off the path from the function to the word.
  logic [7:0][3:0] tt;
  logic [7:0]      need_s, need_d;
  logic            use_s, use_d;
  always_ff @(posedge clk)
    for (int p = 0; p < 8; p++) tt[p] <= prot[p] ? 4'b1010 : truth(func[p]);
  always_comb begin
    for (int p = 0; p < 8; p++) begin
      need_s[p] = tt[p][3:2] != tt[p][1:0];
      need_d[p] = tt[p][3] != tt[p][2] || tt[p][1] != tt[p][0];
    end
  end
  always_ff @(posedge clk) use_d <= need_d != 8'd0;
  always_ff @(posedge clk) use_s <= reading || need_s != 8'd0;

  // ------------------------------------------------------------ row geometry
  // First and last pixel, word counts and edge masks, worked out before the
  // first row. X counts up or down; going down, the edges are one pixel lower.
  logic        up;
  logic [11:0] a_first, a_src, a_last;
  logic [12:0] span;           // pixels - 1, negative when there are none
  logic [3:0]  ph_s, ph_d;
  logic [15:0] mask_l, mask_r; // pixel n in bit n; 1 = draw
  logic [8:0]  n_dst, n_src;
  logic        prime;
  logic [4:0]  amount;         // from the first of two words to the result

  assign up   = x_up || reading;
  assign ph_s = a_src[3:0]   ^ {4{!up}};
  assign ph_d = a_first[3:0] ^ {4{!up}};

  always_ff @(posedge clk) begin
    if (est == E_SETUP) begin
      a_first <= dst_x - {11'd0, !up};
      a_src   <= src_x - {11'd0, !up};
      a_last  <= lim_x - {11'd0, up && !reading};
      amount  <= (!up && shift == 4'd0) ? 5'd0 : 5'd16 - {1'b0, shift};
    end
  end

  always_ff @(posedge clk) begin
    if (est == E_SIZE) begin
      span   <= up ? {1'b0, a_last} - {1'b0, a_first} : {1'b0, a_first} - {1'b0, a_last};
      prime  <= ph_s > ph_d;
      mask_l <= 16'hFFFF << (up ? a_first[3:0] : a_last[3:0]);
      mask_r <= ~(16'hFFFE << (up ? a_last[3:0] : a_first[3:0]));
    end
  end

  always_ff @(posedge clk) begin
    if (est == E_MASK) begin
      n_dst <= 9'(up ? a_last[11:4] - a_first[11:4] : a_first[11:4] - a_last[11:4])
               + {8'd0, !(reading && prime)};
      n_src <= 9'((span + {9'd0, ph_s}) >> 4) + 9'd1;
    end
  end

  // ------------------------------------------------------------ word loop
  // Justification: (reg-a) the place in the row, the two source words the
  // shifter sees, words left in the read buffer; (reg-b) the shifted word,
  // the old destination, the pixels to draw.
  logic [6:0]  sx, dx;
  logic [8:0]  left_d, left_s;
  logic [4:0]  s_have, d_have;
  logic        first, need_prime, one_pix;
  word_t       w_prev, w_cur, w_new, w_out, d_old, merged, buf_q;
  logic [15:0] draw;
  logic        no_src, fetch_fb, last, w_load, we_word, d_load;
  logic        wq_v, f_done;
  logic [4:0]  f_n;

  assign last     = left_d == 9'd1;

  // After the first word a one-word source only goes round; past the end
  // of a source row, and when the result ignores it, nothing is fetched.
  assign no_src   = (single_src && !reading && !first) || (left_s == 9'd0 && !reading)
                  || (from_fb && !use_s);
  assign fetch_fb = est == E_LOAD && !no_src && from_fb;
  assign w_load   = (est == E_LOAD && (no_src || (from_fb && s_have != 5'd0))) || host_word;
  assign d_load   = est == E_DST;
  assign we_word  = est == E_EXEC && !wq_v;

  always_comb begin
    if (host_word)                       for (int i = 0; i < 16; i++) w_new[i] = {8{ff_d[15 - i]}};
    else if (!no_src)                    w_new = buf_q;
    else if (single_src && !first)       w_new = w_cur;
    else                                 w_new = '0;
  end

  always_ff @(posedge clk) begin
    if (est == E_ROW) begin
      w_prev <= '0;
      w_cur  <= '0;
    end else if (w_load) begin
      w_prev <= w_cur;
      w_cur  <= w_new;
    end
  end

  always_ff @(posedge clk) begin
    if (est == E_SHIFT)    w_out <= 128'((up ? {w_cur, w_prev} : {w_prev, w_cur}) >> {amount, 3'd0});
    else if (est == E_PIX) w_out <= {128{data_r[~src_x[3:0]]}};
  end

  always_ff @(posedge clk) begin
    if (est == E_PIX)        draw <= 16'h0001 << dst_x[3:0];
    else if (est == E_SHIFT) draw <= ((up ? first : last) ? mask_l : 16'hFFFF)
                                   & ((up ? last : first) ? mask_r : 16'hFFFF);
  end

  always_ff @(posedge clk) if (d_load) d_old <= buf_q;

  always_comb
    for (int i = 0; i < 16; i++)
      for (int p = 0; p < 8; p++) merged[i][p] = tt[p][{w_out[i][p], d_old[i][p]}];

  always_ff @(posedge clk) begin
    if (est == E_ROW) begin
      sx <= a_src[10:4];
      dx <= a_first[10:4];
    end else if (est == E_PIX) begin
      dx <= dst_x[10:4];
    end else begin
      if (w_load)                       sx <= up ? sx + 7'd1 : sx - 7'd1;
      if (we_word || est == E_OUT)      dx <= up ? dx + 7'd1 : dx - 7'd1;
    end
  end

  always_ff @(posedge clk) begin
    if (est == E_ROW)                   left_s <= n_src;
    else if (w_load && left_s != 9'd0)  left_s <= left_s - 9'd1;
  end
  always_ff @(posedge clk) begin
    if (est == E_ROW)                   left_d <= n_dst;
    else if (est == E_PIX)              left_d <= 9'd1;
    else if (we_word || est == E_OUT)   left_d <= left_d - 9'd1;
  end
  always_ff @(posedge clk) begin
    if (est == E_ROW)                   first <= 1'b1;
    else if (we_word || est == E_OUT)   first <= 1'b0;
  end
  always_ff @(posedge clk) begin
    if (est == E_ROW)                   need_prime <= prime;
    else if (w_load)                    need_prime <= 1'b0;
  end
  always_ff @(posedge clk) begin
    if (est == E_ROW)                   s_have <= '0;
    else if (est == E_SRC && f_done)    s_have <= f_n;
    else if (w_load && s_have != 5'd0)  s_have <= s_have - 5'd1;
  end
  always_ff @(posedge clk) begin
    if (est == E_ROW || est == E_PIX)   d_have <= '0;
    else if (est == E_DREAD && f_done)  d_have <= f_n;
    else if (d_load)                    d_have <= d_have - 5'd1;
  end

  // ------------------------------------------------------------ control
  logic go_start;
  assign go_start = (c_go || read_go) && !dot;

  assign row_end = (we_word && last && !one_pix) || (est == E_OUT && last);
  assign op_end  = est == E_DONE;

  always_ff @(posedge clk) begin
    if (est == E_PIX)        one_pix <= 1'b1;
    else if (est == E_SETUP) one_pix <= 1'b0;
  end

  always_ff @(posedge clk) begin
    if (off) begin
      est <= E_IDLE;
    end else begin
      unique case (est)
        E_IDLE, E_HOST, E_RDW: begin
          if (c_pix)          est <= E_PIX;
          else if (go_start)  est <= E_SETUP;
          else if (c_go)      est <= E_IDLE;
          else if (host_word) est <= need_prime ? E_LOAD : E_SHIFT;
          else if (est == E_RDW && rd_take) est <= E_OUT;
        end
        E_SETUP: est <= E_SIZE;
        E_SIZE:  est <= E_MASK;
        E_MASK:  est <= span[12] ? E_DONE : E_ROW;
        E_ROW:   est <= n_dst == 9'd0 ? E_DONE : E_LOAD;
        E_LOAD: begin
          if (!no_src && !from_fb)              est <= E_HOST;
          else if (fetch_fb && s_have == 5'd0)  est <= E_SRC;
          else if (!need_prime)                 est <= E_SHIFT;
        end
        E_SRC:   if (f_done) est <= E_LOAD;
        E_SHIFT: est <= reading ? E_RDW : !use_d ? E_EXEC : d_have == 5'd0 ? E_DREAD : E_DST;
        E_OUT:   est <= !last ? E_LOAD : lim_y == '0 ? E_DONE : E_ROW;
        E_PIX:   est <= use_d ? E_DREAD : E_EXEC;
        E_DREAD: if (f_done) est <= E_DST;
        E_DST:   est <= E_EXEC;
        E_EXEC: if (we_word) begin
          if (one_pix)    est <= E_IDLE;
          else if (!last) est <= E_LOAD;
          else            est <= lim_y == '0 ? E_DONE : E_ROW;
        end
        default: est <= E_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (off || op_end)                  exec <= 1'b0;
    else if (c_go || read_go)           exec <= 1'b1;
  end

  assign rdw_v = est == E_RDW;
  always_comb for (int i = 0; i < 16; i++) rdw[15 - i] = w_out[i][addr[3:1]];

  assign st_exec = exec;
  // an aborted operation reads as idle while its last access runs out
  assign st_req  = ff_v || !(off || est == E_IDLE || est == E_HOST || est == E_RDW);

  // ------------------------------------------------------------ interrupts
  // Justification: (reg-a) pending flags; (reg-c) vsync level, edge.
  assign vs_in  = ext ? ext_vs : vs_s;
  assign own_vs = vs_s;
  always_ff @(posedge clk) vs_q <= vs_in;

  always_ff @(posedge clk) begin
    if (!rst_n || !ctl[1])   int_vs <= 1'b0;
    else if (vs_in && !vs_q) int_vs <= 1'b1;
  end
  always_ff @(posedge clk) begin
    if (!rst_n || !ctl[2])   int_done <= 1'b0;
    else if (op_end && !off) int_done <= 1'b1;
  end
  always_ff @(posedge clk) begin
    if (!rst_n) irq <= 1'b0;
    else        irq <= (qpdm || both) && q_irq || !qpdm && (int_vs || int_done);
  end

  // ------------------------------------------------------------ font ROM
  // The longword read last is kept: half the accesses for a glyph.
  // Justification: (reg-a) that longword, its address.
  logic        font_v;
  logic [19:2] font_a;
  logic [31:0] font_d;
  assign font_hit = font_v && font_a == addr[19:2];
  assign font_w   = addr[1] ? font_d[15:0] : font_d[31:16];

  always_ff @(posedge clk) begin
    if (!rst_n)      fg_req <= 1'b0;
    else if (fg_req) fg_req <= !fg_ack;
    else             fg_req <= f_acc && !we && is_font && !font_hit;
  end
  always_ff @(posedge clk) if (!fg_req) fg_addr <= {7'h7F, addr[19:2]};
  always_ff @(posedge clk) begin
    if (!rst_n)                font_v <= 1'b0;
    else if (fg_req && fg_ack) font_v <= 1'b1;
  end
  always_ff @(posedge clk) begin
    if (fg_req && fg_ack) begin
      font_a <= fg_addr[19:2];
      font_d <= mem_rdata;
    end
  end

  // ------------------------------------------------------------ engine reads
  // A fetch takes as many words as the row still needs, 16 at most, and none
  // past the end of the line; down, it ends with the next word. It waits for
  // the write before it, so the memory sees the accesses in order.
  typedef enum logic [2:0] {F_IDLE, F_SIZE, F_ADDR, F_CMD, F_DATA} fst_e;
  fst_e f_st;

  // Justification: (reg-a) words beyond the first that the row needs and the
  // line has, the lowest word, the beats to come and their place.
  logic        f_dst, m_rd, m_we, m_rdy, a_rdy, qm_rdy, p_busy, e_busy, q_busy;
  logic [8:0]  f_more;
  logic [6:0]  f_room, f_x;
  logic [3:0]  f_n1;
  logic [4:0]  f_beat;
  logic [28:0] m_addr;
  logic [7:0]  m_burst;
  logic [63:0] m_din;
  logic [7:0]  m_be;
  logic [4:0]  f_slot;
  logic        f_last;

  // words left beyond this one, towards the end of the line or, with both,
  // across no pixel 1280 (word 80)
  function automatic logic [6:0] room7(input logic [6:0] x);
    if (!both)           return x ^ {7{up}};
    else if (up)         return x < 7'd80 ? 7'd79 - x : ~x;
    else                 return x >= 7'd80 ? x - 7'd80 : x;
  endfunction

  assign f_n    = {1'b0, f_n1} + 5'd1;
  assign f_last = f_st == F_DATA && m_rdy && f_beat == {f_n1, 1'b1};
  assign f_slot = {f_dst, f_x[3:0] + f_beat[4:1]};

  always_ff @(posedge clk) begin
    if (!por_n) f_st <= F_IDLE;
    else begin
      unique case (f_st)
        F_IDLE:  if (!off && (est == E_SRC || est == E_DREAD) && !wq_v) f_st <= F_SIZE;
        F_SIZE:  f_st <= F_ADDR;
        F_ADDR:  f_st <= F_CMD;
        F_CMD:   if (!e_busy) f_st <= F_DATA;
        default: if (f_done) f_st <= F_IDLE;
      endcase
    end
  end
  assign m_rd = f_st == F_CMD;

  always_ff @(posedge clk) begin
    if (f_st == F_IDLE) begin
      f_dst  <= est == E_DREAD;
      f_more <= est == E_DREAD ? left_d - 9'd1 : left_s == 9'd0 ? 9'd0 : left_s - 9'd1;
      f_room <= room7(est == E_DREAD ? dx : sx);
    end
    if (f_st == F_SIZE) begin
      if (f_more < {2'd0, f_room}) f_n1 <= f_more[8:4] != 5'd0 ? 4'd15 : f_more[3:0];
      else                         f_n1 <= f_room[6:4] != 3'd0 ? 4'd15 : f_room[3:0];
    end
    if (f_st == F_ADDR) f_x <= (f_dst ? dx : sx) - (up ? 7'd0 : {3'd0, f_n1});
  end
  always_ff @(posedge clk) begin
    if (f_st != F_DATA) f_beat <= '0;
    else if (m_rdy)     f_beat <= f_beat + 5'd1;
  end

  // the two beats of a word side by side; source words, then destination words
  (* ramstyle = "MLAB, no_rw_check" *) logic [63:0] buf_l [32];
  (* ramstyle = "MLAB, no_rw_check" *) logic [63:0] buf_r [32];
  logic [4:0] buf_a;
  // Justification: (reg-b) a beat a clock late into the buffer, off the hold
  // path from the memory port; f_done waits for the last one.
  logic [63:0] bw_d;
  logic [4:0]  bw_a;
  logic        bw_l, bw_r;
  always_ff @(posedge clk) begin
    bw_l <= m_rdy && !f_beat[0];
    bw_r <= m_rdy &&  f_beat[0];
    bw_a <= f_slot;
    bw_d <= ddr_dout;
  end
  always_ff @(posedge clk) begin
    if (!por_n) f_done <= 1'b0;
    else        f_done <= f_last;
  end
  always_ff @(posedge clk) if (bw_l) buf_l[bw_a] <= bw_d;
  always_ff @(posedge clk) if (bw_r) buf_r[bw_a] <= bw_d;
  assign buf_a = d_load ? {1'b1, dx[3:0]} : {1'b0, sx[3:0]};
  assign buf_q = {buf_r[buf_a], buf_l[buf_a]};

  // ------------------------------------------------------------ engine writes
  // One word waits here for the memory; a half without pixels is left out.
  // Justification: (reg-a) the word, its place, the halves left.
  word_t       wq_d;
  logic [15:0] wq_be;
  logic [16:0] wq_a;
  logic        wq_half, wq_both;

  always_ff @(posedge clk) begin
    if (!por_n)                                    wq_v <= 1'b0;
    else if (we_word && !off)                      wq_v <= draw != 16'd0;
    else if (!e_busy && (!wq_both || wq_half))     wq_v <= 1'b0;
  end
  always_ff @(posedge clk) begin
    if (we_word) begin
      wq_d    <= merged;
      wq_be   <= draw;
      wq_a    <= {dst_y[9:0], dx};
      wq_half <= draw[7:0] == 8'd0;
      wq_both <= draw[7:0] != 8'd0 && draw[15:8] != 8'd0;
    end else if (wq_v && !e_busy) wq_half <= 1'b1;
  end

  assign m_we    = wq_v;
  assign m_burst = m_we ? {6'd0, wq_both, !wq_both} : {2'd0, f_n, 1'b0};
  assign m_addr  = BASE + {11'd0, m_we ? {wq_a, !wq_both && wq_half} : {f_dst ? dst_y[9:0] : src_y[9:0], f_x, 1'b0}};
  assign m_din   = wq_half ? wq_d[15:8] : wq_d[7:0];
  assign m_be    = wq_half ? wq_be[15:8] : wq_be[7:0];
  assign quiet   = !wq_v && f_st == F_IDLE;

  // ------------------------------------------------------------ NWB-251
  // Justification: (reg-a) the board's control register.
  logic [2:0]  q_c;
  logic        qm_rd, qm_we;
  logic [28:0] qm_addr, qm_a;
  logic [7:0]  qm_burst, qm_be;
  logic [63:0] qm_din;

  // with both, slot 7 and only the words the kernel reads
  assign q_hit  = addr[20:17] == 4'd7 && addr[15:6] == 10'd0;
  assign q_side = both ? q_hit : qpdm;
  assign q_acc  = sel && q_side && !ack;
  assign q_rom  = both ? q_hit && !addr[16] : addr[20:17] == SLOT && !addr[16];
  assign q_reg  = (both ? q_hit : addr[20:17] == SLOT) && addr[16] && addr[15:6] == 10'd0;
  assign q_font = !both && addr[20] && q_c[1];
  assign q_pal  = q_reg && addr[5:3] == 3'b010;
  assign q_ctl  = q_reg && addr[5:1] == 5'h10;
  assign q_qp   = q_reg && (addr[5:3] == 3'b000 || addr[5:4] == 2'b11);
  assign f_acc  = q_acc || acc;
  assign nak    = q_acc && !q_rom && !q_reg && !q_font;

  always_ff @(posedge clk) begin
    if (!rst_n)                 q_c <= '0;
    else if (q_acc && we && q_ctl) q_c <= wd16[2:0];
  end

  always_comb begin
    if (q_font)      q_rd = font_w;
    else if (q_rom)  q_rd = addr[5:1] == 5'h01 ? 16'h0107 : addr[5:1] == 5'h11 ? 16'h0001 :
                            addr[5:1] == 5'h12 ? 16'h8000 : 16'h0000;
    else if (q_ctl)  q_rd = {13'd0, vs_q, q_c[1:0]};
    else if (q_pal)  q_rd = {8'd0, both ? pal_rd2 : pal_rd};
    else if (q_qp)   q_rd = q_qrd;
    else             q_rd = 16'h0000;
  end
  news_qpdm #(.BASE(BASE)) u_q (
    .clk, .por_n, .rst_n(rst_n && (qpdm || both) && !q_c[2]), .split(both), .sel(q_acc && q_qp), .we, .off(addr[5:1]),
    .wd(wd16), .rd(q_qrd), .ack(q_qack), .irq(q_irq), .vs(vs_in),
    .m_rd(qm_rd), .m_we(qm_we), .m_addr(qm_a), .m_burst(qm_burst), .m_din(qm_din), .m_be(qm_be),
    .m_busy(q_busy), .m_rdy(qm_rdy), .ddr_dout
  );

  // the QPDMs' memory stays within 2 MB of BASE; with both it is BASE2's
  assign qm_addr = both ? {BASE2[28:18], qm_a[17:0]} : qm_a;

  // ------------------------------------------------------------ picture
  logic        s_rd, s_busy, s_rdy, p_hs, p_vs, p_de, scan_on;
  logic [28:0] s_addr;
  logic [7:0]  s_burst, pix;

  always_ff @(posedge clk) scan_on <= por_n && on;

  logic       alt_pix, scan_alt;
  logic [7:0] r1, g1, b1, r2, g2, b2;
  logic       hs1, vs1, de1, hs2, vs2, de2, pw1, pw2;
  logic [7:0] pa1, pa2;
  logic [23:0] pd1, pd2;
  // Justification: (reg-b) off the OSD's register and n38_core's.
  always_ff @(posedge clk) scan_alt <= both && alt;

  news_fbscan #(.BASE(BASE), .BASE2(BASE2)) u_scan (
    .clk, .rst_n(por_n), .on(scan_on), .park, .parked, .under, .vsync(vs_s), .alt(scan_alt), .alt_pix,
    .ddr_rd(s_rd), .ddr_addr(s_addr), .ddr_burst(s_burst), .ddr_busy(s_busy), .ddr_dout_ready(s_rdy), .ddr_dout,
    .clk_pix, .pix, .hs(p_hs), .vs(p_vs), .de(p_de)
  );

  // the NWB-225A's Bt458, or the NWB-251's alone
  news_ramdac u_dac (
    .clk, .rst_n, .wr(f_acc && we && is_pal && !(both && q_side)), .rd(f_acc && !we && is_pal && !(both && q_side)),
    .a(addr[2:1]), .wdata(wd16[7:0]), .rdata(pal_rd),
    .pal_wr(pw1), .pal_a(pa1), .pal_d(pd1),
    .clk_pix, .pix, .hs(p_hs), .vs(p_vs), .de(p_de),
    .r(r1), .g(g1), .b(b1), .hs_o(hs1), .vs_o(vs1), .de_o(de1)
  );

  // with both, the NWB-251's
  news_ramdac u_dac2 (
    .clk, .rst_n, .wr(both && q_acc && we && q_pal), .rd(both && q_acc && !we && q_pal),
    .a(addr[2:1]), .wdata(wd16[7:0]), .rdata(pal_rd2),
    .pal_wr(pw2), .pal_a(pa2), .pal_d(pd2),
    .clk_pix, .pix, .hs(p_hs), .vs(p_vs), .de(p_de),
    .r(r2), .g(g2), .b(b2), .hs_o(hs2), .vs_o(vs2), .de_o(de2)
  );

  // the host writes one Bt458 at a time
  assign pal_wr = pw1 || pw2;
  assign pal_b  = pw2;
  assign pal_a  = pw2 ? pa2 : pa1;
  assign pal_d  = pw2 ? pd2 : pd1;

  // Justification: (reg-b) the two Bt458s' outputs to one, off their
  // registers, before the board's own output register.
  always_ff @(posedge clk_pix) begin
    {vid_hs, vid_vs, vid_de} <= {hs1, vs1, de1};
    {vid_r, vid_g, vid_b}    <= alt_pix ? {r2, g2, b2} : {r1, g1, b1};
  end

  // ------------------------------------------------------------ the port
  // The engine or the QPDMs: the kind of board changes at a reset, which
  // cuts neither a write burst nor a read's beats, so the side changes only
  // with nothing asked for, no burst open and every beat back. With both it
  // changes so whenever the other side asks.
  // Justification: (reg-a) the side that has the port, the write beats and
  // read beats still to come.
  logic       p_q, p_rd, p_we, p_take;
  logic [7:0] p_burst, p_wleft;
  logic [9:0] p_rleft;
  assign p_rd    = p_q ? qm_rd : m_rd;
  assign p_we    = p_q ? qm_we : m_we;
  assign p_burst = p_q ? qm_burst : m_burst;
  assign p_take  = (p_rd || p_we) && !p_busy;
  assign e_busy  = p_busy || p_q;
  assign q_busy  = p_busy || !p_q;
  assign m_rdy   = a_rdy && !p_q;
  assign qm_rdy  = a_rdy && p_q;
  always_ff @(posedge clk) begin
    if (!por_n) begin
      p_q     <= qpdm;
      p_wleft <= 8'd0;
      p_rleft <= 10'd0;
    end else begin
      if (p_take && p_we) p_wleft <= (p_wleft == 8'd0 ? p_burst : p_wleft) - 8'd1;
      p_rleft <= p_rleft + (p_take && p_rd ? {2'd0, p_burst} : 10'd0) - {9'd0, a_rdy};
      // with both, to the other side when it asks
      if (!p_rd && !p_we && p_wleft == 8'd0 && p_rleft == 10'd0)
        p_q <= !both ? qpdm : p_q ? !(m_rd || m_we) : qm_rd || qm_we;
    end
  end

  // the picture goes first
  ddr_arb u_arb (
    .clk, .rst_n(por_n),
    .m0_rd(s_rd), .m0_we(1'b0), .m0_addr(s_addr), .m0_burst(s_burst), .m0_din(64'd0), .m0_be(8'hFF),
    .m0_busy(s_busy), .m0_dout_ready(s_rdy),
    .m1_rd(p_rd), .m1_we(p_we), .m1_addr(p_q ? qm_addr : m_addr),
    .m1_burst(p_burst), .m1_din(p_q ? qm_din : m_din), .m1_be(p_q ? qm_be : m_be),
    .m1_busy(p_busy), .m1_dout_ready(a_rdy),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt(ddr_burst), .ddr_din, .ddr_be
  );

endmodule

`default_nettype wire
