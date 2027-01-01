// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Sony CXD1180 SCSI controller (NCR 5380 family), as an initiator.
//
//      read                                     write
//   0  data bus                                 output data
//   1  initiator command                        RST - - ACK BSY SEL ATN DBUS
//   2  mode                                     BLOCK TARG PCHK PIRQ EOPI BSYI DMA ARB
//   3  target command                           - - - - REQ MSG C/D I/O
//   4  RST BSY REQ MSG C/D I/O SEL parity       select enable
//   5  EOP DRQ PERR IRQ MATCH BSYERR ATN ACK    start DMA send
//   6  input data                               -
//   7  clears the interrupt                     start DMA receive
//
// Interrupts: own bus reset, busy error, and REQ rising in DMA mode with a
// phase other than the target command's.
//
// The busy error is a level-sensitive latch: it is set whenever BSYI is set
// and BSY has been false for 400 ns, SEL or not. BSYI set on a bus that is
// already free therefore interrupts at once, and a read of register 7 clears
// the interrupt only after BSYI is cleared or BSY is back. Meanwhile the
// initiator command's outputs and the DMA mode bit stay cleared.
//
// The next byte is requested from the DMA controller as soon as the last
// one is acknowledged, so a send that the target cuts short has taken one
// byte more than went out. A received byte keeps ACK up until it is taken.
`default_nettype none

module news_cxd1180 #(
  parameter int CLK_MHZ = 100
) (
  input  logic       clk,
  input  logic       rst_n,

  input  logic       sel,
  input  logic       we,
  input  logic [2:0] addr,
  input  logic [7:0] wd,
  output logic [7:0] rd,
  output logic       ack,
  output logic       irq,

  output logic       drq,
  input  logic       dack,
  input  logic [7:0] dma_wd,
  output logic [7:0] dma_rd,

  // SCSI bus, 1 = asserted
  output logic       o_rst,
  output logic       o_bsy,
  output logic       o_sel,
  output logic       o_atn,
  output logic       o_ack,
  output logic [7:0] o_db,
  input  logic       i_bsy,
  input  logic       i_req,
  input  logic       i_msg,
  input  logic       i_cd,
  input  logic       i_io,
  input  logic [7:0] i_db
);

  localparam int FREE_W = $clog2(CLK_MHZ * 12 / 10 + 1);
  localparam logic [FREE_W-1:0] T_SETTLE = FREE_W'(CLK_MHZ * 4 / 10);     // 400 ns
  localparam logic [FREE_W-1:0] T_FREE   = FREE_W'(CLK_MHZ * 12 / 10);    // 1.2 us

  typedef enum logic [1:0] {E_IDLE, E_SEND, E_RECV} eng_e;

  // Justification: (reg-a) programmed registers.
  logic       c_rst, c_ack, c_bsy, c_sel, c_atn, c_dbus;
  logic [7:0] mode;
  logic [3:0] tcr;
  logic [7:0] odr;
  // Justification: (reg-a) interrupt, arbitration and transfer state.
  logic       busyerr, aip, e_ack, full, req_q, done;
  eng_e       eng;
  logic [FREE_W-1:0] free_cnt, quiet_cnt;

  logic       go, wr, m_dma, bus_bsy, idle, lost, busy_lost, match, drive, mismatch, own_rst;
  logic [7:0] db;

  assign go        = sel && !ack && !done;
  assign wr        = go && we;
  assign m_dma     = mode[1];
  assign bus_bsy   = o_bsy || i_bsy;
  assign idle      = !bus_bsy && !o_sel && !c_rst;
  assign lost      = idle && free_cnt == T_SETTLE;
  assign busy_lost = mode[2] && quiet_cnt == T_SETTLE;
  assign match     = {i_msg, i_cd, i_io} == tcr[2:0];
  assign drive     = aip || (c_dbus && !i_io && match);
  assign mismatch  = m_dma && i_req && !req_q && !match;
  assign own_rst   = wr && addr == 3'd1 && wd[7] && !c_rst;

  assign o_rst = c_rst;
  assign o_bsy = c_bsy || aip;
  assign o_sel = c_sel;
  assign o_atn = c_atn;
  assign o_ack = c_ack || e_ack;
  assign o_db  = drive ? odr : 8'h00;
  assign db    = o_db | i_db;

  always_ff @(posedge clk) begin
    ack  <= rst_n && go;
    done <= rst_n && sel && (ack || done);
    if (go) begin
      unique case (addr)
        3'd0:    rd <= db;
        3'd1:    rd <= {c_rst, aip, 1'b0, c_ack, c_bsy, c_sel, c_atn, c_dbus};
        3'd2:    rd <= mode;
        3'd3:    rd <= {4'd0, tcr};
        3'd4:    rd <= {c_rst, bus_bsy, i_req, i_msg, i_cd, i_io, o_sel, (drive || (i_bsy && i_io)) && !(^db)};
        3'd5:    rd <= {1'b0, drq, 1'b0, irq, match, busyerr, o_atn, o_ack};
        3'd6:    rd <= dma_rd;
        default: rd <= 8'h00;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n || !idle)         free_cnt <= '0;
    else if (free_cnt != T_FREE) free_cnt <= free_cnt + 1'b1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n || bus_bsy)          quiet_cnt <= '0;
    else if (quiet_cnt != T_SETTLE) quiet_cnt <= quiet_cnt + 1'b1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      {c_rst, c_ack, c_bsy, c_sel, c_atn, c_dbus} <= 6'd0;
      mode <= 8'h00;
      tcr  <= 4'h0;
      aip  <= 1'b0;
    end else begin
      if (wr && addr == 3'd1) begin
        c_rst <= wd[7];
        {c_ack, c_bsy, c_sel, c_atn, c_dbus} <= wd[4:0];
      end
      if (wr && addr == 3'd2) mode <= wd;
      if (wr && addr == 3'd3) tcr  <= wd[3:0];

      if (!mode[0])                aip <= 1'b0;
      else if (free_cnt == T_FREE) aip <= 1'b1;

      if (lost || busy_lost) mode[1] <= 1'b0;
      if (busy_lost) {c_ack, c_bsy, c_sel, c_atn, c_dbus} <= 5'd0;
      if (own_rst) begin
        {c_ack, c_bsy, c_sel, c_atn, c_dbus} <= 5'd0;
        mode <= 8'h00;
        tcr  <= 4'h0;
        aip  <= 1'b0;
      end
    end
  end

  always_ff @(posedge clk) begin
    req_q <= i_req;
    if (!rst_n) begin
      irq     <= 1'b0;
      busyerr <= 1'b0;
    end else begin
      if (go && !we && addr == 3'd7) begin
        irq     <= 1'b0;
        busyerr <= 1'b0;
      end
      if (busy_lost) begin
        irq     <= 1'b1;
        busyerr <= 1'b1;
      end
      if (mismatch || own_rst) irq <= 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n || !m_dma) begin
      eng   <= E_IDLE;
      e_ack <= 1'b0;
      drq   <= 1'b0;
      full  <= 1'b0;
    end else begin
      if (dack) drq <= 1'b0;
      unique case (eng)
        E_SEND: begin
          if (dack) full <= 1'b1;
          if (full && i_req && match) e_ack <= 1'b1;
          if (e_ack && !i_req) begin
            e_ack <= 1'b0;
            full  <= 1'b0;
            drq   <= 1'b1;
          end
        end
        E_RECV: begin
          if (i_req && match && !e_ack) begin
            e_ack <= 1'b1;
            drq   <= 1'b1;
          end
          if (e_ack && !i_req && !drq) e_ack <= 1'b0;
        end
        default: ;
      endcase
      if (mismatch) eng <= E_IDLE;
      if (wr && addr == 3'd5) begin
        eng  <= E_SEND;
        drq  <= 1'b1;
        full <= 1'b0;
      end
      if (wr && addr == 3'd7) eng <= E_RECV;
    end
  end

  always_ff @(posedge clk) if (eng == E_RECV && i_req && match && !e_ack) dma_rd <= i_db;

  always_ff @(posedge clk) begin
    if (!rst_n || own_rst)          odr <= 8'h00;
    else if (wr && addr == 3'd0)    odr <= wd;
    else if (dack && eng == E_SEND) odr <= dma_wd;
  end

endmodule
`default_nettype wire
