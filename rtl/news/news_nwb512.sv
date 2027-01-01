// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// NWB-512 monochrome frame buffer board: 2048 x 2048 x 1 frame memory with
// 816 x 1024 shown, a raster operation engine, a kanji font ROM.
//
//  device port -- fifo(1) --> registers --> engine --+
//       |                                            +--> fg_* (shared SDRAM)
//       +---- font ROM reads ------------------------+
//  fs_* --> 8-line RAM ==> clk_pix: raster counters, shift register --> vid_*
//
// With ext, the line shown and vsync come from ext_line and ext_vs, a raster
// counted in clk, and the line fetch, seen on tap_*, waits while fs_hold:
// the picture is copied elsewhere (copy). ext changes at the end of a
// vertical sync, of both rasters; the fetch then starts again from line 0,
// as at a change of rot, and copy follows. With park the board's own raster
// runs to the end of its vertical sync and stays there (parked).
//
// With rot, the picture is turned a quarter (news_rot512): 1024 x 816 inside
// the NWB-225A's raster, 1360 x 1056 pixels at 86.748 MHz, so centred on a
// monitor that takes that board; the lines come from the band RAM instead
// of the line fetch. A change of rot is taken where the next vertical
// blanking starts (rot_on); the raster then goes on in the other one.
//
// Byte map (1 MB), 16-bit registers. Raster commands carry data in the
// address too: A12-A1 is Y, A13 loads the shift count, A14 starts.
//   00000  W  destination, D11-0 X      18000  W  one pixel, D11-0 X
//   20000  W  source                    40000  W  limit X, rows - 1
//             A14 = 0 read by the host, 1 write; A16 = 1 source is the memory
//   60000  W  mode: A4 X up, A5 Y up, A7 one source word per row,
//             A9 data register, A10 function, A11 pixel mode
//   70000  W  a source word, or the start of a read   R  the next word
//   80000  R  0 request, 1 executing, 2 vsync, 3 vsync and 4 done interrupts,
//             7-5 board version
//          W  0 engine on, 3 and 4 interrupt enables, 7-6 dimmer
//   C0000  R  font ROM
//
// Memory, byte addresses: 7E00000 frame memory, 256 bytes a line, bit 31 of a
// longword is the leftmost pixel; 7E80000 font ROM, 256 KB. Pixel 1 is black.
//
// Crossings: line numbers as Gray codes through news_sync, pixels through a
// dual-clock RAM whose slots are never written and read together, the dimmer
// and vsync, and the turn, as single slow levels.
`default_nettype none

module news_nwb512 #(
  // Pixels and lines: shown, front porch, sync, total.
  // Known: picture size, 70.7 MHz crystal, 60 Hz non-interlaced.
  // INFERRED: totals, porches, sync widths. They give 63.9 kHz, 59.97 Hz.
  parameter int H_ACT = 816, H_FP = 64, H_SYNC = 96, H_TOT = 1106,
  parameter int V_ACT = 1024, V_FP = 3, V_SYNC = 3, V_TOT = 1066,
  parameter logic [2:0] VERSION = 3'd1
) (
  input  logic         clk,
  input  logic         clk_pix,
  input  logic         pix_en,      // clk_pix: off, the raster and the picture hold
  input  logic         rst_n,

  input  logic         sel,
  input  logic         we,
  input  logic [19:0]  addr,
  input  logic [1:0]   be,
  input  logic [15:0]  wd,
  output logic [15:0]  rd,
  output logic         ack,
  output logic         irq,

  output logic         fs_req,
  output logic [26:2]  fs_addr,
  output logic [3:0]   fs_burst,
  input  logic         fs_ack,

  output logic         fg_req,
  output logic         fg_we,
  output logic [26:2]  fg_addr,
  output logic [3:0]   fg_be,
  output logic [31:0]  fg_wdata,
  output logic [3:0]   fg_burst,
  input  logic         fg_ack,

  input  logic         mem_last,
  input  logic [31:0]  mem_rdata,

  input  logic         ext,
  input  logic [9:0]   ext_line,
  input  logic         ext_vs,
  input  logic         park,
  output logic         parked,
  output logic         own_vs,      // the own raster's vsync, in clk
  output logic         copy,        // the fetch as ext asks
  input  logic [1:0]   rot,         // 0 none, 1 clockwise, 2 the other way
  output logic [1:0]   rot_on,      // rot as shown: taken in reset and as blanking starts
  input  logic         vesa,        // the raster of VESA 1280x1024 at 108 MHz, the picture centred
  input  logic         fs_hold,
  output logic         tap_we,      // a longword of a line shown, and its place
  output logic [9:0]   tap_line,
  output logic [4:0]   tap_x,
  output logic [31:0]  tap_data,
  output logic [1:0]   dim,

  output logic         ce_pix,
  output logic         vid_hs,
  output logic         vid_vs,
  output logic         vid_de,
  output logic [7:0]   vid_r,
  output logic [7:0]   vid_g,
  output logic [7:0]   vid_b
);

  // The base of the two areas, as address bits 26:19 and 26:18.
  localparam logic [7:0] A_FRAME = 8'hFC;
  localparam logic [8:0] A_FONT  = 9'h1FA;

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
    E_PIX, E_DST, E_DREAD, E_EXEC, E_FLUSH, E_DONE
  } est_e;
  est_e est;

  // ------------------------------------------------------------ device port
  // A byte write puts the byte on both lanes, as the 68030 does.
  logic [15:0] wd16;
  logic        acc, is_cmd, is_ctl, is_data, is_font;
  logic        cmd_push, ctl_we, rd_take;

  // Justification: (reg-a) control register, the one-command fifo, the word
  // read back for the host.
  logic [4:0]  ctl;          // {dimmer, done enable, vsync enable, engine on}
  logic        ff_v;
  logic [18:1] ff_a;
  logic [15:0] ff_d;
  logic        ff_pop;

  logic        rdw_v, font_hit, vs_q, vs_in;
  logic [15:0] rdw, font_w;
  logic        st_req, st_exec, int_vs, int_done;

  assign wd16    = {be[1] ? wd[15:8] : wd[7:0], be[0] ? wd[7:0] : wd[15:8]};
  assign acc     = sel && !ack;
  assign is_cmd  = !addr[19];
  assign is_data = addr[19:16] == 4'h7;
  assign is_ctl  = addr[19:16] == 4'h8;
  assign is_font = addr[19:18] == 2'b11;

  assign cmd_push = acc && we && is_cmd && ctl[0] && !ff_v;
  assign ctl_we   = acc && we && is_ctl;
  assign rd_take  = acc && !we && is_data && rdw_v && !ff_v;

  always_ff @(posedge clk) begin
    if (!rst_n) ack <= 1'b0;
    else if (!acc) ack <= 1'b0;
    else if (we)   ack <= !(is_cmd && ctl[0] && ff_v);
    else if (is_data) ack <= !ff_v && (rdw_v || est == E_IDLE || est == E_HOST);
    else if (is_font) ack <= font_hit;
    else              ack <= 1'b1;
  end

  always_ff @(posedge clk) begin
    if (is_data)      rd <= rdw_v ? rdw : 16'd0;
    else if (is_font) rd <= font_w;
    else if (is_ctl)  rd <= {8'd0, VERSION, int_done, int_vs, vs_q, st_exec, st_req};
    else              rd <= 16'd0;
  end

  always_ff @(posedge clk) begin
    if (!rst_n)      ctl <= '0;
    else if (ctl_we) ctl <= {wd16[7:6], wd16[4:3], wd16[0]};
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
  logic        off;

  // Justification: (reg-a) what the host has written.
  logic [11:0] dst_x, dst_y, src_x, src_y, lim_x, lim_y;
  logic [3:0]  shift, func;
  logic [15:0] data_r;
  logic        x_up, y_up, single_src, dot, from_fb, to_fb, exec;
  logic        row_end, op_end;

  // Justification: (reg-a) abort: the engine was switched off and has not
  // come to rest; it outlives a quick off and on.
  logic abort;
  always_ff @(posedge clk) begin
    if (!rst_n)                    abort <= 1'b0;
    else if (ctl_we && !wd16[0])   abort <= 1'b1;
    else if (est == E_IDLE)        abort <= 1'b0;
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
    if (off)                             func <= '0;
    else if (c_mode && ff_a[10])         func <= ff_d[3:0];
  end
  always_ff @(posedge clk) begin
    if (off)                                         data_r <= '1;
    else if (c_mode && ff_a[9] && !ff_a[10])         data_r <= ff_d;
  end

  // ------------------------------------------------------------ row geometry
  // First and last pixel, word counts and edge masks, worked out before the
  // first row. X counts up or down; going down, the edges are one pixel lower.
  logic        up;
  logic [3:0]  tt;
  logic [11:0] a_first, a_src, a_last;
  logic [12:0] span;           // pixels - 1, negative when there are none
  logic [3:0]  ph_s, ph_d;
  logic [15:0] mask_l, mask_r; // 1 = keep the destination
  logic [8:0]  n_dst, n_src;
  logic        prime, use_s, use_d;
  logic [4:0]  amount;

  assign up   = x_up || reading;
  assign tt   = truth(func);
  assign ph_s = a_src[3:0]   ^ {4{!up}};
  assign ph_d = a_first[3:0] ^ {4{!up}};

  always_ff @(posedge clk) begin
    if (est == E_SETUP) begin
      a_first <= dst_x - {11'd0, !up};
      a_src   <= src_x - {11'd0, !up};
      a_last  <= lim_x - {11'd0, up && !reading};
      use_s   <= reading || tt[3] != tt[1] || tt[2] != tt[0];
      amount  <= (!up && shift == 4'd0) ? 5'd16 : {1'b0, shift};
    end
  end

  always_ff @(posedge clk) begin
    if (est == E_SIZE) begin
      span   <= up ? {1'b0, a_last} - {1'b0, a_first} : {1'b0, a_first} - {1'b0, a_last};
      prime  <= ph_s > ph_d;
      mask_l <= ~(16'hFFFF >> (up ? a_first[3:0] : a_last[3:0]));
      mask_r <= 16'h7FFF >> (up ? a_last[3:0] : a_first[3:0]);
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
  // shifter sees, one longword of source and one of destination.
  logic [6:0]  sx, dx;
  logic [8:0]  left_d, left_s;
  logic        first, need_prime, one_pix;
  logic [15:0] w_prev, w_cur, w_out, keep, rop, merged;
  logic        sl_v, sl_half;
  logic [17:1] sl_a;
  logic [31:0] sl_d;
  logic [17:1] dl_a;
  logic [31:0] dl_d;
  logic [1:0]  dl_dirty;
  logic        dl_full;

  logic [17:0] sa, da;         // word addresses in the frame memory
  logic        s_match, d_match, s_hazard, no_src, fetch_fb, last;
  logic        w_load;
  logic [15:0] w_new, d_old;
  logic        e_want, e_done, we_word;

  assign sa       = {src_y[10:0], sx};
  assign da       = {dst_y[10:0], dx};
  assign s_match  = sl_v && sl_a == sa[17:1];
  assign d_match  = dl_a == da[17:1];
  assign s_hazard = dl_dirty != 2'b00 && dl_a == sa[17:1];
  assign last     = left_d == 9'd1;

  // After the first word a one-word source only goes round; past the end
  // of a source row, and when the result ignores it, nothing is fetched.
  assign no_src   = (single_src && !reading && !first) || (left_s == 9'd0 && !reading)
                  || (from_fb && !use_s);
  assign fetch_fb = est == E_LOAD && !no_src && from_fb;
  assign w_load   = (est == E_LOAD && (no_src || (from_fb && s_match))) || host_word;
  assign w_new    = host_word ? ff_d
                  : (no_src && !(single_src && !first)) ? 16'd0
                  : no_src ? w_cur
                  : sx[0] ? sl_d[15:0] : sl_d[31:16];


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
    if (est == E_SHIFT)    w_out <= 16'((up ? {w_prev, w_cur} : {w_cur, w_prev}) >> amount);
    else if (est == E_PIX) w_out <= {16{data_r[~src_x[3:0]]}};
  end

  always_ff @(posedge clk) begin
    if (est == E_PIX)        keep <= ~(16'h8000 >> dst_x[3:0]);
    else if (est == E_SHIFT) keep <= ((up ? first : last) ? mask_l : 16'd0)
                                   | ((up ? last : first) ? mask_r : 16'd0);
  end

  assign d_old = dx[0] ? dl_d[15:0] : dl_d[31:16];
  assign rop   = (w_out  & d_old  & {16{tt[3]}}) | (w_out  & ~d_old & {16{tt[2]}})
               | (~w_out & d_old  & {16{tt[1]}}) | (~w_out & ~d_old & {16{tt[0]}});
  assign merged  = (rop & ~keep) | (d_old & keep);
  assign we_word = est == E_EXEC;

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

  // Longword latches. The source latch follows a write to the same place;
  // a source read first writes back a dirty destination latch it would miss.
  always_ff @(posedge clk) begin
    if (off || est == E_SETUP)          sl_v <= 1'b0;
    else if (est == E_SRC && e_done)    sl_v <= 1'b1;
  end
  assign sl_half = we_word && sl_a == da[17:1];
  always_ff @(posedge clk) begin
    if (est == E_SRC && e_done) begin
      sl_a <= sa[17:1];
      sl_d <= mem_rdata;
    end else if (sl_half) begin
      if (dx[0]) sl_d[15:0]  <= merged;
      else       sl_d[31:16] <= merged;
    end
  end

  always_ff @(posedge clk) begin
    if (off)                              dl_dirty <= 2'b00;
    else if (est == E_FLUSH && e_done)    dl_dirty <= 2'b00;
    else if (we_word)                     dl_dirty <= dl_dirty | {!dx[0], dx[0]};
  end
  always_ff @(posedge clk) begin
    if (off || est == E_SETUP || est == E_PIX)      dl_full <= 1'b0;
    else if (est == E_DREAD && e_done)              dl_full <= 1'b1;
    else if (est == E_DST && !d_match)              dl_full <= 1'b0;
  end
  always_ff @(posedge clk) begin
    if (est == E_DST && dl_dirty == 2'b00) dl_a <= da[17:1];
  end
  always_ff @(posedge clk) begin
    if (we_word) begin
      if (dx[0]) dl_d[15:0]  <= merged;
      else       dl_d[31:16] <= merged;
    end else if (est == E_DREAD && e_done) begin
      if (!dl_dirty[1]) dl_d[31:16] <= mem_rdata[31:16];
      if (!dl_dirty[0]) dl_d[15:0]  <= mem_rdata[15:0];
    end
  end

  // ------------------------------------------------------------ control
  logic d_flush, d_read, go_start;
  est_e back;                           // where a write-back returns to

  assign d_flush  = dl_dirty != 2'b00 && !d_match;
  assign d_read   = (use_d || keep != 16'd0) && !(dl_full && d_match);
  assign go_start = (c_go && !dot) || (read_go && !dot);

  always_ff @(posedge clk) use_d <= tt[3] != tt[2] || tt[1] != tt[0];

  assign row_end = (est == E_EXEC && last && !one_pix) || (est == E_OUT && last);
  assign op_end  = est == E_DONE;

  always_ff @(posedge clk) begin
    if (est == E_PIX)        one_pix <= 1'b1;
    else if (est == E_SETUP) one_pix <= 1'b0;
  end

  always_ff @(posedge clk) begin
    if (off && !e_want_hold) begin
      est  <= E_IDLE;
      back <= E_IDLE;
    end else if (!off) begin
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
          if (!no_src && !from_fb)       est <= E_HOST;
          else if (fetch_fb && !s_match) begin
            est  <= s_hazard ? E_FLUSH : E_SRC;
            back <= E_LOAD;
          end else if (!need_prime)      est <= E_SHIFT;
        end
        E_SRC:   if (e_done) est <= E_LOAD;
        E_SHIFT: est <= reading ? E_RDW : E_DST;
        E_OUT:   est <= !last ? E_LOAD : lim_y == '0 ? E_DONE : E_ROW;
        E_PIX:   est <= E_DST;
        E_DST: begin
          back <= E_DST;
          if (d_flush)     est <= E_FLUSH;
          else if (d_read) est <= d_match ? E_DREAD : E_DST;
          else             est <= d_match ? E_EXEC : E_DST;
        end
        E_DREAD: if (e_done) est <= E_EXEC;
        E_EXEC: begin
          back <= one_pix ? E_IDLE : E_DONE;
          if (one_pix || (last && lim_y == '0)) est <= E_FLUSH;
          else                                  est <= last ? E_ROW : E_LOAD;
        end
        E_FLUSH: if (e_done) est <= back;
        default: est <= E_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (off || op_end)                  exec <= 1'b0;
    else if (c_go || read_go)           exec <= 1'b1;
  end

  assign rdw_v = est == E_RDW;
  assign rdw   = w_out;

  assign st_exec = exec;
  // an aborted operation reads as idle while its last access runs out
  assign st_req  = ff_v || !(off || est == E_IDLE || est == E_HOST || est == E_RDW);

  // ------------------------------------------------------------ interrupts
  // Justification: (reg-a) pending flags; (reg-c) vsync level, edge.
  logic vs_s;
  assign vs_in = ext ? ext_vs : vs_s;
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
    else        irq <= int_vs || int_done;
  end

  // ------------------------------------------------------------ memory port
  // Engine accesses, then font reads; a font longword is kept, so a glyph
  // takes half as many accesses as it has rows.
  // Justification: (reg-a) the access and its owner; the font longword.
  logic        own_font, font_v, font_want, e_want_hold;
  logic [17:2] font_a;
  logic [31:0] font_d;

  assign e_want    = est == E_SRC || est == E_DREAD || est == E_FLUSH;
  assign font_hit  = font_v && font_a == addr[17:2];
  assign font_want = acc && !we && is_font && !font_hit;
  assign font_w    = addr[1] ? font_d[15:0] : font_d[31:16];
  assign e_done    = fg_ack && !own_font;
  assign e_want_hold = fg_req && !own_font;      // an access runs to its end
  assign fg_burst  = 4'd1;

  always_ff @(posedge clk) begin
    if (!rst_n)                                  fg_req <= 1'b0;
    else if (fg_req)                             fg_req <= !fg_ack;
    else                                         fg_req <= (e_want && !off) || font_want;
  end
  always_ff @(posedge clk) begin
    if (!fg_req) begin
      own_font <= !(e_want && !off);
      fg_we    <= est == E_FLUSH && !off;
      fg_be    <= est == E_FLUSH ? {{2{dl_dirty[1]}}, {2{dl_dirty[0]}}} : 4'b1111;
      fg_wdata <= dl_d;
      fg_addr  <= !(e_want && !off) ? {A_FONT, addr[17:2]}
                : {A_FRAME, est == E_SRC ? sa[17:1] : dl_a};
    end
  end
  always_ff @(posedge clk) begin
    if (!rst_n)                  font_v <= 1'b0;
    else if (fg_ack && own_font) font_v <= 1'b1;
  end
  always_ff @(posedge clk) begin
    if (fg_ack && own_font) begin
      font_a <= fg_addr[17:2];
      font_d <= mem_rdata;
    end
  end

  // ------------------------------------------------------------ line fetch
  // wr_line is the next line to fetch, rd_line the one on the screen. Line n
  // lives in slot n mod 8. A fetcher that falls behind, or starts up, jumps
  // to the line after the one shown.
  localparam int LW = (H_ACT + 31) / 32;          // longwords in a line

  function automatic logic [9:0] gray2bin(input logic [9:0] g);
    for (int i = 0; i < 10; i++) gray2bin[i] = ^(g >> i);
  endfunction

  logic [9:0] wr_line, rd_gray_s, rd_raw, rd_line, ahead;
  logic [5:0] fx;
  logic       line_done, turn, l_ack, l_req;
  logic [3:0] l_burst;
  logic [26:2] l_addr;

  // ------------------------------------------------------------ turning
  // A change of rot waits for the vertical blanking, when the line shown
  // goes back to 0; a change of ext comes in the blanking. New fetches stop
  // and the one under way runs out (SW_DRAIN); the new settings are taken and
  // the fetchers start again from line 0, with the last line of the frame
  // taken as the one shown (fresh) until line 1 is: the first lines are
  // fetched in the blanking, as at the end of a frame. SW_SET gives rd_line
  // that clock.
  typedef enum logic [1:0] {SW_RUN, SW_DRAIN, SW_SET} sw_e;
  // Justification: (reg-a) the change under way, the settings shown, the
  // fetchers' first frame after it, a line other than 0 shown.
  sw_e        sw;
  logic [1:0] rot_q;
  logic       stop, fresh, shown_q, ext_q;
  assign stop   = sw != SW_RUN;
  assign rot_on = rot_q;
  assign copy   = ext_q;

  always_ff @(posedge clk) shown_q <= rd_raw != 10'd0;
  always_ff @(posedge clk) begin
    if (!rst_n) sw <= SW_RUN;
    else begin
      unique case (sw)
        SW_RUN:   if ((shown_q && rd_raw == 10'd0 && rot != rot_q) || ext != ext_q) sw <= SW_DRAIN;
        SW_DRAIN: if (!fs_req) sw <= SW_SET;
        SW_SET:   sw <= SW_RUN;
        default:  sw <= SW_RUN;
      endcase
    end
  end
  always_ff @(posedge clk) begin
    if (!rst_n || (sw == SW_DRAIN && !fs_req)) {rot_q, ext_q} <= {rot, ext};
  end
  always_ff @(posedge clk) begin
    if (!rst_n)                              fresh <= 1'b0;
    else if (sw == SW_DRAIN && !fs_req)      fresh <= 1'b1;
    else if (rd_raw != 10'd0)                fresh <= 1'b0;
  end

  // Justification: (reg-a) the burst and the place in the line.
  assign turn      = rot_q != 2'd0;
  assign l_ack     = fs_ack && !turn;
  assign ahead     = wr_line - rd_line;
  assign line_done = l_ack && mem_last && {26'd0, fx} == 32'(LW - 1);

  // turned, lines from 816 on are blanking
  assign rd_raw = !ext ? gray2bin(rd_gray_s) : (turn && ext_line >= 10'(H_ACT)) ? 10'd0 : ext_line;
  always_ff @(posedge clk)
    rd_line <= !fresh ? rd_raw : turn ? 10'(H_ACT - 1) : 10'(V_ACT - 1);

  always_ff @(posedge clk) begin
    if (!rst_n)                              wr_line <= '0;
    else if (line_done)                      wr_line <= wr_line + 10'd1;
    else if (stop && !l_req)                 wr_line <= '0;
    else if (!l_req && fx == 6'd0 && (ahead == 10'd0 || ahead > 10'd8)) wr_line <= rd_line + 10'd1;
  end
  always_ff @(posedge clk) begin
    if (!rst_n || line_done || (stop && !l_req)) fx <= '0;
    else if (l_ack)                              fx <= fx + 6'd1;
  end
  always_ff @(posedge clk) begin
    if (!rst_n || turn) l_req <= 1'b0;
    else if (l_req)     l_req <= !(l_ack && mem_last);
    else                l_req <= (fx != 6'd0 || (ahead != 10'd0 && ahead <= 10'd7)) && !fs_hold && !stop;
  end
  always_ff @(posedge clk) begin
    if (!l_req) begin
      l_addr  <= {A_FRAME, 1'b0, wr_line, fx};
      l_burst <= 32'(fx) + 32'd8 <= 32'(LW) ? 4'd8 : 4'(LW - 32'(fx));
    end
  end

  logic        r_req, r_we;
  logic [9:0]  r_line, r_oline;
  logic [5:0]  r_lw;
  logic [4:0]  r_x;
  logic [31:0] r_data;
  news_rot512 #(.W(H_ACT)) u_rot (
    .clk, .rst_n, .on(turn && !stop), .ccw(rot_q[1]), .rd_line,
    .fs_req(r_req), .fs_line(r_line), .fs_lw(r_lw), .fs_ack(fs_ack && turn), .mem_last, .mem_rdata,
    .hold(fs_hold), .o_we(r_we), .o_line(r_oline), .o_x(r_x), .o_data(r_data)
  );

  assign fs_req   = turn ? r_req : l_req;
  assign fs_addr  = turn ? {A_FRAME, 1'b0, r_line, r_lw} : l_addr;
  assign fs_burst = turn ? 4'd2 : l_burst;

  assign tap_we   = turn ? r_we    : l_ack;
  assign tap_line = turn ? r_oline : wr_line;
  assign tap_x    = turn ? r_x     : fx[4:0];
  assign tap_data = turn ? r_data  : mem_rdata;
  assign dim      = ctl[4:3];

  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] line_ram [256];
  always_ff @(posedge clk) if (tap_we) line_ram[{tap_line[2:0], tap_x}] <= tap_data;

  // ------------------------------------------------------------ pixel clock
  // No reset: the counters find their range within a frame, and the line
  // fetcher follows whatever line is shown. Every register here holds while
  // pix_en is off, so that the raster takes up where it was: in the
  // blanking, as the clock is set after a turn changes. Held, a register's
  // input is its output, and a short pulse of the clock leaves it.
  // Justification: (reg-a) raster position; (reg-d) two stages of sync and
  // blanking beside the line RAM and the shift register.
  logic [11:0] hc = '0, vc = '0;
  logic [9:0]  rd_gray = '0;
  logic        h_last, v_last, p_load, p_de, p_de1, p_hs, p_hs1, p_vs, p_vs1;
  logic [31:0] ram_q, pix_sr;
  logic [1:0]  dim_s;
  logic [9:0]  nx_line;

  // Turned: 1024 x 816 with 128 and 104 of border round it in the
  // NWB-225A's raster (1280 x 1024, 16 and 3 front porch, 32 and 3 sync).
  // VESA: 1280 x 1024, 48 and 1 front porch, 112 and 3 sync, 1688 x 1066
  // in all; the picture in the middle, 232 of black each side, or turned
  // 128 each side and 104 above and below. The black is outside DE.
  // Each raster from the picture's start: picture, sync start and end, last.
  typedef struct packed {
    logic [11:0] hact, hss, hse, htot, vact, vss, vse, vtot;
  } ras_t;
  function automatic ras_t ras(input logic [1:0] m);   // {vesa, turned}
    unique case (m)
      2'd0:    ras = {12'(H_ACT), 12'(H_ACT + H_FP), 12'(H_ACT + H_FP + H_SYNC), 12'(H_TOT - 1),
                       12'(V_ACT), 12'(V_ACT + V_FP), 12'(V_ACT + V_FP + V_SYNC), 12'(V_TOT - 1)};
      2'd1:    ras = {12'd1024, 12'd1168, 12'd1200, 12'd1359, 12'd816, 12'd923, 12'd926, 12'd1055};
      2'd2:    ras = {12'd816, 12'd1096, 12'd1208, 12'd1687, 12'd1024, 12'd1025, 12'd1028, 12'd1065};
      default: ras = {12'd1024, 12'd1200, 12'd1312, 12'd1687, 12'd816, 12'd921, 12'd924, 12'd1065};
    endcase
  endfunction

  // Justification: (reg-a) the raster chosen, steady; off the counters' paths.
  logic        p_turn, p_vesa;
  logic [1:0]  p_mode;
  ras_t        nx;
  logic [11:0] r_hact, r_hss, r_hse, r_htot, r_vact, r_vss, r_vse, r_vtot;
  assign p_mode = {p_vesa, p_turn};
  assign nx     = ras(p_mode);
  always_ff @(posedge clk_pix) if (pix_en)
    {r_hact, r_hss, r_hse, r_htot, r_vact, r_vss, r_vse, r_vtot} <= nx;

  assign h_last = hc >= r_htot;
  assign v_last = vc >= r_vtot;

  // Parked: held at the end of the vertical sync.
  // Justification: (reg-c) one register before the crossing back.
  logic p_park, p_at, p_parked;
  assign p_at = p_park && hc == 12'd0 && vc == r_vse;
  always_ff @(posedge clk_pix) p_parked <= p_at;

  // A turn, or VESA, goes on at the same place in the other raster: the
  // start of the vertical blanking, the vsync, or past it, so the board sees
  // one vsync a frame.
  // Justification: (reg-a) the raster the counters are in.
  logic [1:0] p_mode_q;
  logic       jump;
  always_ff @(posedge clk_pix) if (pix_en) p_mode_q <= p_mode;
  assign jump = p_mode != p_mode_q;

  always_ff @(posedge clk_pix) if (pix_en && !(p_at && !jump)) hc <= h_last || jump ? 12'd0 : hc + 12'd1;
  always_ff @(posedge clk_pix) if (pix_en) begin
    if (jump)        vc <= p_vs ? nx.vss : vc >= r_vse ? nx.vse : nx.vact;
    else if (h_last && !p_at) vc <= v_last ? 12'd0 : vc + 12'd1;
  end

  // during blanking the line shown is already the next frame's first
  assign nx_line = vc < r_vact ? vc[9:0] : 10'd0;
  always_ff @(posedge clk_pix) if (pix_en) rd_gray <= nx_line ^ (nx_line >> 1);

  always_ff @(posedge clk_pix) if (pix_en) ram_q <= line_ram[{vc[2:0], hc[9:5]}];

  always_ff @(posedge clk_pix) if (pix_en) begin
    p_de    <= hc < r_hact && vc < r_vact;
    p_hs    <= hc >= r_hss && hc < r_hse;
    p_vs    <= vc >= r_vss && vc < r_vse;
    p_load  <= hc[4:0] == 5'd0;
    p_de1   <= p_de;
    p_hs1   <= p_hs;
    p_vs1   <= p_vs;
  end

  always_ff @(posedge clk_pix) if (pix_en) pix_sr <= p_load ? ram_q : {pix_sr[30:0], 1'b0};

  logic [7:0] white;
  assign white = dim_s == 2'd0 ? 8'hFF : {3'd4 - {1'b0, dim_s}, 5'd0} << 1;

  always_ff @(posedge clk_pix) if (pix_en) begin
    vid_hs <= p_hs1;
    vid_vs <= p_vs1;
    vid_de <= p_de1;
    vid_r  <= (p_de1 && !pix_sr[31]) ? white : 8'd0;
    vid_g  <= (p_de1 && !pix_sr[31]) ? white : 8'd0;
    vid_b  <= (p_de1 && !pix_sr[31]) ? white : 8'd0;
  end
  assign ce_pix = 1'b1;

  // ------------------------------------------------------------ crossings
  genvar i, j;
  generate
    for (i = 0; i < 10; i++) begin : g_rd
      news_sync u (.clk, .d(rd_gray[i]), .q(rd_gray_s[i]));
    end
    for (j = 0; j < 2; j++) begin : g_dim
      news_sync u (.clk(clk_pix), .d(ctl[3 + j]), .q(dim_s[j]));
    end
  endgenerate
  news_sync u_vs (.clk, .d(vid_vs), .q(vs_s));
  news_sync u_park (.clk(clk_pix), .d(park), .q(p_park));
  news_sync u_parked (.clk, .d(p_parked), .q(parked));
  assign own_vs = vs_s;
  // Justification: (reg-c) one register before the crossing.
  logic turn_q;
  always_ff @(posedge clk) turn_q <= turn;
  news_sync u_turn (.clk(clk_pix), .d(turn_q), .q(p_turn));
  // Justification: (reg-c) one register before the crossing.
  logic vesa_q;
  always_ff @(posedge clk) vesa_q <= vesa;
  news_sync u_vesa (.clk(clk_pix), .d(vesa_q), .q(p_vesa));

endmodule

`default_nettype wire
