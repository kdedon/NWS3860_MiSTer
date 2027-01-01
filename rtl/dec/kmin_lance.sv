// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/kmin/kmin_lance.sv, differs from 181dfb2 (MANIFEST).
// Am7990 LANCE at frame level: registers, initialisation block, descriptor
// rings and buffers through a DMA port, frames on byte streams.
//
// Registers: RAP selects CSR0-3 for RDP. CSR0: INIT reads the 12-word
// initialisation block at CSR2:CSR1 and then sets IDON; STRT sets TXON and
// RXON (unless DTX/DRX in the mode word), after the initialisation when
// written with INIT or before IDON; INIT and STRT read 1 until STOP, and
// INIT written while it is 1 does nothing (software writes back what it
// read); STOP resets CSR0 to STOP alone; TDMD polls the
// transmit ring now (it is also polled every POLL_CLKS, when TXON comes on
// and after each frame); BABL CERR MISS MERR RINT TINT IDON are cleared by
// writing 1; ERR and INTR are their summaries. irq = INEA and INTR. CSR1-2
// store, CSR3 bits 2:0 (BSWP is not acted on: the KN02-BA leaves it 0).
//
// DMA: one access at a time, dma_req and payload held until dma_ack, and
// dma_req low for at least one clock between accesses. Descriptors and the
// initialisation block are 16-bit words (dma_buf 0); buffer data moves a
// byte at a time (dma_buf 1, the byte in bits 7:0) with dma_bstart the
// start of the buffer it belongs to. dma_err with dma_ack is a failed
// access: MERR, transmitter and receiver off.
//
// Transmit: an owned descriptor's buffer goes out on tx_* (a frame without
// FCS) or, in loopback (LOOP), into the receive frame buffer. Buffers chain
// until ENP; each descriptor is handed back (OWN cleared) after its buffer.
// A chain that runs into a descriptor not owned cuts the frame and turns
// the transmitter off, with BUFF and UFLO in the last descriptor's TMD3, ERR
// and TINT. A frame cut by that, STOP, a memory error or reset is dropped
// (tx_abort); in loopback it ends there, without FCS. BABL when a frame
// passes 1518 bytes; it is still sent whole. Internal loopback with COLL fails the frame with a
// retry error (TMD3 RTRY), as the chip does after 16 collisions.
//
// Receive: a 2 KB frame buffer takes a whole frame from rx_* (bytes, last
// ends it; rx_ready low while it is busy) or from the loopback; the FCS is
// appended, except in loopback with DTCR, where the frame's own last four
// bytes are checked. Frames for PADR, broadcast, a multicast address set in
// LADRF, or anything with PROM, go into the receive ring (chained over
// descriptors as needed), with the message byte count (FCS included) in the
// last descriptor's RMD3; others are dropped. No owned descriptor: MISS and
// the frame is dropped; the chain runs out: BUFF in the last descriptor.
// While receiving is off (RXON 0, loopback, STOP) rx_* frames are taken and
// dropped; STOP also drops the frame being received or not yet stored. reset_n low resets the chip.
`default_nettype none

module kmin_lance #(
  parameter int POLL_CLKS = 160000     // 1.6 ms at 100 MHz
) (
  input  logic        clk,
  input  logic        reset_n,

  input  logic        sel,
  input  logic        we,
  input  logic        rap_sel,        // 1 = RAP, 0 = RDP
  input  logic [15:0] wd,
  output logic [15:0] rd,
  output logic        irq,

  output logic        dma_req,
  output logic        dma_we,
  output logic        dma_buf,
  output logic [23:0] dma_addr,
  output logic [23:0] dma_bstart,
  output logic [15:0] dma_wdata,
  input  logic        dma_ack,
  input  logic        dma_err,
  input  logic [15:0] dma_rdata,

  output logic        tx_valid,
  output logic [7:0]  tx_data,
  output logic        tx_last,
  input  logic        tx_ready,
  output logic        tx_abort,
  input  logic        rx_valid,
  input  logic [7:0]  rx_data,
  input  logic        rx_last,
  output logic        rx_ready
);

  localparam int PW = $clog2(POLL_CLKS);

  // mode word bits
  localparam int M_PROM = 15, M_INTL = 6, M_COLL = 4, M_DTCR = 3, M_LOOP = 2, M_DTX = 1, M_DRX = 0;

  // CRC register after a frame and its FCS
  localparam logic [31:0] CRC_RESIDUE = 32'hDEBB20E3;

  function automatic logic [31:0] crc8(input logic [31:0] c, input logic [7:0] b);
    logic [31:0] x;
    x = c ^ {24'd0, b};
    for (int i = 0; i < 8; i++) x = x[0] ? (x >> 1) ^ 32'hEDB88320 : x >> 1;
    return x;
  endfunction

  // ================================================================ CSRs
  // Justification: (reg-a) RAP, CSR0 bits, CSR1-3, a start held over an
  // initialisation.
  logic [1:0]  rap;
  logic [15:0] csr1, csr2;
  logic [2:0]  csr3;
  logic        inea, idon, tint, rint, merr, miss, cerr, babl;
  logic        txon, rxon, stop, strt, init, tdmd, strt_pend;
  logic        init_req;       // initialisation asked for and not done

  // engine events, one clock each
  logic        ev_idon, ev_tint, ev_rint, ev_miss, ev_merr, ev_txoff, ev_tdmd, ev_babl;
  logic [15:0] mode;

  logic wr0, intr_s, err_s;
  assign wr0    = sel && we && !rap_sel && rap == 2'd0;
  assign err_s  = babl || cerr || miss || merr;
  assign intr_s = babl || miss || merr || rint || tint || idon;

  always_ff @(posedge clk) begin
    if (!reset_n) begin
      rap  <= 2'd0;
      csr3 <= 3'd0;
      {inea, idon, tint, rint, merr, miss, cerr, babl} <= '0;
      {txon, rxon, strt, init, init_req, tdmd, strt_pend} <= '0;
      stop <= 1'b1;
    end else if (wr0 && wd[2]) begin
      {inea, idon, tint, rint, merr, miss, cerr, babl} <= '0;
      {txon, rxon, strt, init, init_req, tdmd, strt_pend} <= '0;
      stop <= 1'b1;
    end else begin
      if (sel && we && rap_sel) rap <= wd[1:0];
      if (sel && we && !rap_sel && rap == 2'd3) csr3 <= wd[2:0];
      if (wr0) begin
        if (wd[14]) babl <= 1'b0;
        if (wd[13]) cerr <= 1'b0;
        if (wd[12]) miss <= 1'b0;
        if (wd[11]) merr <= 1'b0;
        if (wd[10]) rint <= 1'b0;
        if (wd[9])  tint <= 1'b0;
        if (wd[8])  idon <= 1'b0;
        inea <= wd[6];
        if (wd[3]) tdmd <= 1'b1;
        if (wd[0] && !init) begin
          init     <= 1'b1;
          init_req <= 1'b1;
          stop     <= 1'b0;
          if (wd[1]) strt_pend <= 1'b1;
        end else if (wd[1] && init_req) strt_pend <= 1'b1;
        else if (wd[1]) begin
          strt <= 1'b1;
          stop <= 1'b0;
          txon <= !mode[M_DTX];
          rxon <= !mode[M_DRX];
        end
      end
      // the engine's events win over a write on the same clock
      if (ev_idon) begin
        idon     <= 1'b1;
        init_req <= 1'b0;
        if (strt_pend || (wr0 && wd[1])) begin
          strt      <= 1'b1;
          strt_pend <= 1'b0;
          txon      <= !mode[M_DTX];
          rxon      <= !mode[M_DRX];
        end
      end
      if (ev_tint)  tint <= 1'b1;
      if (ev_babl)  babl <= 1'b1;
      if (ev_rint)  rint <= 1'b1;
      if (ev_miss)  miss <= 1'b1;
      if (ev_tdmd)  tdmd <= 1'b0;
      if (ev_txoff) txon <= 1'b0;
      if (ev_merr) begin
        merr <= 1'b1;
        txon <= 1'b0;
        rxon <= 1'b0;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (sel && we && !rap_sel && rap == 2'd1) csr1 <= wd;
    if (sel && we && !rap_sel && rap == 2'd2) csr2 <= wd;
  end

  always_comb begin
    if (rap_sel) rd = {14'd0, rap};
    else begin
      unique case (rap)
        2'd0:    rd = {err_s, babl, cerr, miss, merr, rint, tint, idon, intr_s, inea,
                       rxon, txon, tdmd, stop, strt, init};
        2'd1:    rd = csr1;
        2'd2:    rd = csr2;
        default: rd = {13'd0, csr3};
      endcase
    end
  end

  assign irq = inea && intr_s;

  // ================================================================ receive frame buffer
  // Writer: a frame from rx_* or the loopback, then its FCS, then full
  // until the engine releases it.
  typedef enum logic [1:0] {W_EMPTY, W_DATA, W_FCS, W_FULL} w_e;

  // Justification: (reg-a) writer state, source, position (the length
  // once full), CRC, the FCS being appended, a network frame being dropped.
  w_e          wst;
  logic        w_net, skip_net;
  logic [10:0] wptr;
  logic [31:0] wcrc, fcs;
  logic [1:0]  fk;

  logic        lb_valid, lb_last, lb_abort, lb_ready, rb_release, net_take;
  logic [7:0]  lb_data;
  logic        w_en, w_start, w_end, w_net_byte, w_drop;
  logic [7:0]  w_data;

  assign net_take = rxon && !mode[M_LOOP] && !stop;

  always_comb begin
    lb_ready   = wst == W_EMPTY || (wst == W_DATA && !w_net);
    rx_ready   = skip_net || !net_take || (wst == W_EMPTY && !lb_valid) || (wst == W_DATA && w_net);
    w_en       = 1'b0;
    w_start    = 1'b0;
    w_end      = 1'b0;
    w_net_byte = 1'b0;
    w_data     = lb_data;
    unique case (wst)
      W_EMPTY: begin
        if (lb_valid) begin
          w_en = 1'b1; w_start = 1'b1; w_end = lb_last;
        end else if (rx_valid && net_take && !skip_net) begin
          w_en = 1'b1; w_start = 1'b1; w_end = rx_last; w_data = rx_data; w_net_byte = 1'b1;
        end
      end
      W_DATA: begin
        if (w_net) begin
          w_en = rx_valid; w_end = rx_valid && rx_last; w_data = rx_data; w_net_byte = rx_valid;
        end else begin
          w_en = lb_valid; w_end = lb_valid && lb_last;
        end
      end
      W_FCS: begin
        w_en = 1'b1; w_data = fcs[8 * fk +: 8];
      end
      default: ;
    endcase
  end

  // network bytes nobody takes
  assign w_drop = rx_valid && rx_ready && !w_net_byte;

  // FCS appended to frames from the network, and in loopback unless DTCR
  logic [31:0] wcrc_n;
  logic        w_append;
  assign wcrc_n   = crc8(w_start ? 32'hFFFFFFFF : wcrc, w_data);
  assign w_append = ((w_start ? !lb_valid : w_net) || !mode[M_DTCR]) && !lb_abort;

  always_ff @(posedge clk) begin
    if (!reset_n) begin
      wst      <= W_EMPTY;
      w_net    <= 1'b0;
      skip_net <= 1'b0;
      wptr     <= 11'd0;
      fk       <= 2'd0;
    end else if (wr0 && wd[2]) begin
      // the rest of a network frame under way is dropped
      wst      <= W_EMPTY;
      skip_net <= (skip_net || w_net_byte || (wst == W_DATA && w_net)) && !(rx_valid && rx_ready && rx_last);
    end else begin
      if (w_drop) skip_net <= !rx_last;
      unique case (wst)
        W_EMPTY: if (w_en) begin
          w_net <= !lb_valid;
          wptr  <= 11'd1;
          fk    <= 2'd0;
          wst   <= !w_end ? W_DATA : w_append ? W_FCS : W_FULL;
        end
        W_DATA: if (w_en) begin
          if (wptr != 11'h7FF) wptr <= wptr + 11'd1;
          if (w_end) wst <= w_append ? W_FCS : W_FULL;
        end
        W_FCS: begin
          if (wptr != 11'h7FF) wptr <= wptr + 11'd1;
          fk <= fk + 2'd1;
          if (fk == 2'd3) wst <= W_FULL;
        end
        default: if (rb_release) wst <= W_EMPTY;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (w_en) wcrc <= wcrc_n;
    if (w_end) fcs <= ~wcrc_n;
  end

  // Justification: (reg-a) the frame buffer and its registered read.
  (* ramstyle = "M10K" *) logic [7:0] rbuf [2048];
  logic [10:0] rpos, w_addr, rlen;
  logic [7:0]  rb_q;
  logic        crc_ok;
  assign w_addr = wst == W_EMPTY ? 11'd0 : wptr;
  assign rlen   = wptr;
  assign crc_ok = wcrc == CRC_RESIDUE;

  always_ff @(posedge clk) begin
    if (w_en) rbuf[w_addr] <= w_data;
    rb_q <= rbuf[rpos];
  end

  // ================================================================ engine
  typedef enum logic [4:0] {
    E_IDLE, E_INIT,
    E_TX1, E_TX0, E_TX2, E_TXB, E_TXO, E_TXN, E_TXW1, E_TXW3, E_TXEND, E_TXABT,
    E_RXA, E_RXD, E_RX1, E_RX0, E_RX2, E_RXB, E_RXN, E_RXW3, E_RXW1, E_RXEND
  } e_e;

  // Justification: (reg-a) engine state and the DMA phase (0 issue, 1 wait
  // for the ack); the initialisation block; ring positions; the descriptor
  // in hand and the next one; byte counts; the frame's state; the byte on
  // its way out; the destination address and its hash; the poll timer.
  e_e          est;
  logic        ph;
  logic [47:0] padr;
  logic [63:0] ladrf;
  logic [23:3] rdra, tdra;
  logic [2:0]  rlog, tlog;
  logic [6:0]  rxp, txp;
  logic [3:0]  idx;
  logic [15:0] d1, nd1, dma_wd;
  logic [23:0] bufa;
  logic [12:0] bcnt, cnt;
  logic        first, tx_open, chain, rx_err_buf, coll, tx_berr;
  logic [10:0] tlen;
  logic [7:0]  obyte;
  logic        olast;
  logic [47:0] dst;
  logic [31:0] hcrc;
  logic [2:0]  ak;
  logic [PW-1:0] poll;
  logic        tx_kick, txon_q;

  logic [6:0]  rmask, tmask, nxp;
  logic [23:0] iadr, rdesc, tdesc, ndesc, tndesc;
  logic [6:0]  ntxp;
  logic        loop, poll_due, ev_any, dst_match;
  logic [10:0] blen;

  assign rmask = 7'((8'd1 << rlog) - 8'd1);
  assign tmask = 7'((8'd1 << tlog) - 8'd1);
  assign nxp   = (rxp + 7'd1) & rmask;
  assign iadr  = {csr2[7:0], csr1[15:1], 1'b0};
  assign rdesc = {rdra, 3'b000} + {14'd0, rxp, 3'b000};
  assign tdesc = {tdra, 3'b000} + {14'd0, txp, 3'b000};
  assign ndesc = {rdra, 3'b000} + {14'd0, nxp, 3'b000};
  assign ntxp  = (txp + 7'd1) & tmask;
  assign tndesc = {tdra, 3'b000} + {14'd0, ntxp, 3'b000};
  assign loop  = mode[M_LOOP];

  assign poll_due = poll == PW'(POLL_CLKS - 1);
  assign ev_any   = ev_idon || ev_tint || ev_rint || ev_miss || ev_merr || ev_txoff || ev_tdmd;

  // the receive filter, once the destination address is in (first byte in
  // 47:40, as padr)
  assign dst_match = mode[M_PROM] || dst == padr ||
                     (dst[40] && (dst == 48'hFFFFFFFFFFFF || ladrf[hcrc[31:26]]));

  // bytes of the frame from rpos on
  assign blen = rlen - rpos;

  always_ff @(posedge clk) begin
    {ev_idon, ev_tint, ev_rint, ev_miss, ev_merr, ev_txoff, ev_tdmd, ev_babl} <= '0;
    rb_release <= 1'b0;
    if (!reset_n) begin
      est     <= E_IDLE;
      ph      <= 1'b0;
      dma_req <= 1'b0;
      tx_open <= 1'b0;
      chain   <= 1'b0;
      coll    <= 1'b0;
      tx_berr <= 1'b0;
      tx_kick <= 1'b0;
      txon_q  <= 1'b0;
      poll    <= '0;
      mode    <= 16'd0;
      rxp     <= 7'd0;
      txp     <= 7'd0;
    end else begin
      txon_q <= txon;
      poll   <= (txon && !poll_due) ? poll + PW'(1) : '0;
      if (poll_due || (txon && !txon_q)) tx_kick <= 1'b1;

      if (dma_req && dma_ack) begin
        dma_req <= 1'b0;
        ph      <= 1'b0;
      end

      if (est != E_IDLE && est != E_TXABT && stop && !dma_req) begin
        // STOP: drop what is under way at an access boundary
        est   <= tx_open ? E_TXABT : E_IDLE;
        chain   <= 1'b0;
        coll    <= 1'b0;
        tx_berr <= 1'b0;
        if (wst == W_FULL) rb_release <= 1'b1;
      end else if (dma_req && dma_ack && dma_err) begin
        ev_merr <= 1'b1;
        est     <= tx_open ? E_TXABT : E_IDLE;
        chain   <= 1'b0;
        coll    <= 1'b0;
        tx_berr <= 1'b0;
        if (wst == W_FULL) rb_release <= 1'b1;
      end else begin
        unique case (est)
          E_IDLE: if (!ev_any && !stop) begin
            if (init_req) begin
              est <= E_INIT;
              idx <= 4'd0;
            end else if (wst == W_FULL) begin
              if (rxon && rlen > 11'd6) begin
                est  <= E_RXA;
                rpos <= 11'd0;
                ak   <= 3'd0;
                hcrc <= 32'hFFFFFFFF;
              end else rb_release <= 1'b1;
            end else if (txon && (tdmd || tx_kick) && !(loop && wst != W_EMPTY)) begin
              est     <= E_TX1;
              tlen    <= 11'd0;
              ev_tdmd <= tdmd;
              tx_kick <= 1'b0;
            end
          end

          // ---------------------------------------------- initialisation
          E_INIT: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b0; dma_buf <= 1'b0;
            dma_addr <= iadr + {19'd0, idx, 1'b0};
          end else if (dma_ack) begin
            unique case (idx)
              4'd0:  mode         <= dma_rdata;
              4'd1:  padr[47:32]  <= {dma_rdata[7:0], dma_rdata[15:8]};
              4'd2:  padr[31:16]  <= {dma_rdata[7:0], dma_rdata[15:8]};
              4'd3:  padr[15:0]   <= {dma_rdata[7:0], dma_rdata[15:8]};
              4'd4:  ladrf[15:0]  <= dma_rdata;
              4'd5:  ladrf[31:16] <= dma_rdata;
              4'd6:  ladrf[47:32] <= dma_rdata;
              4'd7:  ladrf[63:48] <= dma_rdata;
              4'd8:  rdra[15:3]   <= dma_rdata[15:3];
              4'd9:  begin rdra[23:16] <= dma_rdata[7:0]; rlog <= dma_rdata[15:13]; end
              4'd10: tdra[15:3]   <= dma_rdata[15:3];
              default: begin tdra[23:16] <= dma_rdata[7:0]; tlog <= dma_rdata[15:13]; end
            endcase
            idx <= idx + 4'd1;
            if (idx == 4'd11) begin
              ev_idon <= 1'b1;
              rxp     <= 7'd0;
              txp     <= 7'd0;
              est     <= E_IDLE;
            end
          end

          // ---------------------------------------------- transmit
          E_TX1: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b0; dma_buf <= 1'b0;
            dma_addr <= tdesc + 24'd2;
          end else if (dma_ack) begin
            d1 <= dma_rdata;
            est <= dma_rdata[15] ? E_TX0 : E_IDLE;
          end
          E_TX0: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b0; dma_buf <= 1'b0; dma_addr <= tdesc;
          end else if (dma_ack) begin
            bufa <= {d1[7:0], dma_rdata};
            est  <= E_TX2;
          end
          E_TX2: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_addr <= tdesc + 24'd4;
          end else if (dma_ack) begin
            bcnt <= 13'h1000 - {1'b0, dma_rdata[11:0]};
            cnt  <= 13'd0;
            coll <= loop && mode[M_INTL] && mode[M_COLL];
            est  <= (loop && mode[M_INTL] && mode[M_COLL]) ? E_TXW1 : E_TXB;
          end
          E_TXB: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b0; dma_buf <= 1'b1;
            dma_addr   <= bufa + {11'd0, cnt};
            dma_bstart <= bufa;
          end else if (dma_ack) begin
            obyte <= dma_rdata[7:0];
            olast <= d1[8] && cnt == bcnt - 13'd1;
            est   <= E_TXO;
          end
          E_TXO: if (loop ? lb_ready : tx_ready) begin
            cnt     <= cnt + 13'd1;
            tx_open <= !olast;
            if (tlen != 11'h7FF) tlen <= tlen + 11'd1;
            if (tlen == 11'd1518) ev_babl <= 1'b1;
            est     <= cnt != bcnt - 13'd1 ? E_TXB : d1[8] ? E_TXW1 : E_TXN;
          end
          // the next descriptor of the chain, before this one is handed back
          E_TXN: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b0; dma_buf <= 1'b0;
            dma_addr <= tndesc + 24'd2;
          end else if (dma_ack) begin
            nd1     <= dma_rdata;
            tx_berr <= !dma_rdata[15];
            est     <= dma_rdata[15] ? E_TXW1 : E_TXW3;
          end
          E_TXW1: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b1; dma_buf <= 1'b0;
            dma_addr <= tdesc + 24'd2;
            dma_wd   <= {1'b0, coll || tx_berr, d1[13:0]};
          end else if (dma_ack) begin
            if (coll) est <= E_TXW3;
            else if (tx_berr) begin
              // underflow: transmitter off, the ring stays here
              ev_tint  <= 1'b1;
              ev_txoff <= 1'b1;
              tx_berr  <= 1'b0;
              est      <= tx_open ? E_TXABT : E_IDLE;
            end else if (d1[8]) est <= E_TXEND;
            else begin
              txp <= ntxp;
              d1  <= nd1;
              est <= E_TX0;
            end
          end
          // RTRY after TMD1; BUFF and UFLO before it
          E_TXW3: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b1; dma_buf <= 1'b0;
            dma_addr <= tdesc + 24'd6;
            dma_wd   <= tx_berr ? 16'hC000 : 16'h0400;
          end else if (dma_ack) est <= tx_berr ? E_TXW1 : E_TXEND;
          E_TXEND: begin
            ev_tint <= 1'b1;
            chain   <= 1'b0;
            coll    <= 1'b0;
            txp     <= (txp + 7'd1) & tmask;
            tx_kick <= 1'b1;
            est     <= E_IDLE;
          end
          E_TXABT: if (!loop || lb_ready) begin
            tx_open <= 1'b0;
            est     <= E_IDLE;
          end

          // ---------------------------------------------- receive
          E_RXA: begin
            // the destination address from the frame buffer, read a clock late
            rpos <= rpos + 11'd1;
            ak   <= ak + 3'd1;
            if (ak != 3'd0) begin
              dst  <= {dst[39:0], rb_q};
              hcrc <= crc8(hcrc, rb_q);
            end
            if (ak == 3'd6) est <= E_RXD;
          end
          E_RXD: begin
            rpos       <= 11'd0;
            first      <= 1'b1;
            rx_err_buf <= 1'b0;
            if (dst_match) est <= E_RX1;
            else begin
              rb_release <= 1'b1;
              est        <= E_IDLE;
            end
          end
          E_RX1: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b0; dma_buf <= 1'b0;
            dma_addr <= rdesc + 24'd2;
          end else if (dma_ack) begin
            d1 <= dma_rdata;
            if (dma_rdata[15]) est <= E_RX0;
            else begin
              ev_miss    <= 1'b1;
              rb_release <= 1'b1;
              est        <= E_IDLE;
            end
          end
          E_RX0: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b0; dma_buf <= 1'b0;
            dma_addr <= rdesc;
          end else if (dma_ack) begin
            bufa <= {d1[7:0], dma_rdata};
            est  <= E_RX2;
          end
          E_RX2: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_addr <= rdesc + 24'd4;
          end else if (dma_ack) begin
            bcnt <= 13'h1000 - {1'b0, dma_rdata[11:0]};
            cnt  <= 13'd0;
            est  <= E_RXB;
          end
          E_RXB: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b1; dma_buf <= 1'b1;
            dma_addr   <= bufa + {11'd0, cnt};
            dma_bstart <= bufa;
          end else if (dma_ack) begin
            rpos <= rpos + 11'd1;
            cnt  <= cnt + 13'd1;
            if (blen == 11'd1) est <= E_RXW3;
            else if (cnt == bcnt - 13'd1) est <= E_RXN;
          end
          E_RXN: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b0; dma_buf <= 1'b0;
            dma_addr <= ndesc + 24'd2;
          end else if (dma_ack) begin
            nd1 <= dma_rdata;
            if (dma_rdata[15]) chain <= 1'b1;
            else rx_err_buf <= 1'b1;
            est <= E_RXW1;
          end
          E_RXW3: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b1; dma_buf <= 1'b0;
            dma_addr <= rdesc + 24'd6;
            dma_wd   <= {5'd0, rlen};
          end else if (dma_ack) est <= E_RXW1;
          E_RXW1: if (!ph) begin
            ph <= 1'b1; dma_req <= 1'b1; dma_we <= 1'b1; dma_buf <= 1'b0;
            dma_addr <= rdesc + 24'd2;
            // OWN 0, ERR, CRC, BUFF, STP, ENP, high address
            dma_wd   <= {1'b0, rx_err_buf || (!chain && !crc_ok), 2'b00,
                         !chain && !rx_err_buf && !crc_ok, rx_err_buf, first,
                         !chain && !rx_err_buf, d1[7:0]};
          end else if (dma_ack) begin
            if (chain) begin
              chain <= 1'b0;
              first <= 1'b0;
              rxp   <= nxp;
              d1    <= nd1;
              est   <= E_RX0;
            end else est <= E_RXEND;
          end
          E_RXEND: begin
            ev_rint    <= 1'b1;
            rxp        <= nxp;
            rb_release <= 1'b1;
            est        <= E_IDLE;
          end
          default: est <= E_IDLE;
        endcase
      end
    end
  end

  assign dma_wdata = est == E_RXB ? {8'd0, rb_q} : dma_wd;

  // nothing is offered on a STOP clock: the engine drops the byte
  assign lb_valid = loop && ((est == E_TXO && !stop) || est == E_TXABT);
  assign lb_data  = est == E_TXO ? obyte : 8'd0;
  assign lb_last  = est == E_TXABT || olast;
  assign lb_abort = lb_valid && est == E_TXABT;
  assign tx_valid = !loop && est == E_TXO && !stop;
  assign tx_data  = obyte;
  assign tx_last  = olast;
  assign tx_abort = !reset_n || est == E_TXABT;

  logic unused;
  assign unused = ^d1[15:14];

endmodule
