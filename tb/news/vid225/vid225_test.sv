// The NWB-225A's picture path with a test picture: scan-out, RAMDAC and DDR3
// arbiter of the core, a writer in place of the raster engine, a palette
// loader in place of the host.
//
// Picture: a border, color 254, around four bands of 256 lines: bars of 64
// pixels; all 256 colors; single pixels, as a checkerboard and as columns;
// a ramp of 4 pixels a color, moved on by one color a line,
// so that a line shown in another's place is seen. Then, with traffic on, the writer writes
// random bursts beside the picture, reads them back and compares. The
// border is green, red after a wrong word or color, yellow after a line
// that came late; clear makes it green again.
`default_nettype none

module vid225_test (
  input  logic        clk,
  input  logic        rst_n,       // power-up
  input  logic        clk_pix,
  input  logic        traffic,
  input  logic        clear,
  input  logic        low,         // read mask 0F, else FF
  input  logic        scan,        // the scan-out on, once the picture is in memory
  input  logic        park,
  output logic        parked,
  output logic        vsync,
  output logic        filled,      // the picture is in memory
  output logic        bad_data,
  output logic        bad_line,

  input  logic        ddr_busy,
  input  logic        ddr_dout_ready,
  input  logic [63:0] ddr_dout,
  output logic        ddr_rd,
  output logic        ddr_we,
  output logic [28:0] ddr_addr,
  output logic [7:0]  ddr_burstcnt,
  output logic [63:0] ddr_din,
  output logic [7:0]  ddr_be,

  output logic [7:0]  r,
  output logic [7:0]  g,
  output logic [7:0]  b,
  output logic        hs,
  output logic        vs,
  output logic        de
);

  localparam logic [28:0] BASE = 29'h0610_0000;

  // ------------------------------------------------------------ picture path
  logic        s_rd, s_busy, s_rdy, under, p_hs, p_vs, p_de;
  logic [28:0] s_addr;
  logic [7:0]  s_burst, pix;
  logic        t_rd, t_we, t_busy, t_rdy;
  logic [28:0] t_addr;
  logic [7:0]  t_burst;
  logic [63:0] t_din;
  logic        c_wr, c_rd;
  logic [1:0]  c_a;
  logic [7:0]  c_wd, c_rdata;

  news_fbscan #(.BASE(BASE)) u_scan (
    .clk, .rst_n, .on(filled && scan), .park, .parked, .under, .vsync, .alt(1'b0), .alt_pix(),
    .ddr_rd(s_rd), .ddr_addr(s_addr), .ddr_burst(s_burst), .ddr_busy(s_busy), .ddr_dout_ready(s_rdy), .ddr_dout,
    .clk_pix, .pix, .hs(p_hs), .vs(p_vs), .de(p_de)
  );

  news_ramdac u_dac (
    .clk, .rst_n, .wr(c_wr), .rd(c_rd), .a(c_a), .wdata(c_wd), .rdata(c_rdata), .pal_wr(), .pal_a(), .pal_d(),
    .clk_pix, .pix, .hs(p_hs), .vs(p_vs), .de(p_de), .r, .g, .b, .hs_o(hs), .vs_o(vs), .de_o(de)
  );

  ddr_arb u_arb (
    .clk, .rst_n,
    .m0_rd(s_rd), .m0_we(1'b0), .m0_addr(s_addr), .m0_burst(s_burst), .m0_din(64'd0), .m0_be(8'hFF),
    .m0_busy(s_busy), .m0_dout_ready(s_rdy),
    .m1_rd(t_rd), .m1_we(t_we), .m1_addr(t_addr), .m1_burst(t_burst), .m1_din(t_din), .m1_be(8'hFF),
    .m1_busy(t_busy), .m1_dout_ready(t_rdy),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be
  );

  // ------------------------------------------------------------ writer
  function automatic logic [63:0] picture(input logic [9:0] y, input logic [7:0] w);
    logic [10:0] x;
    logic [7:0]  c;
    for (int i = 0; i < 8; i++) begin
      x = {w, 3'(i)};
      unique case (y[9:8])
        2'd0:    c = {x[10:6], 3'b111};
        2'd1:    c = {y[7:4], x[9:6]};
        2'd2:    c = {8{x < 11'd640 ? x[0] ^ y[0] : x[0]}};
        default: c = x[9:2] + y[7:0];
      endcase
      if (x == 11'd0 || x == 11'd1279 || y == 10'd0 || y == 10'd1023) c = 8'd254;
      picture[8*i +: 8] = c;
    end
  endfunction

  typedef enum logic [2:0] {T_FILL, T_PICK, T_LOAD, T_WRITE, T_READ, T_CHECK} tst_e;
  tst_e t_st;

  // Justification: (reg-a) the place in the picture or the random burst, the
  // random number, its value at the burst's start; (reg-b) the word compared.
  logic [9:0]  ty;
  logic [7:0]  tw, t_left, t_cnt;
  logic [31:0] lfsr, seed;
  logic [63:0] got_w;
  logic        got_v, mismatch, t_take;
  logic [4:0]  idle;

  function automatic logic [31:0] next(input logic [31:0] s);
    logic [31:0] v;
    v = s;
    for (int i = 0; i < 8; i++) v = {v[30:0], v[31] ^ v[21] ^ v[1] ^ v[0]};
    next = v;
  endfunction
  function automatic logic [63:0] noise(input logic [31:0] s);
    noise = {s, ~s[15:0], s[31:16]};
  endfunction

  assign t_take  = (t_rd || t_we) && !t_busy;
  assign t_addr  = BASE + {11'd0, ty, tw};
  assign t_rd    = t_st == T_READ;
  assign t_we    = t_st == T_WRITE;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      t_st   <= T_FILL;
      ty     <= '0;
      tw     <= '0;
      filled <= 1'b0;
      lfsr   <= 32'h1ACE_55AA;
      idle   <= '0;
    end else begin
      unique case (t_st)
        T_FILL: begin
          t_burst <= 8'd32;
          t_cnt   <= 8'd1;
          t_din   <= picture(ty, tw);
          t_st    <= T_WRITE;
        end
        T_PICK: begin
          lfsr <= next(lfsr);
          idle <= idle + 5'd1;
          if (traffic && (idle[4] || lfsr[31])) begin
            ty      <= lfsr[9:0];
            tw      <= 8'd160 + {2'd0, lfsr[15:10]};
            t_burst <= {3'd0, lfsr[20:16]} + 8'd1;
            idle    <= '0;
            t_st    <= T_LOAD;
          end
        end
        T_LOAD: begin
          seed  <= lfsr;
          t_cnt <= 8'd1;
          t_din <= noise(lfsr);
          lfsr  <= next(lfsr);
          t_st  <= T_WRITE;
        end
        T_WRITE: if (t_take) begin
          t_cnt <= t_cnt + 8'd1;
          lfsr  <= next(lfsr);
          t_din <= filled ? noise(lfsr) : picture(ty, tw + t_cnt);
          if (t_cnt == t_burst) begin
            if (filled) t_st <= T_READ;
            else begin
              t_st <= T_FILL;
              tw   <= tw + 8'd32;
              if (tw == 8'd128) begin
                tw <= '0;
                ty <= ty + 10'd1;
                if (ty == 10'd1023) begin
                  filled <= 1'b1;
                  t_st   <= T_PICK;
                end
              end
            end
          end
        end
        T_READ: if (t_take) begin
          t_left <= t_burst;
          t_st   <= T_CHECK;
        end
        T_CHECK: begin
          if (t_rdy) t_left <= t_left - 8'd1;
          if (got_v) seed <= next(seed);
          if (t_left == 8'd0 && !got_v) t_st <= T_PICK;
        end
        default: t_st <= T_PICK;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    got_v    <= t_rdy;
    got_w    <= ddr_dout;
    mismatch <= got_v && t_st == T_CHECK && got_w != noise(seed);
  end

  // ------------------------------------------------------------ palette
  // Color n: red bits 7-5, green 4-2, blue 1-0, each stretched to 8 bits.
  function automatic logic [23:0] color(input logic [7:0] n);
    color = {n[7:5], n[7:5], n[7:6], n[4:2], n[4:2], n[4:3], {4{n[1:0]}}};
  endfunction

  typedef enum logic [3:0] {P_ADDR, P_WRITE, P_RADDR, P_READ, P_WAIT, P_MADDR, P_MASK, P_BADDR, P_BORDER} pst_e;
  pst_e p_st;

  // Justification: (reg-a) color and component, the pause before a step,
  // the faults seen.
  logic [7:0]  pn;
  logic [1:0]  pc;
  logic [2:0]  gap;
  logic [19:0] pause;
  logic [23:0] want;
  logic [7:0]  part;
  logic        bad_pal;

  assign want = p_st == P_BORDER ? (bad_data ? 24'hFF0000 : bad_line ? 24'hFFFF00 : 24'h00FF00) : color(pn);
  assign part = pc == 2'd0 ? want[23:16] : pc == 2'd1 ? want[15:8] : want[7:0];

  always_ff @(posedge clk) begin
    c_wr    <= 1'b0;
    c_rd    <= 1'b0;
    bad_pal <= 1'b0;
    if (!rst_n) begin
      p_st <= P_ADDR;
      gap  <= '0;
    end else begin
      gap <= gap + 3'd1;
      unique case (p_st)
        P_ADDR, P_RADDR, P_BADDR: if (gap == 3'd7) begin
          {c_wr, c_a, c_wd} <= {1'b1, 2'd0, p_st == P_BADDR ? 8'd254 : 8'd0};
          pn   <= '0;
          pc   <= '0;
          p_st <= p_st == P_ADDR ? P_WRITE : p_st == P_RADDR ? P_READ : P_BORDER;
        end
        P_WRITE, P_BORDER: if (gap == 3'd7) begin
          {c_wr, c_a, c_wd} <= {1'b1, 2'd1, part};
          pc <= pc == 2'd2 ? 2'd0 : pc + 2'd1;
          if (pc == 2'd2) begin
            pn <= pn + 8'd1;
            if (p_st == P_BORDER)    p_st <= P_WAIT;
            else if (pn == 8'd255)   p_st <= P_RADDR;
          end
        end
        P_READ: if (gap == 3'd7) begin
          c_rd    <= 1'b1;
          bad_pal <= c_rdata != part;
          pc <= pc == 2'd2 ? 2'd0 : pc + 2'd1;
          if (pc == 2'd2) begin
            pn <= pn + 8'd1;
            if (pn == 8'd255) p_st <= P_WAIT;
          end
        end
        P_WAIT: if (pause == '0) p_st <= P_MADDR;
        P_MADDR: if (gap == 3'd7) begin
          {c_wr, c_a, c_wd} <= {1'b1, 2'd0, 8'd4};
          p_st <= P_MASK;
        end
        P_MASK: if (gap == 3'd7) begin
          {c_wr, c_a, c_wd} <= {1'b1, 2'd2, {4{!low}}, 4'hF};
          p_st <= P_BADDR;
        end
        default: p_st <= P_ADDR;
      endcase
      if (p_st == P_RADDR || p_st == P_READ) c_a <= gap == 3'd7 && p_st == P_RADDR ? 2'd0 : 2'd1;
    end
  end
  always_ff @(posedge clk) pause <= pause + 20'd1;

  always_ff @(posedge clk) begin
    if (!rst_n || clear) begin
      bad_data <= 1'b0;
      bad_line <= 1'b0;
    end else begin
      bad_data <= bad_data || mismatch || bad_pal;
      bad_line <= bad_line || under;
    end
  end

endmodule

`default_nettype wire
