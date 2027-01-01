// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/kmin/kmin_scsi_ddr.sv, differs from 181dfb2 (MANIFEST); error
// replies (bad) added.
// Disk blocks between the target's buffer and Main through DDR3. sd_rd,
// sd_wr and sd_ack still carry the request; only the data moves here.
//
// 64-bit words from dk_addr 0:
//   0            Main  reply: the request it has served
//   1            core  the request, written anew for each one
//   0x200-0x3FF  both  data, one request's, byte i in lane i & 7
//
//   request: 31:0 block, 37:32 blocks - 1, 39:38 1 read, 2 write, 42:40
//   hps_io slot, 44 the data area holds the write's data, 55:48 sequence
//   number, 63:56 D5h
//
//        core                          Main
//   write's data; reply = 0, request
//   request read back; sd_rd/sd_wr up
//                                      read: data; write: takes the data
//                                      reply = request
//                                      sd_ack up and down, no words
//   reply read and compared
//   read's data
//
// A Main without this sends words during sd_ack and the request ends
// there. A write's data goes out only once Main has answered here (on),
// and not after words came. An ack with neither words nor the reply (Main
// restarted, or it answered a request from before a reset) runs the
// request again, with words (off: the request's top byte is 0).
//
// A reply of the request with E5h in its top byte: Main did not serve it (a
// read has no data, a write was not taken). The request ends with bad.
//
// Bursts are 16 words. dk_act is high while a burst needs the port.
`default_nettype none

module kmin_scsi_ddr (
  input  logic        clk,
  input  logic        rst_n,

  // held until done or again
  input  logic        pre,          // before sd_rd or sd_wr
  input  logic        post,         // after an ack without words
  input  logic        words,        // a request was served with words
  output logic        done,
  output logic        again,
  output logic        on,
  output logic        bad,          // with done: Main did not serve it

  input  logic        wr,           // the request
  input  logic [2:0]  slot,
  input  logic [31:0] lba,
  input  logic [3:0]  n,            // blocks, 1-8

  // the buffer: x_q two clocks after x_addr
  output logic [11:0] x_addr,
  output logic        x_we,
  output logic [7:0]  x_d,
  input  logic [7:0]  x_q,

  output logic        dk_act,
  output logic        dk_rd,
  output logic        dk_we,
  output logic [9:0]  dk_addr,
  output logic [7:0]  dk_burst,
  output logic [63:0] dk_din,
  input  logic        dk_busy,
  input  logic [63:0] dk_dout,
  input  logic        dk_dout_ready
);

  typedef enum logic [3:0] {
    D_IDLE, D_GET, D_PUT1, D_PUT, D_RD, D_RDW, D_LOAD, D_STORE, D_CMP, D_CHK
  } d_e;

  // Justification: (reg-a) sequencer; hdr: the request and reply words, not
  // data; own: the request is read back; the data in DDR3; sequence number
  // (kept over reset: a reply from before it must not match); the burst and
  // its words; the byte in the buffer; the word in hand, gathered from or
  // shifted out to the buffer, or on dk_din, and the one behind it (q).
  // (reg-b) the compare, and what goes into the burst store.
  d_e          st;
  logic        hdr, own, off, filled, eq, e5;
  logic [7:0]  seq = 8'd0;
  logic [4:0]  bi, wa, ra;
  logic [12:0] ba;
  logic [63:0] w, q, f_d;
  logic        f_we;
  logic        g_run, g_full;
  logic [1:0]  g_v;
  logic [2:0]  g_n;
  (* ramstyle = "M10K, no_rw_check" *) logic [63:0] fifo [16];

  logic [63:0] rq;
  assign rq = {off ? 8'h00 : 8'hD5, seq, 3'd0, filled, 1'b0, slot, wr, !wr,
               2'd0, n - 4'd1, lba};

  logic acc, w_load, w_shift, b_last, d_last;
  assign acc     = (dk_rd || dk_we) && !dk_busy;
  assign b_last  = ra == (hdr ? 5'd3 : 5'd17);          // w holds the burst's last word
  assign d_last  = ba[12:9] == n;                       // the buffer side is through
  assign w_load  = st == D_PUT1 || st == D_LOAD || (st == D_PUT && acc) ||
                   (st == D_STORE && ba[2:0] == 3'd7);
  assign w_shift = g_v[1] || st == D_STORE;

  assign dk_we    = st == D_PUT;
  assign dk_rd    = st == D_RD;
  assign dk_act   = st == D_PUT || st == D_RD || st == D_RDW;
  assign dk_addr  = hdr ? {9'd0, own && st != D_PUT} : {1'b1, bi, 4'd0};
  assign dk_burst = !hdr ? 8'd16 : st == D_PUT ? 8'd2 : 8'd1;
  assign dk_din   = w;
  assign x_addr   = ba[11:0];
  assign x_we     = st == D_STORE;
  assign x_d      = w[7:0];

  // Two loads put word 0 in w; a header burst is 0, then rq.
  always_ff @(posedge clk) begin
    f_d <= g_full ? w : dk_dout;
    if (f_we) fifo[wa[3:0]] <= f_d;
    if (w_load) begin
      q <= fifo[ra[3:0]];
      w <= !(hdr && (st == D_PUT1 || st == D_PUT)) ? q : ra[0] ? 64'd0 : rq;
    end else if (w_shift) w <= {x_q, w[63:8]};
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      st     <= D_IDLE;
      done   <= 1'b0;
      again  <= 1'b0;
      bad    <= 1'b0;
      on     <= 1'b0;
      off    <= 1'b0;
      g_run  <= 1'b0;
      g_v    <= 2'b00;
      g_full <= 1'b0;
      f_we   <= 1'b0;
    end else begin
      done   <= 1'b0;
      again  <= 1'b0;
      g_v    <= {g_v[0], g_run};
      g_full <= g_v[1] && g_n == 3'd7;
      if (g_v[1]) g_n <= g_n + 3'd1;
      f_we <= g_full || dk_dout_ready;
      if (f_we) wa <= wa + 5'd1;
      if (w_load) ra <= ra + 5'd1;
      eq <= w == rq;
      e5 <= w == {8'hE5, rq[55:0]};
      if (words) {on, off} <= 2'b00;

      unique case (st)
        D_IDLE: begin
          ba  <= 13'd0;
          bi  <= 5'd0;
          wa  <= 5'd0;
          ra  <= 5'd0;
          g_n <= 3'd0;
          own <= pre;
          hdr <= !(pre && wr && on);
          if (pre && !done) begin
            seq    <= seq + 8'd1;
            bad    <= 1'b0;
            filled <= wr && on;
            g_run  <= wr && on;
            st     <= wr && on ? D_GET : D_PUT1;
          end else if (post && !done && !again) begin
            st <= D_RD;
          end
        end

        // 128 bytes of the buffer, then their burst
        D_GET: begin
          if (g_run) begin
            ba <= ba + 13'd1;
            if (ba[6:0] == 7'd127) g_run <= 1'b0;
          end
          if (wa[4]) st <= D_PUT1;
        end
        D_PUT1: if (ra[0]) st <= D_PUT;
        D_PUT: if (acc && b_last) begin
          wa <= 5'd0;
          ra <= 5'd0;
          bi <= bi + 5'd1;
          if (hdr) st <= D_RD;
          else if (d_last) begin
            hdr <= 1'b1;
            st  <= D_PUT1;
          end else begin
            g_run <= 1'b1;
            st    <= D_GET;
          end
        end

        D_RD:  if (acc) st <= D_RDW;
        D_RDW: if (f_we && (hdr || wa == 5'd15)) st <= D_LOAD;
        D_LOAD: if (ra[0]) st <= hdr ? D_CMP : D_STORE;

        // 16 words to the buffer
        D_STORE: begin
          ba <= ba + 13'd1;
          if (ba[6:0] == 7'd127) begin
            wa <= 5'd0;
            ra <= 5'd0;
            bi <= bi + 5'd1;
            st <= D_RD;
            if (ba[12:7] == {n - 4'd1, 2'b11}) begin
              done <= 1'b1;
              st   <= D_IDLE;
            end
          end
        end

        D_CMP: st <= D_CHK;
        D_CHK: begin
          wa <= 5'd0;
          ra <= 5'd0;
          if (own) begin
            if (eq) done <= 1'b1;
            st <= eq ? D_IDLE : D_RD;
          end else begin
            hdr   <= 1'b0;
            on    <= eq || e5;
            off   <= !eq && !e5;
            again <= !eq && !e5;
            bad   <= e5;
            done  <= (eq && wr) || e5;
            st    <= eq && !wr ? D_RD : D_IDLE;
          end
        end
        default: st <= D_IDLE;
      endcase
    end
  end

endmodule

`default_nettype wire
