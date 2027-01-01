// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// N82077AA floppy controller with one 3.5 inch drive on a mounted image.
//
//   2 DOR   4 R MSR, W DSR   5 FIFO   7 R disk change, W CCR
//   0, 1 status A, B   3 tape   dma = 1: the DMA port, any address
//
// Commands: SPECIFY, SENSE DRIVE, SENSE INTERRUPT, RECALIBRATE, SEEK, READ,
// WRITE, READ ID, FORMAT, VERSION, CONFIGURE, PERPENDICULAR, LOCK. Others
// answer 80.
//
// Data goes only through the DMA port. The processor serves each request
// in a level 7 interrupt handler, so drq drops with every byte and returns
// no sooner than BYTE_US later. Without a terminal count a transfer ends at
// the last sector given and reports "end of cylinder" (40, 80), which the
// drivers expect.
//
// RQM stays 0 until RES_US after the last byte: the handler polls it for
// more data.
//
// The image is 1.44 MB (18 sectors, 500 kbit/s) or 720 KB (9 sectors,
// 250 kbit/s); another data rate finds no address mark. Image state and
// image accesses survive rst_n. A new image (or none) drops an access not
// yet acknowledged, so that Main cannot serve it from the new one; its
// command ends with no data (40, 04).
`default_nettype none

module news_fdc #(
  parameter int CLK_MHZ = 100,
  parameter int BYTE_US = 14,
  parameter int RES_US  = 64,
  parameter int STEP_US = 1000,
  parameter int POLL_US = 1000     // reset to the first drive poll's interrupt
) (
  input  logic        clk,
  input  logic        por_n,
  input  logic        rst_n,

  input  logic        sel,
  input  logic        we,
  input  logic        dma,
  input  logic [2:0]  addr,
  input  logic [7:0]  wd,
  output logic [7:0]  rd,
  output logic        ack,
  output logic        irq,
  output logic        drq,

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

  typedef enum logic [3:0] {
    S_CMD, S_RUN, S_SEEK, S_FIND, S_FETCH, S_READ, S_WRITE, S_STORE, S_NEXT,
    S_FID, S_FILL, S_END, S_RES
  } state_e;
  typedef enum logic [1:0] {D_IDLE, D_REQ, D_ACT} sd_e;

  // ------------------------------------------------------------ image state
  // Justification: (reg-a) valid only with the mount pulse, so kept here.
  logic present, wprot, hd;
  logic changed;                   // a new disk since the last head movement
  logic stepped;
  always_ff @(posedge clk) begin
    if (!por_n) begin
      present <= 1'b0;
      wprot   <= 1'b0;
      hd      <= 1'b0;
      changed <= 1'b1;
    end else if (img_mounted) begin
      present <= img_size[40:9] != 32'd0;
      wprot   <= img_readonly;
      hd      <= img_size[40:9] > 32'd1440;
      changed <= 1'b1;
    end else if (stepped && present) changed <= 1'b0;
  end

  // ------------------------------------------------------------ registers
  state_e      st;
  sd_e         sdst;
  logic        go, wr, rd_fifo, wr_fifo, dack, done, fdc_rst;
  logic        us, tz, t_load;
  logic [7:0]  dor;
  logic [1:0]  rate, tdr;
  logic [3:0]  n_cmd, n_res;       // bytes so far
  logic [7:0]  op, c, h, r, n, eot;
  logic        rate_ok;
  logic [1:0]  drv;
  logic        head;
  logic [7:0]  pcn;
  logic        poll_pend, seek_pend, seek_bad, seeking;
  logic [7:0]  st0, st1, st2;
  logic [9:0]  cnt;                // byte in the sector, or ID byte
  logic        sd_w, fmt, sd_idle, sd_start, lost;
  logic [7:0]  msr, fill, buf_q;
  logic [3:0]  need;
  logic [7:0]  spt;
  logic        known, sd_fill;

  assign go      = sel && !ack && !done;
  assign wr      = go && we && !dma;
  assign dack    = go && dma && drq;
  assign wr_fifo = wr && addr == 3'd5;
  assign rd_fifo = go && !we && !dma && addr == 3'd5;
  assign fdc_rst = !rst_n || !dor[2] || (wr && addr == 3'd4 && wd[7]);

  assign spt    = hd ? 8'd18 : 8'd9;
  assign rate_ok = present && drv == 2'd0 && rate == (hd ? 2'd0 : 2'd2);

  always_comb begin
    msr = 8'h00;
    unique case (st)
      S_CMD:   msr = {3'b100, n_cmd != 4'd0, 4'd0};
      S_RES:   msr = 8'hD0;
      default: msr = 8'h10;
    endcase
    if (seeking) msr[0] = 1'b1;
  end

  always_ff @(posedge clk) begin
    ack  <= rst_n && go;
    done <= rst_n && sel && (ack || done);
    if (go) begin
      if (dma) rd <= buf_q;
      else begin
        unique case (addr)
          3'd0:    rd <= {irq, 2'b10, pcn != 8'd0, head, 1'b1, !wprot, 1'b0};
          3'd1:    rd <= 8'hC0;
          3'd2:    rd <= dor;
          3'd3:    rd <= {6'd0, tdr};
          3'd4:    rd <= msr;
          3'd5:    rd <= st0;
          3'd7:    rd <= {changed || !present, 7'd0};
          default: rd <= 8'h00;
        endcase
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      dor  <= 8'h00;
      rate <= 2'd2;
      tdr  <= 2'd0;
    end else if (wr) begin
      if (addr == 3'd2) dor  <= wd;
      if (addr == 3'd3) tdr  <= wd[1:0];
      if (addr == 3'd4 || addr == 3'd7) rate <= wd[1:0];
    end
  end

  // ------------------------------------------------------------ time
  // Justification: (reg-a) one microsecond timer serves every state.
  localparam int PRE_W = $clog2(CLK_MHZ);
  logic [PRE_W-1:0] pre;
  logic [10:0]      tmr, t_val, poll_t;
  assign us = pre == '0;
  assign tz = tmr == 11'd0;
  always_ff @(posedge clk) begin
    pre <= !rst_n || us ? PRE_W'(CLK_MHZ - 1) : pre - 1'b1;
    if (t_load)         tmr <= t_val;
    else if (us && !tz) tmr <= tmr - 11'd1;
  end

  // ------------------------------------------------------------ commands
  always_comb begin
    unique casez (op)
      8'b00000011: need = 4'd3;      // specify
      8'b00000100: need = 4'd2;      // sense drive
      8'b???00101: need = 4'd9;      // write
      8'b???00110: need = 4'd9;      // read
      8'b00000111: need = 4'd2;      // recalibrate
      8'b0?001010: need = 4'd2;      // read ID
      8'b0?001101: need = 4'd6;      // format
      8'b00001111: need = 4'd3;      // seek
      8'b00010010: need = 4'd2;      // perpendicular
      8'b00010011: need = 4'd4;      // configure
      default:     need = 4'd1;
    endcase
  end

  logic is_rw, is_rd, is_id, is_fmt, is_seek;
  assign is_rd    = op[4:0] == 5'h06;
  assign is_rw    = is_rd || op[4:0] == 5'h05;
  assign is_id    = op[4:0] == 5'h0A;
  assign is_fmt   = op[4:0] == 5'h0D;
  assign is_seek  = op == 8'h07 || op == 8'h0F;

  // the ID fields on the disk are the head position, the head and 1..spt
  assign known = c == pcn && pcn < 8'd80 && h == {7'd0, head} && n == 8'd2 && r != 8'd0 && r <= spt;

  // sector = (cylinder * 2 + head) * spt + r - 1
  logic [11:0] trk9;
  logic [12:0] lba;
  assign trk9   = {1'b0, pcn[6:0], head, 3'b000} + {4'd0, pcn[6:0], head};
  assign sd_lba = {19'd0, lba};
  always_ff @(posedge clk) if (sd_idle) lba <= (hd ? {trk9, 1'b0} : {1'b0, trk9}) + {5'd0, r} - 13'd1;

  assign stepped = st == S_SEEK;

  always_comb begin
    t_load = 1'b0;
    t_val  = 11'(BYTE_US);
    if (dack) t_load = 1'b1;
    if (st == S_RUN) begin
      t_load = 1'b1;
      t_val  = 11'(STEP_US);
      if (is_rw || is_fmt) t_val = 11'd0;
    end
    if ((st == S_READ || st == S_WRITE) && dack && cnt == 10'd511) t_val = 11'(RES_US);
    if (st == S_FID && dack && cnt == 10'd3)                       t_val = 11'(RES_US);
  end

  always_ff @(posedge clk) begin
    if (fdc_rst) begin
      st        <= S_CMD;
      n_cmd     <= 4'd0;
      irq       <= 1'b0;
      drq       <= 1'b0;
      seeking   <= 1'b0;
      seek_pend <= 1'b0;
      poll_pend <= 1'b0;
      poll_t    <= 11'(POLL_US);
      if (!rst_n) pcn <= 8'd0;
    end else begin
      if (dack) drq <= 1'b0;
      if (poll_t != 11'd0 && us) begin
        poll_t <= poll_t - 11'd1;
        if (poll_t == 11'd1) begin
          poll_pend <= 1'b1;
          irq       <= 1'b1;
        end
      end
      if (seeking && tz) begin
        seeking   <= 1'b0;
        seek_pend <= 1'b1;
        irq       <= 1'b1;
      end

      unique case (st)
        S_CMD: if (wr_fifo) begin
          n_cmd <= n_cmd + 4'd1;
          unique case (n_cmd)
            4'd0: op <= wd;
            4'd1: {head, drv} <= wd[2:0];
            4'd2: c   <= wd;
            4'd3: h   <= wd;
            4'd4: r   <= wd;
            4'd5: n   <= wd;
            4'd6: eot <= wd;
            default: ;
          endcase
        end else if (n_cmd != 4'd0 && n_cmd == need) st <= S_RUN;

        S_RUN: begin
          n_cmd <= 4'd0;
          n_res <= 4'd1;
          cnt   <= 10'd0;
          st0   <= {5'd0, head, drv};
          st1   <= 8'h00;
          st2   <= 8'h00;
          st    <= S_RES;
          if (op == 8'h08) begin
            irq       <= 1'b0;
            poll_pend <= 1'b0;
            seek_pend <= 1'b0;
            n_res     <= 4'd2;
            st1       <= pcn;
            if (seek_pend)      st0 <= {1'b0, seek_bad, 1'b1, seek_bad, 2'b00, drv};
            else if (poll_pend) st0 <= 8'hC0;
            else begin
              st0   <= 8'h80;
              n_res <= 4'd1;
            end
          end else if (is_seek) st <= S_SEEK;
          else if (is_rw || is_fmt || is_id) begin
            n_res <= 4'd7;
            st    <= S_FIND;
          end else begin
            unique case (op)
              8'h03, 8'h12, 8'h13: st <= S_CMD;
              8'h04: st0 <= {1'b0, wprot && present, 1'b1, pcn == 8'd0 && drv == 2'd0, 1'b1, head, drv};
              8'h10: st0 <= 8'h90;
              8'h14, 8'h94: st0 <= {3'd0, op[7], 4'd0};
              default: st0 <= 8'h80;
            endcase
          end
        end

        S_SEEK: begin
          seeking  <= 1'b1;
          seek_bad <= op == 8'h07 && drv != 2'd0;
          if (drv == 2'd0) pcn <= op == 8'h07 ? 8'd0 : c;
          st <= S_CMD;
        end

        // look for the sector
        S_FIND: begin
          cnt <= 10'd0;
          if (tz && sd_idle) begin
            fmt <= is_fmt;
            if (is_fmt) fill <= n;
            if (!rate_ok) begin
              st1 <= 8'h01;
              st0[6] <= 1'b1;
              st  <= S_END;
            end else if (is_id) begin
              c  <= pcn;
              h  <= {7'd0, head};
              r  <= 8'd1;
              n  <= 8'd2;
              st <= S_END;
            end else if (!is_rd && wprot) begin
              st1 <= 8'h02;
              st0[6] <= 1'b1;
              st  <= S_END;
            end else if (is_fmt) begin
              eot <= h;
              st  <= S_FID;
            end else if (!known) begin
              st1 <= 8'h04;
              st2 <= c != pcn ? 8'h10 : 8'h00;
              st0[6] <= 1'b1;
              st  <= S_END;
            end else st <= is_rd ? S_FETCH : S_WRITE;
          end
        end

        S_FETCH: if (sd_start) cnt <= 10'd512;
        else if (sd_idle) begin
          cnt <= 10'd0;
          if (lost) begin
            st0[6] <= 1'b1;
            st1    <= 8'h04;
            st     <= S_END;
          end else st <= S_READ;
        end

        S_READ: begin
          if (tz && !drq && !dack) drq <= 1'b1;
          if (dack) begin
            cnt <= cnt + 10'd1;
            if (cnt == 10'd511) st <= S_NEXT;
          end
        end

        S_WRITE: begin
          if (tz && !drq && !dack) drq <= 1'b1;
          if (dack) begin
            cnt <= cnt + 10'd1;
            if (cnt == 10'd511) st <= S_STORE;
          end
        end

        // nothing for a new image: S_NEXT reports it
        S_STORE: if (sd_start || lost) st <= S_NEXT;

        S_NEXT: if (sd_idle) begin
          if (lost) begin
            st0[6] <= 1'b1;
            st1    <= 8'h04;
            st     <= S_END;
          end else if (fmt) begin
            eot <= eot - 8'd1;
            cnt <= 10'd0;
            st  <= eot == 8'd1 ? S_END : S_FID;
          end else if (r == eot) begin
            if (op[7] && !head) begin
              head <= 1'b1;
              h    <= 8'd1;
              r    <= 8'd1;
              st   <= S_FIND;
            end else begin
              st0[6] <= 1'b1;
              st0[2] <= head;
              st1    <= 8'h80;
              c      <= c + 8'd1;
              r      <= 8'd1;
              st     <= S_END;
            end
          end else begin
            r  <= r + 8'd1;
            st <= S_FIND;
          end
        end

        // format: the processor sends C H R N for each sector
        S_FID: begin
          if (tz && !drq && !dack) drq <= 1'b1;
          if (dack) begin
            cnt <= cnt + 10'd1;
            if (cnt[1:0] == 2'd0) c <= wd;
            if (cnt[1:0] == 2'd1) h <= wd;
            if (cnt[1:0] == 2'd2) r <= wd;
            if (cnt[1:0] == 2'd3) begin
              n  <= wd;
              st <= S_FILL;
            end
          end
        end
        S_FILL: st <= known ? S_STORE : S_NEXT;

        S_END: if (tz && sd_idle) begin
          irq <= 1'b1;
          st  <= S_RES;
        end

        S_RES: if (rd_fifo) begin
          irq   <= 1'b0;
          n_res <= n_res - 4'd1;
          {st0, st1, st2, c, h, r} <= {st1, st2, c, h, r, n};
          if (n_res == 4'd1) st <= S_CMD;
        end

        default: st <= S_CMD;
      endcase
    end
  end

  // ------------------------------------------------------------ buffer, image access
  //   sd_rd/sd_wr __/~~~~~~~~~\__________
  //   sd_ack      _________/~~~~~~~~~~\__
  assign sd_idle     = sdst == D_IDLE;
  assign sd_start    = sd_idle && !lost && ((st == S_FETCH && !cnt[9]) || st == S_STORE);
  assign sd_rd       = sdst == D_REQ && !sd_w;
  assign sd_wr       = sdst == D_REQ && sd_w;
  assign sd_blk_cnt  = 6'd0;
  assign sd_buff_din = fmt ? fill : buf_q;
  assign sd_fill     = !sd_idle && !sd_w && sd_ack && sd_buff_wr;

  // Justification: (reg-a) lost: a new image came during this command, or
  // its access was dropped.
  always_ff @(posedge clk) begin
    if (!por_n) begin
      sdst <= D_IDLE;
      sd_w <= 1'b0;
      lost <= 1'b0;
    end else begin
      if (st == S_RUN) lost <= 1'b0;
      if (img_mounted && st != S_CMD) lost <= 1'b1;
      unique case (sdst)
        D_IDLE: if (sd_start && rst_n) begin
          sdst <= D_REQ;
          sd_w <= st == S_STORE;
        end
        D_REQ: if (img_mounted) begin
          sdst <= D_IDLE;
          lost <= 1'b1;
        end else if (sd_ack) sdst <= D_ACT;
        D_ACT:   if (!sd_ack) sdst <= D_IDLE;
        default: sdst <= D_IDLE;
      endcase
    end
  end

  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] mem [512];
  logic       mem_we;
  logic [8:0] mem_wa, mem_ra;
  logic [7:0] mem_wd;
  assign mem_we = sd_fill || (dack && st == S_WRITE);
  assign mem_wa = sd_fill ? sd_buff_addr[8:0] : cnt[8:0];
  assign mem_wd = sd_fill ? sd_buff_dout : wd;
  assign mem_ra = sd_w && !sd_idle ? sd_buff_addr[8:0] : cnt[8:0];
  always_ff @(posedge clk) begin
    if (mem_we) mem[mem_wa] <= mem_wd;
    buf_q <= mem[mem_ra];
  end

endmodule
`default_nettype wire
