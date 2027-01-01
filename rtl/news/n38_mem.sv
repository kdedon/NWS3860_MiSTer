// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Shares the SDRAM port between the machine's memory clients, one access
// (1 to 8 words) at a time.
//
//   c_req[N], payload --> pick --> nxt (one-hot) --> m_* (held) --> SDRAM
//   c_ack[cur] <------------------------------------ m_ack
//
// The next client is picked while the current access runs, so accesses
// follow each other without a gap. Order: scan-out; then a DMAC, but not
// twice running while a client below waits; then R3000, IOP, raster engine
// and ROM loader in turn, starting after the one served last.
//
// Test-and-set touches bits 31:24 only. A read is a read and a write of 80
// to that byte, with the port held in between; the old word is acked after
// the write. A write changes that byte alone.
//
// Addresses from 7C00000 up go to the top 4 MB of the first 32 or 64 MB of
// the module. Main memory of 80 MB, which needs a 128 MB module, has its own
// 4 MB there in the module's top 4 MB instead:
//
//   main memory      module of 32 MB     64 MB       128 MB
//   0-              0-                  0-          0-
//   3C00000-         none                none        7C00000-
//   7C00000-        1C00000-            3C00000-    3C00000-
//
// Other addresses past the fitted memory never reach the SDRAM: reads give
// ones, writes are dropped.
//
// A client that drops its request early gets no more acks for it; the
// access still runs to its end, and a new request waits for that.
`default_nettype none

module n38_mem (
  input  logic              clk,
  input  logic              rst_n,
  input  logic              mod32,       // 32 MB module; steady while clients run
  input  logic [2:0]        bank,        // last 16 MB of main memory: 0 16 MB, 1 32, 2 48, 4 80

  // index: 0 scan-out, 1 and 2 DMACs, 3 R3000, 4 IOP, 5 raster engine, 6 loader
  input  logic [6:0]        c_req,
  input  logic [6:0]        c_we,
  input  logic [6:0]        c_tas,
  input  logic [6:0][26:2]  c_addr,
  input  logic [6:0][3:0]   c_be,
  input  logic [6:0][31:0]  c_wdata,
  input  logic [6:0][3:0]   c_burst,     // read words, 0 counts as 1
  output logic [6:0]        c_ack,
  output logic              c_last,
  output logic [31:0]       c_rdata,

  output logic              m_req,
  output logic              m_we,
  output logic [26:2]       m_addr,
  output logic [3:0]        m_be,
  output logic [31:0]       m_wdata,
  output logic [5:0]        m_burst,
  input  logic              m_ack,
  input  logic              m_last,
  input  logic [31:0]       m_rdata
);

  // ------------------------------------------------------------ pick
  // Justification: (reg-b) nxt: the client to serve next, one-hot.
  // (reg-a) busy, cur: the access under way; rr: the lower client served
  // last; dma_prev: a DMAC was served after the last lower client;
  // dma_last: which one.
  logic [6:0] elig, pick, nxt, cur;
  logic [3:0] lo_req, lo_pick, rr;
  logic [7:0] lo_dbl, lo_sel;
  logic       busy, dma_prev, dma_last, load, done;

  assign elig   = c_req & ~(busy ? cur : 7'd0);
  assign lo_req = elig[6:3];

  // first requester after the one served last
  assign lo_dbl  = {lo_req, lo_req};
  assign lo_sel  = lo_dbl & ~(lo_dbl - {3'd0, rr, 1'b0});
  assign lo_pick = lo_sel[7:4] | lo_sel[3:0];

  always_comb begin
    pick = '0;
    if (elig[0]) begin
      pick[0] = 1'b1;
    end else if (elig[2:1] != 2'b00 && !(dma_prev && lo_req != 4'd0)) begin
      if (elig[1] && (!elig[2] || dma_last)) pick[1] = 1'b1;
      else                                   pick[2] = 1'b1;
    end else begin
      pick[6:3] = lo_pick;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) nxt <= '0;
    else        nxt <= pick;
  end

  assign load = (!busy || done) && (nxt & c_req) != 7'd0;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      rr       <= 4'b1000;
      dma_prev <= 1'b0;
    end else if (load && nxt[6:3] != 4'd0) begin
      rr       <= nxt[6:3];
      dma_prev <= 1'b0;
    end else if (load && nxt[2:1] != 2'b00) begin
      dma_prev <= 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n)                          dma_last <= 1'b1;
    else if (load && nxt[2:1] != 2'b00) dma_last <= nxt[2];
  end

  // ------------------------------------------------------------ payload
  logic        s_we, s_tas, s_one;
  logic [26:2] s_addr;
  logic [3:0]  s_be, s_burst;
  logic [31:0] s_wdata;

  always_comb begin
    s_we    = |(c_we & nxt);
    s_tas   = |(c_tas & nxt);
    s_addr  = '0;
    s_be    = '0;
    s_wdata = '0;
    s_burst = '0;
    for (int i = 0; i < 7; i++) begin
      s_addr  |= c_addr[i]  & {25{nxt[i]}};
      s_be    |= c_be[i]    & {4{nxt[i]}};
      s_wdata |= c_wdata[i] & {32{nxt[i]}};
      s_burst |= c_burst[i] & {4{nxt[i]}};
    end
  end
  assign s_one = s_we || s_burst <= 4'd1;

  // Justification: (reg-a) the access under way and its payload; tas_rd:
  // the read half of a test-and-set; orphan: its client has gone.
  logic [26:2] addr;
  logic        tas_rd, orphan, top, none, ack;

  always_ff @(posedge clk) begin
    if (!rst_n)    busy <= 1'b0;
    else if (load) busy <= 1'b1;
    else if (done) busy <= 1'b0;
  end

  always_ff @(posedge clk) begin
    if (!rst_n)    cur <= '0;
    else if (load) cur <= nxt;
  end

  always_ff @(posedge clk) begin
    if (load) begin
      addr    <= s_addr;
      m_we    <= s_we;
      m_be    <= (s_tas && s_we) ? (s_be & 4'b1000) : s_be;
      m_wdata <= s_wdata;
      m_burst <= s_one ? 6'd1 : {2'b00, s_burst};
    end else if (tas_rd && m_ack) begin
      m_we    <= 1'b1;
      m_be    <= 4'b1000;
      m_wdata <= 32'h8000_0000;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n)               tas_rd <= 1'b0;
    else if (load)            tas_rd <= s_tas && s_one && !s_we;
    else if (m_ack || ob_ack) tas_rd <= 1'b0;
  end

  always_ff @(posedge clk) begin
    if (!rst_n || load)                     orphan <= 1'b0;
    else if (busy && (cur & c_req) == 7'd0) orphan <= 1'b1;
  end

  // ------------------------------------------------------------ address
  assign top    = addr[26:22] == 5'h1F;
  assign none   = !top && addr[26:24] > bank;
  assign m_req  = busy && !none;
  assign m_addr = {top ? (mod32 ? 5'h07 : 5'h0F) : addr[26:22] == 5'h0F ? 5'h1F : addr[26:22], addr[21:2]};

  // no memory there: acks from here
  // Justification: (reg-a) words still to ack; the ack and its last flag.
  logic [3:0] ob_left;
  logic       ob_ack, ob_last, ob_go;

  assign ob_go = busy && none && ob_left != 4'd0;

  always_ff @(posedge clk) begin
    if (load)       ob_left <= s_one ? 4'd1 : s_burst;
    else if (ob_go) ob_left <= ob_left - 4'd1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) ob_ack <= 1'b0;
    else        ob_ack <= ob_go;
  end

  always_ff @(posedge clk) ob_last <= ob_left == 4'd1;

  // ------------------------------------------------------------ answer
  assign ack     = ob_ack || (m_ack && !tas_rd);
  assign c_last  = ob_ack ? ob_last : m_last;
  assign done    = ack && c_last;
  assign c_ack   = (ack && !orphan) ? cur : 7'd0;
  // m_rdata keeps the word read through the write half of a test-and-set
  assign c_rdata = m_rdata | {32{ob_ack}};

endmodule
`default_nettype wire
