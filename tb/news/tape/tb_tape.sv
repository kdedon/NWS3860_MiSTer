// news_tape against a model of the drive: random tapes (SIMH .tap), blank
// or written, read-only or not; random commands from an initiator with
// random handshake speed, Main serving the window with random delays, both
// ways. Every command is followed by REQUEST SENSE; data, status and all 20
// sense bytes are compared, and after each write the image with the model's.
// Tape changes and resets between and during commands, writes included.
// Bus rules are checked on every clock. With 1000 commands or more, every
// kind of ending must have come at least once.
//   +seed=  +cmds= number of commands  +trace each command and event
`default_nettype none
`timescale 1ns/1ps

module tb_tape;
  localparam int ID = 5;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic        por_n = 1'b0, rst_n = 1'b0;
  logic        i_rst = 1'b0, i_bsy = 1'b0, i_sel = 1'b0, i_atn = 1'b0, i_ack = 1'b0;
  logic [7:0]  i_db = 8'h00;
  logic        o_bsy, o_req, o_msg, o_cd, o_io;
  logic [7:0]  o_db;
  logic        img_mounted = 1'b0, img_readonly = 1'b0;
  logic [63:0] img_size = 64'd0;
  logic [31:0] sd_lba;
  logic [5:0]  sd_blk_cnt;
  logic        sd_rd, sd_wr, sd_ack = 1'b0, sd_buff_wr = 1'b0;
  logic [13:0] sd_buff_addr = 14'd0;
  logic [7:0]  sd_buff_dout = 8'h00, sd_buff_din;

  news_tape #(.CLK_MHZ(100), .ID(ID)) dut (.*);

  // ------------------------------------------------------------ the tape
  byte unsigned tape [];          // as Main has it
  byte unsigned mt [];            // as the model has it
  bit           mw [];            // bytes the model wrote
  int unsigned  d_lo = 0, d_hi = 0; // where the model or Main wrote since the last compare
  function automatic void touch(int unsigned p);
    if (d_hi == 0 || p < d_lo) d_lo = p;
    if (p + 1 > d_hi) d_hi = p + 1;
  endfunction
  byte unsigned next_tape [];
  bit           next_ro = 0, cur_ro = 0;
  int  errors = 0, checks = 0;

  task automatic fail(input string what);
    errors++;
    $display("FAIL %s", what);
    if (errors > 5) $fatal(1, "FAIL too many errors");
  endtask

  function automatic void put32(ref byte unsigned t [$], input int unsigned v);
    for (int i = 0; i < 4; i++) t.push_back(8'(v >> (8 * i)));
  endfunction

  // files of records, mostly 512 bytes; two file marks at the end, then
  // maybe erased tape, a bad record, or the image cut short; kind 6 has
  // its bad record near the start, where a short READ or SPACE meets it
  function automatic void make_tape(ref byte unsigned t [], input int kind);
    byte unsigned q [$];
    int nf = $urandom_range(1, 5);
    int bf = kind == 6 ? 0 : $urandom_range(0, nf - 1);
    int br = $urandom_range(1, 3);
    for (int f = 0; f < nf; f++) begin
      int nr = kind == 6 && f == 0 ? $urandom_range(br + 1, 24) : $urandom_range(0, 24);
      for (int r = 0; r < nr; r++) begin
        int unsigned l = $urandom_range(0, 9) < 8 ? 512 : $urandom_range(1, 1500);
        if (kind >= 3 && f == bf && r == (kind == 6 ? br : nr / 2)) l = 32'hFFFF0000;
        put32(q, l);
        if (l != 32'hFFFF0000) begin
          for (int i = 0; i < l; i++) q.push_back(8'($urandom));
          if (l % 2) q.push_back(8'h00);
          put32(q, l);
        end
      end
      put32(q, 0);
    end
    put32(q, 0);
    if (kind == 1) repeat ($urandom_range(1, 3000)) q.push_back(8'hFF);
    if (kind == 2) begin
      int cut = $urandom_range(5, 600);
      if (cut > q.size() - 8) cut = q.size() - 8;
      repeat (cut) void'(q.pop_back());
    end
    t = new[q.size()];
    foreach (q[i]) t[i] = q[i];
  endfunction

  // a tape for the next mount: blank (end of data markers throughout) or
  // recorded, mostly whole blocks (writable unless read only)
  function automatic void pick_tape(input int kind);
    if (kind < 0) begin
      next_tape = new[($urandom_range(0, 1) ? $urandom_range(2, 8) : $urandom_range(9, 40)) * 512];
      foreach (next_tape[i]) next_tape[i] = 8'hFF;
    end else begin
      make_tape(next_tape, kind);
      if ($urandom_range(0, 2) != 0 && next_tape.size() % 512 != 0) begin
        int n = next_tape.size();
        next_tape = new[(n + 511) / 512 * 512](next_tape);
        for (int i = n; i < next_tape.size(); i++) next_tape[i] = 8'hFF;
      end
    end
    next_ro = $urandom_range(0, 4) == 0;
  endfunction

  // ------------------------------------------------------------ Main
  // Serves sd_rd: the blocks of the window, a byte at a time with gaps; and
  // sd_wr: reads them back by sd_buff_addr, writing the image unless it is
  // read only. A request is served only if it is still up at the ack.
  int unsigned n_fills = 0, n_backs = 0;
  bit main_busy = 0, mounting = 0;  // Main does one thing at a time
  byte unsigned none [$];         // no data out
  initial forever begin
    @(posedge clk);
    if (sd_rd && sd_wr) fail("sd_rd and sd_wr together");
    if (sd_rd || sd_wr) begin
      bit w = sd_wr;
      int unsigned base = sd_lba * 512, n = (sd_blk_cnt + 1) * 512;
      if (sd_blk_cnt > 7) fail("transfer of more than 8 blocks");
      if (base + n > ((tape.size() + 511) / 512) * 512) fail($sformatf("transfer beyond the image: lba %0d x %0d", sd_lba, sd_blk_cnt + 1));
      if (w && (cur_ro || tape.size() % 512 != 0)) fail("sd_wr to a write protected image");
      repeat ($urandom_range(0, 200)) @(posedge clk);
      while (mounting) @(posedge clk);
      if (w ? sd_wr : sd_rd) begin
        main_busy     = 1;
        sd_ack       <= 1'b1;
        sd_buff_addr <= 14'd0;
        if (w) n_backs++; else n_fills++;
        for (int i = 0; i < n; i++) begin
          if (w) begin
            sd_buff_addr <= 14'(i);
            repeat ($urandom_range(3, 6)) @(posedge clk);
            if (!cur_ro && base + i < tape.size() && tape[base + i] != sd_buff_din) begin
              tape[base + i] = sd_buff_din;
              touch(base + i);
            end
          end else begin
            repeat ($urandom_range(0, 2)) @(posedge clk);
            sd_buff_addr <= 14'(i);
            sd_buff_dout <= base + i < tape.size() ? tape[base + i] : 8'h00;
            sd_buff_wr   <= 1'b1;
            @(posedge clk);
            sd_buff_wr   <= 1'b0;
          end
        end
        repeat ($urandom_range(1, 20)) @(posedge clk);
        sd_ack <= 1'b0;
        @(posedge clk);
        if (w ? sd_wr : sd_rd) fail("request still up after the ack");
        main_busy = 0;
      end
    end
  end

  task automatic mount(input bit eject);
    // Main mounts between transfers
    while (main_busy) @(posedge clk);
    mounting      = 1;
    img_mounted  <= 1'b1;
    img_size     <= eject ? 64'd0 : 64'(next_tape.size());
    img_readonly <= next_ro;
    @(posedge clk);
    img_mounted <= 1'b0;
    // Main switches the file at once
    tape   = next_tape;
    cur_ro = next_ro;
    mt     = next_tape;
    mw     = new[mt.size()];
    d_lo   = 0;
    d_hi   = 0;
    @(posedge clk);
    mounting = 0;
  endtask

  // the image is the model's
  task automatic same(input string what);
    int d = -1;
    if (tape.size() != mt.size()) begin fail({what, ": image size"}); return; end
    for (int unsigned i = d_lo; i < d_hi; i++) if (tape[i] != mt[i]) begin d = i; break; end
    if (d >= 0) fail($sformatf("%s: image byte %0d is %02x, model %02x", what, d, tape[d], mt[d]));
    d_lo = 0;
    d_hi = 0;
  endtask

  // the drive idle and its window back with Main
  task automatic settle();
    int to = 0;
    int quiet = 0;
    while (quiet < 400) begin
      @(posedge clk);
      quiet = dut.dirty || sd_ack || sd_wr || sd_rd || o_bsy ? 0 : quiet + 1;
      to++;
      if (to > 2000000) $fatal(1, "FAIL the window never went back");
    end
  endtask

  // ------------------------------------------------------------ bus rules
  logic [2:0] ph_q;
  logic [7:0] db_q;
  logic       req_q;
  always @(posedge clk) begin
    if (o_req && !o_bsy) fail("REQ without BSY");
    if (o_req && req_q && {o_msg, o_cd, o_io} != ph_q) fail("phase changed while REQ");
    if (o_req && req_q && o_io && o_db != db_q) fail("data changed while REQ");
    if (!o_bsy && (o_msg || o_cd || o_io || o_db != 8'h00)) fail("bus driven while free");
    ph_q  <= {o_msg, o_cd, o_io};
    db_q  <= o_db;
    req_q <= o_req;
  end

  // ------------------------------------------------------------ initiator
  int unsigned speed = 0;          // most clocks before each handshake step
  int unsigned din_count = 0;      // data bytes received in this command
  int unsigned dout_count = 0;     // and sent
  bit          no_target = 0;

  task automatic run(input byte unsigned cdb [$], input byte unsigned dout [$], input byte unsigned ident,
                     input bit with_ident, output byte unsigned din [$], output byte unsigned status, output bit ok);
    int to;
    int ci = 0, oi = 0;
    byte unsigned msg;
    ok = 1'b0;
    din = {};
    status = 8'hFF;
    din_count = 0;
    dout_count = 0;
    // selection
    to = 0;
    while (o_bsy) begin @(posedge clk); to++; if (to > 2000000) $fatal(1, "FAIL bus never free"); end
    @(posedge clk);
    i_db  <= 8'h80 | 8'(1 << ID);
    i_atn <= with_ident;
    i_sel <= 1'b1;
    to = 0;
    while (!o_bsy) begin
      @(posedge clk);
      to++; if (to > 5000) begin
        i_sel <= 1'b0; i_db <= 8'h00; i_atn <= 1'b0;
        no_target = 1;
        return;
      end
    end
    no_target = 0;
    @(posedge clk);
    i_sel <= 1'b0;
    i_db  <= 8'h00;
    forever begin
      bit [2:0] ph;
      to = 0;
      while (!o_req && o_bsy) begin @(posedge clk); to++; if (to > 4000000) $fatal(1, "FAIL stall: no REQ for 40 ms"); end
      if (!o_bsy) break;
      repeat ($urandom_range(0, speed)) @(posedge clk);
      ph = {o_msg, o_cd, o_io};
      if (o_io) begin
        unique case (ph)
          3'b001: begin din.push_back(o_db); din_count++; end
          3'b011: status = o_db;
          3'b111: msg = o_db;
          default: fail($sformatf("phase %b", ph));
        endcase
      end else begin
        unique case (ph)
          3'b110: begin i_db <= ident; i_atn <= 1'b0; end
          3'b010: begin i_db <= ci < cdb.size() ? cdb[ci] : 8'h00; ci++; end
          3'b000: begin i_db <= oi < dout.size() ? dout[oi] : 8'h00; oi++; end
          default: fail($sformatf("phase %b", ph));
        endcase
        @(posedge clk);
      end
      i_ack <= 1'b1;
      to = 0;
      while (o_req) begin @(posedge clk); to++; if (to > 100000) $fatal(1, "FAIL REQ stays up"); end
      repeat ($urandom_range(0, speed)) @(posedge clk);
      i_ack <= 1'b0;
      i_db  <= 8'h00;
      @(posedge clk);
      if (ph == 3'b000) dout_count++;
    end
    if (msg != 8'h00) fail($sformatf("message in %02x", msg));
    ok = 1'b1;
  endtask

  // ------------------------------------------------------------ the model
  int unsigned m_pos = 0;
  bit          m_present = 0, m_cabled = 0, m_ua = 0, m_ua_rst = 0;
  bit          m_wok = 0;          // writing may start here (or at BOT)
  bit          m_moved;            // the last command reached the tape
  int unsigned m_readback = 0;     // READ bytes that a write put there
  byte unsigned m_dens = 0;
  bit          m_blk512 = 1;
  byte unsigned m_bmode = 1;
  byte unsigned m_sense [20];

  function automatic int unsigned le32(int unsigned p);
    return {mt[p + 3], mt[p + 2], mt[p + 1], mt[p]};
  endfunction
  function automatic void put(int unsigned p, int unsigned v);
    for (int i = 0; i < 4; i++) begin mt[p + i] = 8'(v >> (8 * i)); mw[p + i] = 1; touch(p + i); end
  endfunction
  function automatic bit m_wp();
    return cur_ro || mt.size() % 512 != 0;
  endfunction

  function automatic void sense(input byte unsigned key, input byte unsigned asc, input byte unsigned ascq,
                                input bit fm, input bit eom, input bit ili, input bit valid, input int unsigned inf);
    foreach (m_sense[i]) m_sense[i] = 8'h00;
    m_sense[0]  = valid ? 8'hF0 : 8'h70;
    m_sense[2]  = {fm, eom, ili, 1'b0, key[3:0]};
    m_sense[3]  = 8'(inf >> 24);
    m_sense[4]  = 8'(inf >> 16);
    m_sense[5]  = 8'(inf >> 8);
    m_sense[6]  = 8'(inf);
    m_sense[7]  = 8'd12;
    m_sense[12] = asc;
    m_sense[13] = ascq;
  endfunction
  function automatic void good();
    sense(0, 0, 0, 0, 0, 0, 0, 0);
  endfunction

  // one record forward: 0 data, 1 file mark, 2 end of data, 3 bad; its length
  function automatic int step_fwd(output int unsigned l);
    int unsigned size = mt.size();
    l = 0;
    if (size - m_pos < 4) return 2;
    l = le32(m_pos);
    if (l == 0) begin m_pos += 4; return 1; end
    if (l == 32'hFFFFFFFF) return 2;
    if (l >> 24 != 0) return 3;
    if (8 + l + (l & 1) > size - m_pos) return 3;
    return 0;
  endfunction
  // one record back: 0 data, 1 file mark, 2 beginning of tape, 3 bad
  function automatic int step_back(output int unsigned l);
    l = 0;
    if (m_pos == 0) return 2;
    if (m_pos < 4) return 3;
    l = le32(m_pos - 4);
    if (l == 0) begin m_pos -= 4; return 1; end
    if (l >> 24 != 0) return 3;
    if (8 + l + (l & 1) > m_pos) return 3;
    m_pos -= 8 + l + (l & 1);
    return 0;
  endfunction

  // the expected result of a command: data in, CHECK or not; the sense
  function automatic bit model_core(input byte unsigned cdb [$], input byte unsigned dout [$], input byte unsigned lun,
                               output byte unsigned exp [$]);
    byte unsigned op = cdb[0];
    int unsigned n24 = {cdb[2], cdb[3], cdb[4]};
    exp = {};
    if (op == 8'h03) begin
      int n = cdb[4] == 0 ? 4 : cdb[4] > 20 ? 20 : cdb[4];
      for (int i = 0; i < n; i++) exp.push_back(m_sense[i]);
      good();
      return 0;
    end
    if (op == 8'h12) begin
      byte unsigned inq [36];
      string name = "ARCHIVE VIPER 150  21247-005";
      inq = '{default: 0};
      inq[0] = lun != 0 ? 8'h7F : 8'h01; inq[1] = 8'h80; inq[2] = 8'h01; inq[3] = 8'h01; inq[4] = 8'd31;
      for (int i = 0; i < 28; i++) inq[8 + i] = name[i];
      for (int i = 0; i < (cdb[4] > 36 ? 36 : cdb[4]); i++) exp.push_back(inq[i]);
      good();
      return 0;
    end
    if (lun != 0) begin sense(5, 8'h25, 0, 0, 0, 0, 0, 0); return 1; end
    if (m_ua) begin
      m_ua = 0;
      sense(6, m_ua_rst ? 8'h29 : 8'h28, 0, 0, 0, 0, 0, 0);
      return 1;
    end
    case (op)
      8'h00, 8'h01, 8'h05, 8'h08, 8'h11, 8'h15, 8'h16, 8'h17, 8'h1A, 8'h1B, 8'h1E, 8'h0A, 8'h10, 8'h19: ;
      default: begin sense(5, 8'h20, 0, 0, 0, 0, 0, 0); return 1; end
    endcase
    if (!m_present) begin sense(2, 8'h3A, 0, 0, 0, 0, 0, 0); return 1; end
    case (op)
      8'h0A, 8'h10, 8'h19: begin
        bit fixed = op == 8'h0A && cdb[1][0];
        int unsigned n = op == 8'h19 ? 1 : fixed || op == 8'h10 ? n24 : 1;
        int unsigned l = fixed ? 512 : n24;
        int unsigned need = op == 8'h0A ? l + (l & 1) + 20 : op == 8'h10 ? 8 : 4;
        int unsigned d = 0;
        if (fixed && !m_blk512) begin sense(5, 8'h24, 0, 0, 0, 0, 0, 0); return 1; end
        if (op == 8'h10 && cdb[1][1]) begin sense(5, 8'h24, 0, 0, 0, 0, 0, 0); return 1; end
        if (m_wp() && (op != 8'h10 || n24 != 0)) begin sense(7, 8'h27, 0, 0, 0, 0, 0, 0); return 1; end
        if (op == 8'h19 ? !cdb[1][0] : n24 == 0) begin good(); return 0; end
        if (m_pos != 0 && !m_wok) begin sense(5, 8'h3B, 0, 0, 0, 0, 0, 0); return 1; end
        for (int unsigned b = 0; b < n; b++) begin
          if (mt.size() - m_pos < need) begin
            if (op == 8'h19) begin good(); return 0; end
            sense(0, 0, 2, 0, 1, 0, 1, op == 8'h0A && !fixed ? l : n - b);
            return 1;
          end
          if (op == 8'h19) begin put(m_pos, 32'hFFFFFFFF); m_wok = 1; good(); return 0; end
          put(m_pos, op == 8'h10 ? 0 : l);
          if (op == 8'h0A) begin
            for (int i = 0; i < l; i++) begin mt[m_pos + 4 + i] = dout[d]; mw[m_pos + 4 + i] = 1; touch(m_pos + 4 + i); d++; end
            if (l & 1) begin mt[m_pos + 4 + l] = 8'h00; mw[m_pos + 4 + l] = 1; touch(m_pos + 4 + l); end
            put(m_pos + 4 + l + (l & 1), l);
            m_pos += 8 + l + (l & 1);
          end else m_pos += 4;
          put(m_pos, 32'hFFFFFFFF);
          m_wok = 1;
        end
        good();
        return 0;
      end
      8'h05: begin exp = '{8'h00, 8'h00, 8'h02, 8'h00, 8'h02, 8'h00}; good(); return 0; end
      8'h1A: begin
        byte unsigned ms [12];
        if (cdb[2][5:0] != 0 && cdb[2][5:0] != 6'h3F) begin sense(5, 8'h24, 0, 0, 0, 0, 0, 0); return 1; end
        ms = '{default: 0};
        ms[0] = 11; ms[2] = (m_wp() ? 8'h80 : 8'h00) | (m_bmode << 4); ms[3] = 8; ms[4] = m_dens == 0 ? 8'h10 : m_dens;
        ms[10] = m_blk512 ? 8'h02 : 8'h00;
        for (int i = 0; i < (cdb[4] > 12 ? 12 : cdb[4]); i++) exp.push_back(ms[i]);
        good();
        return 0;
      end
      8'h15: begin
        byte unsigned d = m_dens, bm = m_bmode;
        int unsigned bl = m_blk512 ? 512 : 0;
        int n = cdb[4];
        if (n > 2) bm = dout[2][6:4];
        if (n > 4 && dout[3] >= 8) d = dout[4];
        if (n > 9 && dout[3] >= 8) bl = {dout[9], bl[15:0]};
        if (n > 10 && dout[3] >= 8) bl = {bl[23:16], dout[10], bl[7:0]};
        if (n > 11 && dout[3] >= 8) bl = {bl[23:8], dout[11]};
        if (n == 0) begin good(); return 0; end
        if ((bl != 0 && bl != 512) || !(d == 0 || d == 5 || d == 8'h0F || d == 8'h10)) begin
          sense(5, 8'h26, 0, 0, 0, 0, 0, 0); return 1;
        end
        m_dens = d; m_blk512 = bl != 0; m_bmode = bm;
        good();
        return 0;
      end
      8'h01, 8'h1B: begin m_pos = 0; good(); return 0; end
      8'h08: begin
        bit fixed = cdb[1][0], sili = cdb[1][1];
        int unsigned l;
        if ((fixed && sili) || (fixed && !m_blk512)) begin sense(5, 8'h24, 0, 0, 0, 0, 0, 0); return 1; end
        if (n24 == 0) begin good(); return 0; end
        if (fixed) begin
          for (int unsigned b = 0; b < n24; b++) begin
            int r = step_fwd(l);
            if (r == 1) begin sense(0, 0, 1, 1, 0, 0, 1, n24 - b); return 1; end
            if (r == 2) begin sense(8, 0, 5, 0, 1, 0, 1, n24 - b); return 1; end
            if (r == 3) begin sense(3, 8'h11, 0, 0, 0, 0, 1, n24 - b); return 1; end
            if (l != 512) begin m_pos += 8 + l + (l & 1); sense(0, 0, 0, 0, 0, 1, 1, n24 - b); return 1; end
            for (int i = 0; i < 512; i++) exp.push_back(mt[m_pos + 4 + i]);
            if (mw[m_pos + 4]) m_readback++;
            m_pos += 520;
          end
          good();
          return 0;
        end else begin
          int r = step_fwd(l);
          if (r == 1) begin sense(0, 0, 1, 1, 0, 0, 1, n24); return 1; end
          if (r == 2) begin sense(8, 0, 5, 0, 1, 0, 1, n24); return 1; end
          if (r == 3) begin sense(3, 8'h11, 0, 0, 0, 0, 1, n24); return 1; end
          for (int i = 0; i < (l < n24 ? l : n24); i++) exp.push_back(mt[m_pos + 4 + i]);
          if (l > 0 && mw[m_pos + 4]) m_readback++;
          m_pos += 8 + l + (l & 1);
          if (l != n24 && !(sili && l < n24)) begin sense(0, 0, 0, 0, 0, 1, 1, n24 - l); return 1; end
          good();
          return 0;
        end
      end
      8'h11: begin
        int code = cdb[1][2:0];
        int signed c = {{8{cdb[2][7]}}, cdb[2], cdb[3], cdb[4]};
        int unsigned l, m;
        if (code != 0 && code != 1 && code != 3) begin sense(5, 8'h24, 0, 0, 0, 0, 0, 0); return 1; end
        if (code == 3) begin
          forever begin
            int r = step_fwd(l);
            if (r == 2) begin good(); return 0; end
            if (r == 3) begin sense(3, 8'h11, 0, 0, 0, 0, 1, n24); return 1; end
            if (r == 0) m_pos += 8 + l + (l & 1);
          end
        end
        if (c == 0) begin good(); return 0; end
        m = c < 0 ? -c : c;
        for (int unsigned i = 0; i < m; ) begin
          int r = c > 0 ? step_fwd(l) : step_back(l);
          if (r == 3) begin sense(3, 8'h11, 0, 0, 0, 0, 1, m - i); return 1; end
          if (r == 2) begin
            if (c > 0) sense(8, 0, 5, 0, 1, 0, 1, m - i); else sense(0, 0, 4, 0, 1, 0, 1, m - i);
            return 1;
          end
          if (r == 1) begin
            if (code == 0) begin sense(0, 0, 1, 1, 0, 0, 1, m - i); return 1; end
            i++;
          end else begin
            if (c > 0) m_pos += 8 + l + (l & 1);
            if (code == 0) i++;
          end
        end
        good();
        return 0;
      end
      default: begin good(); return 0; end
    endcase
  endfunction

  // and where writing may start: where a READ, SPACE (not backward),
  // REWIND or LOAD/UNLOAD left the tape, but not after a medium error
  function automatic bit model(input byte unsigned cdb [$], input byte unsigned dout [$], input byte unsigned lun,
                               output byte unsigned exp [$]);
    byte unsigned op = cdb[0];
    bit r;
    bit back = op == 8'h11 && cdb[2][7] && cdb[1][2:0] != 3'd3;
    bit pre = m_present && !m_ua && lun == 0;
    r = model_core(cdb, dout, lun, exp);
    // past the checks that come before the tape moves
    if (pre && (op == 8'h01 || op == 8'h1B || op == 8'h08 || op == 8'h11)
        && !(m_sense[2][3:0] == 4'h5 && m_sense[12] == 8'h24))
      m_wok = !back && m_sense[2][3:0] != 4'h3;
    return r;
  endfunction

  // ------------------------------------------------------------ commands
  function automatic void rand_cmd(output byte unsigned cdb [$], output byte unsigned dout [$]);
    int w = $urandom_range(0, 119);
    cdb = '{0, 0, 0, 0, 0, 0};
    dout = {};
    if (w < 30) begin                       // READ fixed
      cdb[0] = 8'h08; cdb[1] = 8'h01; cdb[4] = 8'($urandom_range(0, 24));
      if ($urandom_range(0, 30) == 0) cdb[1] = 8'h03;
    end else if (w < 40) begin              // READ variable
      int unsigned t = $urandom_range(0, 1600);
      cdb[0] = 8'h08; cdb[1] = $urandom_range(0, 1) ? 8'h02 : 8'h00; {cdb[2], cdb[3], cdb[4]} = 24'(t);
    end else if (w < 55) begin              // SPACE blocks
      int signed c = $urandom_range(0, 40) - 20;
      cdb[0] = 8'h11; cdb[1] = 8'h00; {cdb[2], cdb[3], cdb[4]} = 24'(c);
    end else if (w < 65) begin              // SPACE file marks
      int signed c = $urandom_range(0, 8) - 4;
      cdb[0] = 8'h11; cdb[1] = 8'h01; {cdb[2], cdb[3], cdb[4]} = 24'(c);
    end else if (w < 67) begin cdb[0] = 8'h11; cdb[1] = 8'h03;
    end else if (w < 68) begin cdb[0] = 8'h11; cdb[1] = 8'h02; cdb[4] = 8'h01;
    end else if (w < 72) begin cdb[0] = 8'h01;
    end else if (w < 74) begin cdb[0] = 8'h1B; cdb[4] = 8'($urandom_range(0, 1));
    end else if (w < 77) begin cdb[0] = 8'h00;
    end else if (w < 79) begin cdb[0] = 8'h12; cdb[4] = 8'($urandom_range(0, 60));
    end else if (w < 82) begin cdb[0] = 8'h1A; cdb[2] = $urandom_range(0, 5) == 0 ? 8'h01 : $urandom_range(0, 1) ? 8'h3F : 8'h00;
      cdb[4] = 8'($urandom_range(0, 20));
    end else if (w < 88) begin              // MODE SELECT
      int unsigned bl = $urandom_range(0, 5) == 0 ? 1024 : $urandom_range(0, 3) == 0 ? 0 : 512;
      byte unsigned d = $urandom_range(0, 5) == 0 ? 8'h11 : 8'($urandom_range(0, 1) ? 0 : 8'h0F);
      cdb[0] = 8'h15; cdb[4] = $urandom_range(0, 6) == 0 ? 8'd4 : 8'd12;
      dout = '{0, 0, 8'h10, 8, d, 0, 0, 0, 0, 8'(bl >> 16), 8'(bl >> 8), 8'(bl)};
    end else if (w < 90) begin cdb[0] = 8'h05;
    end else if (w < 93) begin cdb[0] = 8'h1E; cdb[4] = 8'h01;
    end else if (w < 95) begin cdb[0] = 8'h25; cdb = '{8'h25, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    end else if (w < 100) begin cdb[0] = 8'h03; cdb[4] = 8'($urandom_range(0, 30));
    end else if (w < 108) begin             // WRITE fixed
      int n = $urandom_range(0, 9) == 0 ? 0 : $urandom_range(0, 4) == 0 ? $urandom_range(9, 24) : $urandom_range(1, 8);
      cdb[0] = 8'h0A; cdb[1] = 8'h01; cdb[4] = 8'(n);
      repeat (n * 512) dout.push_back(8'($urandom));
    end else if (w < 111) begin             // WRITE variable
      int unsigned l = $urandom_range(0, 9) == 0 ? 0 : $urandom_range(1, 1600);
      cdb[0] = 8'h0A; {cdb[2], cdb[3], cdb[4]} = 24'(l);
      repeat (l) dout.push_back(8'($urandom));
    end else if (w < 115) begin             // WRITE FILEMARKS
      cdb[0] = 8'h10; cdb[4] = 8'($urandom_range(0, 3));
      cdb[1] = $urandom_range(0, 15) == 0 ? 8'h02 : 8'($urandom_range(0, 1));
    end else if (w < 117) begin             // ERASE
      cdb[0] = 8'h19; cdb[1] = $urandom_range(0, 3) == 0 ? 8'h00 : 8'h01;
    end else begin cdb[0] = 8'h01;
    end
  endfunction

  // a WRITE of 1 to 8 blocks, or of one record
  function automatic void rand_write(output byte unsigned cdb [$], output byte unsigned dout [$]);
    int unsigned l = $urandom_range(0, 2) == 0 ? $urandom_range(1, 1600) : 512 * $urandom_range(1, 8);
    bit fixed = l % 512 == 0;
    cdb = '{8'h0A, 8'(fixed), 0, 0, 0, 0};
    {cdb[2], cdb[3], cdb[4]} = 24'(fixed ? l / 512 : l);
    dout = {};
    repeat (l) dout.push_back(8'($urandom));
  endfunction

  function automatic string msense();
    string t = "";
    foreach (m_sense[i]) t = {t, $sformatf("%02x", m_sense[i])};
    return t;
  endfunction
  function automatic string hex(input byte unsigned b [$]);
    string s = "";
    foreach (b[i]) s = {s, $sformatf("%02x", b[i])};
    return s;
  endfunction

  // what the commands ended with, by the model: good, file mark, end of
  // data, beginning of tape, incorrect length, medium error, attention,
  // not ready, illegal, protected, READ data, swap in a READ; records
  // written, file marks written, either not at BOT, no room (end of
  // medium), not where writing may start, READ of what was written, ERASE
  // that wrote, a reset during a write, a swap during a write
  int unsigned cov [21];
  localparam string COV [21] = '{"good", "FM", "EOD", "BOT", "ILI", "medium", "UA", "not ready", "illegal", "protect", "data", "swap",
                                 "written", "marks", "append", "full", "position", "readback", "erase", "cut", "wswap"};
  function automatic void tally(input byte unsigned op, input int n);
    if (m_sense[2] == 8'h00 && m_sense[13] == 8'h00 && m_sense[12] == 8'h00) cov[0]++;
    if (m_sense[2][7]) cov[1]++;
    if (m_sense[2][3:0] == 4'h8) cov[2]++;
    if (m_sense[13] == 8'h04) cov[3]++;
    if (m_sense[2][5]) cov[4]++;
    if (m_sense[2][3:0] == 4'h3) cov[5]++;
    if (m_sense[2][3:0] == 4'h6) cov[6]++;
    if (m_sense[2][3:0] == 4'h2) cov[7]++;
    if (m_sense[2][3:0] == 4'h5) cov[8]++;
    if (m_sense[2][3:0] == 4'h7) cov[9]++;
    if (op == 8'h08 && n > 0) cov[10]++;
  endfunction

  // a command, the model's answer, both compared; then REQUEST SENSE
  task automatic one(input byte unsigned cdb [$], input byte unsigned dout [$], input string tag);
    byte unsigned din [$], exp [$], st, lun, ident;
    bit ok, chk;
    int unsigned p0 = m_pos, rb0 = m_readback, n24 = {cdb[2], cdb[3], cdb[4]};
    bit wr = cdb[0] == 8'h0A || cdb[0] == 8'h10 || cdb[0] == 8'h19;
    lun   = $urandom_range(0, 40) == 0 ? 8'd1 : 8'd0;
    ident = 8'hC0 | lun;
    chk = model(cdb, dout, lun, exp);
    if (cdb[0] != 8'h03) tally(cdb[0], exp.size());
    if (!chk && cdb[0] == 8'h0A && n24 != 0) cov[12]++;
    if (!chk && cdb[0] == 8'h10 && n24 != 0) cov[13]++;
    if (!chk && (cdb[0] == 8'h0A || cdb[0] == 8'h10) && n24 != 0 && p0 != 0) cov[14]++;
    if (cdb[0] != 8'h03 && m_sense[2] == 8'h40 && m_sense[13] == 8'h02) cov[15]++;
    if (cdb[0] != 8'h03 && m_sense[12] == 8'h3B) cov[16]++;
    if (m_readback != rb0) cov[17]++;
    if (!chk && cdb[0] == 8'h19 && cdb[1][0] && mt.size() - p0 >= 4) cov[18]++;
    run(cdb, dout, ident, 1'b1, din, st, ok);
    if (trace) $display("%s %s lun %0d: status %02x, %0d bytes; model %0d, sense %s", tag, hex(cdb), lun, st, din.size(), chk, msense());
    if (no_target) begin
      if (m_cabled) fail({tag, ": no answer"});
      return;
    end
    checks++;
    if (!ok) fail({tag, ": did not end"});
    if (wr) same($sformatf("%s %s", tag, hex(cdb)));
    if (st != {6'd0, chk, 1'b0}) fail($sformatf("%s %s: status %02x, model %0d", tag, hex(cdb), st, chk));
    if (din != exp) begin
      int d = 0;
      while (d < din.size() && d < exp.size() && din[d] == exp[d]) d++;
      fail($sformatf("%s %s: data %0d bytes, model %0d; from byte %0d: %s / %s, pos %0d", tag, hex(cdb), din.size(), exp.size(),
                     d, d < din.size() ? $sformatf("%02x", din[d]) : "-", d < exp.size() ? $sformatf("%02x", exp[d]) : "-", m_pos));
    end
    // sense, always 20 bytes
    if (cdb[0] != 8'h03) begin
      byte unsigned rs [$] = '{8'h03, 0, 0, 0, 20, 0};
      chk = model(rs, none, 0, exp);
      run(rs, none, 8'hC0, $urandom_range(0, 1), din, st, ok);
      checks++;
      if (st != 8'h00 || din != exp)
        fail($sformatf("%s %s: sense %s, model %s", tag, hex(cdb), hex(din), hex(exp)));
    end
  endtask

  task automatic new_tape(input bit eject, input bit blank = 0);
    if (!eject) pick_tape(blank || $urandom_range(0, 9) < 4 ? -1 : $urandom_range(0, 5));
    if (blank) next_ro = 0;
    mount(eject);
    m_present = !eject;
    if (!eject) m_cabled = 1;
    m_ua = 1; m_ua_rst = 0; m_pos = 0; m_wok = 0;
  endtask

  // the tape swapped in: plain, every tenth with an early bad record
  int unsigned n_swaps = 0;
  function automatic int swap_kind();
    n_swaps++;
    return n_swaps % 10 == 5 ? 6 : 0;
  endfunction

  // a new tape once that many data bytes have come (or gone), or (-2) as
  // soon as the window is to go back
  int swap_after = -1;
  bit swapping = 0;                // the mount is on its way
  bit trace;
  initial forever begin
    @(posedge clk);
    if (((swap_after >= 0 && din_count + dout_count >= swap_after) || (swap_after == -2 && sd_wr)) && o_bsy) begin
      swap_after = -1;
      swapping   = 1;
      pick_tape(swap_kind());
      mount(1'b0);
      swapping   = 0;
    end
  end

  // a reset once that many data bytes have gone out: of the bus, or the machine
  int  cut_after = -1;
  bit  cut_bus, cut_done;
  initial forever begin
    @(posedge clk);
    if (cut_after >= 0 && dout_count >= cut_after && o_bsy) begin
      cut_after = -1;
      cut_done  = 0;
      if (cut_bus) i_rst <= 1'b1; else rst_n <= 1'b0;
      repeat ($urandom_range(2, 30)) @(posedge clk);
      i_rst <= 1'b0;
      rst_n <= 1'b1;
      repeat (5) @(posedge clk);
      cut_done = 1;
    end
  end

  // a READ of many blocks; a new tape when some of its bytes have gone
  task automatic change_during(input int after);
    byte unsigned cdb [$] = '{8'h08, 8'h01, 0, 0, 8'd40, 0}, din [$], exp [$], st;
    bit ok, chk, late;
    chk = model(cdb, none, 0, exp);
    swap_after = after;
    run(cdb, none, 8'hC0, 1'b1, din, st, ok);
    while (swapping) @(posedge clk);
    if (trace) $display("  swap: after %0d, READ gave %0d of %0d, status %02x, swapped %0d", after, din.size(), exp.size(), st, swap_after < 0);
    late = swap_after >= 0;
    if (late) begin                  // the READ ended first
      swap_after = -1;
      pick_tape(swap_kind());
      mount(1'b0);
    end
    checks++;
    m_present = 1; m_pos = 0; m_wok = 0;
    if (st == 8'h02 && !late) begin
      // stopped: unit attention, and the bytes so far as the model has them
      byte unsigned rs [$] = '{8'h03, 0, 0, 0, 20, 0}, sn [$];
      bit same = din.size() <= exp.size();
      for (int i = 0; same && i < din.size(); i++) same = din[i] == exp[i];
      if (!same) begin
        int d = 0;
        while (d < din.size() && d < exp.size() && din[d] == exp[d]) d++;
        fail($sformatf("change during READ: %0d bytes not the model's %0d, from byte %0d, chk %0d, pos %0d", din.size(), exp.size(), d, chk, m_pos));
      end
      run(rs, none, 8'hC0, 1'b1, sn, st, ok);
      if (sn[2] == 8'h06 && din.size() < exp.size()) cov[11]++;
      if (!chk && (sn[2] != 8'h06 || sn[12] != 8'h28)) fail($sformatf("change during READ: sense %s", hex(sn)));
      // a check of the old tape leaves the attention for the next command
      m_ua = sn[2] != 8'h06;
      m_ua_rst = 0;
      good();
    end else begin
      if (din != exp || st != {6'd0, chk, 1'b0}) fail("change after READ: data or status");
      m_ua = 1; m_ua_rst = 0;
    end
  endtask

  // a writable tape at a place where writing may start, in 512-byte mode
  task automatic prepare_write();
    byte unsigned c [$];
    if (!m_present || m_wp()) new_tape(1'b0, 1'b1);
    if (m_ua) begin c = '{8'h00, 0, 0, 0, 0, 0}; one(c, none, "prepare"); end
    if (!m_blk512) begin
      byte unsigned d [$] = '{0, 0, 8'h10, 8, 0, 0, 0, 0, 0, 0, 8'h02, 0};
      c = '{8'h15, 0, 0, 0, 12, 0};
      one(c, d, "prepare");
    end
    if ((m_pos != 0 && !m_wok) || $urandom_range(0, 1)) begin c = '{8'h01, 0, 0, 0, 0, 0}; one(c, none, "prepare"); end
  endtask

  // a WRITE of blocks, cut by a reset in the middle of a block; the blocks
  // before it are on the image, and the start of the one cut
  task automatic cut_during(input bit bus);
    byte unsigned cdb [$], dout [$], din [$], exp [$], st;
    bit ok, chk, wok0;
    int unsigned n = $urandom_range(2, 12), p0, after, j, upto;
    prepare_write();
    cdb = '{8'h0A, 8'h01, 0, 0, 8'(n), 0};
    dout = {};
    repeat (n * 512) dout.push_back(8'($urandom));
    do after = $urandom_range(1, n * 512 - 1); while (after % 512 == 0);
    p0 = m_pos; wok0 = m_wok;
    chk = model(cdb, dout, 0, exp);
    cut_bus = bus; cut_done = 0;
    cut_after = after;
    run(cdb, dout, 8'hC0, 1'b1, din, st, ok);
    checks++;
    if (cut_after >= 0) begin          // the WRITE ended first
      cut_after = -1;
      if (st != {6'd0, chk, 1'b0}) fail($sformatf("WRITE before a cut: status %02x, model %0d", st, chk));
      same("WRITE before a cut");
      return;
    end
    while (!cut_done) @(posedge clk);
    settle();
    j    = (after - 1) / 512;
    upto = p0 + j * 520 + 4 + (after - 1) % 512;
    for (int i = 0; i < upto; i++)
      if (tape[i] != mt[i]) begin
        fail($sformatf("cut during WRITE after %0d bytes: image byte %0d is %02x, model %02x", after, i, tape[i], mt[i]));
        break;
      end
    if (trace) $display("  cut (%s): after %0d bytes of %0d, record %0d", bus ? "bus" : "machine", after, n * 512, j);
    cov[19]++;
    mt = tape;
    d_lo = 0;
    d_hi = 0;
    m_dens = 0; m_blk512 = 1; m_bmode = 1; good(); m_sense[0] = 8'h70;
    if (bus) begin m_pos = 0; m_wok = 0; m_ua = 1; m_ua_rst = 1; end
    else begin m_pos = p0 + j * 520; m_wok = wok0 || j > 0; end
  endtask

  // a WRITE of blocks; a new tape when some of its bytes have gone. The new
  // tape gets nothing of the old one.
  task automatic swap_during_write();
    byte unsigned cdb [$], dout [$], din [$], exp [$], st;
    bit ok, chk, late;
    int unsigned n = $urandom_range(2, 12);
    prepare_write();
    cdb = '{8'h0A, 8'h01, 0, 0, 8'(n), 0};
    dout = {};
    repeat (n * 512) dout.push_back(8'($urandom));
    chk = model(cdb, dout, 0, exp);
    swap_after = $urandom_range(0, 1) ? -2 : $urandom_range(1, n * 512 - 1);
    run(cdb, dout, 8'hC0, 1'b1, din, st, ok);
    while (swapping) @(posedge clk);
    late = swap_after != -1;
    checks++;
    if (late) begin                  // the WRITE ended first
      swap_after = -1;
      if (st != {6'd0, chk, 1'b0}) fail($sformatf("WRITE before a swap: status %02x, model %0d", st, chk));
      same("WRITE before a swap");
      pick_tape(swap_kind());
      mount(1'b0);
      m_ua = 1;
    end else begin
      byte unsigned rs [$] = '{8'h03, 0, 0, 0, 20, 0}, sn [$];
      byte unsigned ms [$];
      ms = {};
      foreach (m_sense[i]) ms.push_back(m_sense[i]);
      run(rs, none, 8'hC0, 1'b1, sn, st, ok);
      if (sn[2] == 8'h06 && sn[12] == 8'h28) begin
        m_ua = 0;
        cov[20]++;
      end else begin
        // the WRITE had ended as the model has it, just as the tape went
        if (sn != ms) fail($sformatf("swap during WRITE: sense %s, model %s", hex(sn), hex(ms)));
        m_ua = 1;
      end
    end
    m_ua_rst = 0; m_present = 1; m_pos = 0; m_wok = 0;
    if (!late) good();
    settle();
    same("the tape swapped in during a WRITE");
  endtask

  // ------------------------------------------------------------ the test
  initial begin
    int seed = 1, ncmd = 3000;
    byte unsigned cdb [$], dout [$], din [$], st;
    bit ok;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("cmds=%d", ncmd));
    trace = $test$plusargs("trace");
    void'($urandom(seed));
    foreach (m_sense[i]) m_sense[i] = 0;
    m_sense[0] = 8'h70; m_sense[7] = 8'd12;
    repeat (10) @(posedge clk);
    por_n <= 1'b1;
    rst_n <= 1'b1;
    repeat (10) @(posedge clk);

    // no tape yet: no answer
    cdb = '{8'h00, 0, 0, 0, 0, 0};
    run(cdb, none, 8'hC0, 1'b1, din, st, ok);
    if (!no_target) fail("answers before a tape came");

    new_tape(1'b0);
    for (int c = 0; c < ncmd; c++) begin
      int e = $urandom_range(0, 199);
      if (trace && e <= 8) $display("cmd %0d: event %0d", c, e);
      speed = $urandom_range(0, 3) == 0 ? $urandom_range(0, 40) : $urandom_range(0, 3);
      if (e == 0 || e == 7 || e == 8) new_tape($urandom_range(0, 3) == 0);
      else if (e == 1) begin
        // bus reset: rewinds, defaults, attention
        @(posedge clk); i_rst <= 1'b1; repeat (30) @(posedge clk); i_rst <= 1'b0; repeat (5) @(posedge clk);
        m_pos = 0; m_wok = 0; m_dens = 0; m_blk512 = 1; m_bmode = 1; good(); m_sense[0] = 8'h70;
        if (m_present) begin m_ua = 1; m_ua_rst = 1; end
      end else if (e == 2) begin
        // machine reset: defaults; the position stays
        @(posedge clk); rst_n <= 1'b0; repeat (30) @(posedge clk); rst_n <= 1'b1; repeat (5) @(posedge clk);
        m_dens = 0; m_blk512 = 1; m_bmode = 1; good();
      end else if (e >= 3 && e <= 6 && m_present) change_during($urandom_range(0, 1500));
      else if (e == 9 || e == 10) cut_during(e == 9);
      else if (e == 11 || e == 12) swap_during_write();
      else if (e == 13) begin
        // back a block, then a write: not where writing may start
        byte unsigned c [$];
        prepare_write();
        c = '{8'h11, 0, 8'hFF, 8'hFF, 8'hFF, 0};
        one(c, none, "back");
        rand_write(c, dout);
        one(c, dout, "after back");
      end else if (e == 14) begin
        // a small blank tape: a record that leaves about a block's room,
        // then more writes until it is full
        byte unsigned c [$];
        int unsigned l;
        new_tape(1'b0, 1'b1);
        c = '{8'h00, 0, 0, 0, 0, 0};
        one(c, none, "small");
        l = next_tape.size() - 8 - $urandom_range(516, 540);
        c = '{8'h0A, 0, 0, 0, 0, 0};
        {c[2], c[3], c[4]} = 24'(l);
        dout = {};
        repeat (l) dout.push_back(8'($urandom));
        one(c, dout, "near the end");
        for (int i = 0; i < 4; i++) begin
          rand_write(c, dout);
          one(c, dout, "fill");
        end
      end
      else begin
        rand_cmd(cdb, dout);
        one(cdb, dout, $sformatf("cmd %0d", c));
      end
    end
    settle();
    d_lo = 0;
    d_hi = tape.size();
    same("the end");
    $display("%0d commands, %0d checks, %0d window fills, %0d write-backs", ncmd, checks, n_fills, n_backs);
    begin
      string line = "";
      bit all = 1;
      foreach (cov[i]) begin
        line = {line, $sformatf(" %s %0d", COV[i], cov[i])};
        if (cov[i] == 0) all = 0;
      end
      $display("ended:%s", line);
      if (!all && ncmd >= 1000) fail("a case never came");
    end
    if (errors == 0 && checks > ncmd) $display("PASS seed %0d", seed);
    else $display("FAIL seed %0d, %0d errors", seed, errors);
    $finish;
  end

  // watchdog: the whole run
  initial begin
    #2s;
    $display("FAIL watchdog");
    $finish;
  end
endmodule
`default_nettype wire
