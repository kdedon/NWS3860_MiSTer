// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// I/O processor side of the board: bus decode (A29-A0), platform registers,
// interrupt priority and acknowledge, the 100 Hz timer, the parallel port,
// and the splitter that turns an access into one device access per enabled
// byte (or halfword, for the 16-bit devices), lowest address first.
//
//   00000000  EPROM (first 64 KB) until ROMDIS is set, then RAM
//   08000000  RAM, test-and-set         18000000  IOP RAM, 256 KB
//   20000000  EPROM, mirrored           22000000  platform registers:
//     22000000 power on, 1 ROMDIS, 2 parity check, 3 timer enable (0 also
//     clears), 4 SOFTINTR, 5 AST enable, 6-7 LEDs
//     22800000/1 run R3000/UPU, 08/09 interrupt them, 10/11 enable their
//     interrupts, 18/19 clear them
//   23000000  R {parity, SCSI 0, SCSI 1, R3000 or UPU, LANCE, floppy,
//               parallel, slot}          23800000  R {UPU, R3000}
//   24000000  floppy controller          26040000 + n * 40000  I/O devices
//   28000000, 2A000000  DMACs            2C000000  ID ROM, +100 switches
//   2E000000, 3E000000  expansion slots; in them is the frame buffer that is
//              fitted: F00000 NWB-512, 600000 fonts and 700000 registers NWB-225A
// On-board addresses with nothing behind them read as ones; an empty slot
// and everything else is a bus error after BERR_CLK.
//
// The test-and-set image works on D31-D24: a read that takes that byte
// locks, a write changes no other.
//
// Priority levels: 1 AST, 2 SOFTINTR, 3 floppy, parallel, slot, 4 LANCE,
// SCSI, R3000, UPU, 5 SCC (gives its vector), keyboard, mouse, 6 timer,
// 7 floppy data request. All but the SCC are autovectored.
//
// AST: with the enable set, the first user mode access raises level 1,
// which stays until the enable is written 0.
//
//  clk    |   |   |   |   |   |
//  i_req  __/~~~~~~~~~~~~~~~\__       im_req or d_sel follows two clocks on
//  i_ack  ______________/~~~\__       no new access is taken on this clock
`default_nettype none

module n38_iop_io
  import n38_pkg::*;
#(
  parameter int CLK_HZ   = 100000000,
  parameter int BERR_CLK = 2000        // 20 us
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic [2:0]  cfg_bank,        // last 16 MB of main memory
  input  logic [7:0]  cfg_sw1,
  input  logic        cfg_color,      // the NWB-225A is fitted, not the NWB-512
  input  logic        cfg_both,        // both are fitted

  // processor
  input  logic        i_req,
  input  logic        i_we,
  input  logic [31:2] i_addr,
  input  logic [3:0]  i_be,
  input  logic [31:0] i_wdata,
  input  logic [2:0]  i_fc,
  output logic        i_ack,
  output logic        i_berr,
  output logic        i_avec,
  output logic [31:0] i_rdata,
  output logic [2:0]  i_ipl,

  // memory
  output logic        im_req,
  output logic        im_we,
  output logic        im_tas,
  output logic [26:2] im_addr,
  output logic [3:0]  im_be,
  output logic [31:0] im_wdata,
  input  logic        im_ack,
  input  logic [31:0] mem_rdata,

  // devices
  output logic [ND-1:0]       d_sel,
  output logic                d_we,
  output logic [19:0]         d_addr,
  output logic                d_a20,
  output logic                d_slotc,         // the slot access is the NWB-225A's
  output logic [1:0]          d_be,
  output logic [15:0]         d_wd,
  input  logic [ND-1:0]       d_ack,
  input  logic                d_nak,           // the device does not answer: a bus error
  input  logic [ND-1:0][15:0] d_rd,

  // interrupt sources, levels
  input  logic        irq_fdc,
  input  logic        drq_fdc,
  input  logic        irq_slot,
  input  logic        irq_lance,
  input  logic [1:0]  irq_scsi,
  input  logic        irq_scc,
  input  logic        irq_kb,
  input  logic        irq_ms,

  // R3000
  output logic        cpu_run,
  output logic        iop_int,         // pulse: interrupt the R3000
  input  logic        cpu_int,         // pulse: from the R3000
  output logic        tick100,

  output logic        power_on,
  output logic        idx_div,         // floppy index divided by two
  output logic [1:0]  led,
  output logic        bell_low,        // 261C0000 bit 0

  // parallel port and the serial ports' spare inputs
  output logic [7:0]  pr_data,
  output logic        pr_strobe,
  input  logic        pr_busy,
  input  logic        pr_fault,
  input  logic [1:0]  ser_dsr_n,       // [0] = channel A
  input  logic [1:0]  ser_ri_n
);

  localparam int T100 = CLK_HZ / 100;
  localparam int TCW  = $clog2(T100);
  localparam int BW   = $clog2(BERR_CLK);

  typedef enum logic [2:0] {
    K_MEM, K_DEV, K_AVEC, K_ONES, K_BERR
  } kind_e;
  typedef enum logic [2:0] {
    S_IDLE, S_START, S_MEM, S_STEP, S_DEV, S_BERR
  } state_e;

  // --------------------------------------------------------------- decode
  // Justification: (reg-a) ROMDIS, AST enable and the other board registers.
  logic        romdis, irq5_vec;
  kind_e       kind;
  logic [ND-1:0] dsel;
  logic [19:2] daddr;
  logic [26:2] maddr;
  logic        fitted, over_rom;

  assign fitted   = i_addr[26:24] <= cfg_bank;
  assign over_rom = !romdis && !i_addr[27] && i_addr[26:16] == 11'd0;

  always_comb begin
    kind  = K_BERR;
    dsel  = '0;
    daddr = i_addr[19:2];
    maddr = i_addr[26:2];
    if (i_fc == 3'd7) begin
      // interrupt acknowledge: the level is on A3-A1
      if (i_addr[19:16] == 4'hF) begin
        kind  = K_AVEC;
        daddr = 18'd1;
        if (i_addr[3:2] == 2'b10 && i_be[0] && irq5_vec) begin
          kind        = K_DEV;
          dsel[D_SCC] = 1'b1;
        end
      end
    end else begin
      unique casez (i_addr[29:23])
        7'b00?????: begin
          if (over_rom) begin
            kind  = i_we ? K_ONES : K_MEM;
            maddr = {M_EPROM[26:16], i_addr[15:2]};
          end else kind = fitted ? K_MEM : K_ONES;
        end
        7'b011000?: if (i_addr[23:18] == 6'd0) begin                // 18
          kind  = K_MEM;
          maddr = {M_IOPRAM[26:18], i_addr[17:2]};
        end
        7'b10000??: begin                                           // 20, 21
          kind  = i_we ? K_ONES : K_MEM;
          maddr = {M_EPROM[26:16], i_addr[15:2]};
        end
        7'b10001??: begin                                           // 22, 23
          kind         = K_DEV;
          dsel[D_PLAT] = 1'b1;
          daddr        = {12'd0, i_addr[24], i_addr[23], 1'b0, i_addr[4:2]};
        end
        7'b100100?: begin kind = K_DEV; dsel[D_FDC] = 1'b1; end     // 24
        7'b100110?: begin                                           // 26
          kind = K_DEV;
          unique case (i_addr[23:18])
            6'h01:   begin dsel[D_PLAT] = 1'b1; daddr = 18'h040; end
            6'h02:   dsel[D_SCSI0] = 1'b1;
            6'h03:   dsel[D_SCSI1] = 1'b1;
            6'h04:   dsel[D_HID]   = 1'b1;
            6'h05:   begin dsel[D_SCC] = 1'b1; daddr = 18'd0; end
            6'h06:   dsel[D_RTC]   = 1'b1;
            6'h07:   begin dsel[D_PLAT] = 1'b1; daddr = 18'h044; end
            6'h08:   dsel[D_LRAM]  = 1'b1;
            6'h0B:   dsel[D_SOUND] = 1'b1;
            6'h0C:   dsel[D_LANCE] = 1'b1;
            6'h0D:   begin dsel[D_PLAT] = 1'b1; daddr = 18'h04C; end
            6'h0E:   begin dsel[D_PLAT] = 1'b1; daddr = 18'h050; end
            default: kind = K_ONES;
          endcase
        end
        7'b10100??: begin kind = K_DEV; dsel[D_DMA0] = 1'b1; end    // 28
        7'b10101??: begin kind = K_DEV; dsel[D_DMA1] = 1'b1; end    // 2A
        7'b10110??: begin                                           // 2C
          kind = K_DEV;
          if (i_addr[8]) begin dsel[D_PLAT] = 1'b1; daddr = 18'h054; end
          else           dsel[D_IDROM] = 1'b1;
        end
        7'b1?1110?: if (((cfg_color || cfg_both) && i_addr[23:21] == 3'b011) ||               // 2E, 3E
                        ((!cfg_color || cfg_both) && i_addr[23:20] == 4'hF)) begin
          kind         = K_DEV;
          dsel[D_SLOT] = 1'b1;
        end
        7'b100101?, 7'b100111?: kind = K_ONES;                       // 25, 27
        default: ;
      endcase
    end
  end

  // ------------------------------------------------------------- sequence
  // Justification: (reg-d) the access: registered decode, lanes left to do,
  // the lane on the device bus, the bus timer, the answer.
  state_e      st;
  kind_e       kind_q;
  logic [ND-1:0] dsel_q;
  logic [19:2] daddr_q;
  logic        wide, a20_q, a23_q;
  logic [3:0]  lanes, lane;
  logic [1:0]  off;
  logic [BW-1:0] to;
  logic [15:0] rd_mux;
  logic        start, d_done, p_ack;
  logic [7:0]  p_rd;

  assign start  = i_req && !i_ack && !i_berr && !i_avec && st == S_IDLE;
  assign d_done = p_ack || |(d_sel & d_ack);

  always_comb begin
    rd_mux = d_sel[D_PLAT] ? {8'd0, p_rd} : 16'd0;
    for (int k = D_PLAT + 1; k < ND; k++) if (d_sel[k]) rd_mux = rd_mux | d_rd[k];
  end

  // the lowest address still to do, as lanes and as an offset
  always_comb begin
    if (wide) begin
      lane = |lanes[3:2] ? {lanes[3:2], 2'b00} : lanes;
      off  = {!(|lanes[3:2]), 1'b0};
    end else if (lanes[3]) begin lane = 4'b1000; off = 2'd0; end
    else if (lanes[2])     begin lane = 4'b0100; off = 2'd1; end
    else if (lanes[1])     begin lane = 4'b0010; off = 2'd2; end
    else                   begin lane = 4'b0001; off = 2'd3; end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      st     <= S_IDLE;
      i_ack  <= 1'b0;
      i_berr <= 1'b0;
      i_avec <= 1'b0;
      im_req <= 1'b0;
      d_sel  <= '0;
    end else begin
      i_ack  <= 1'b0;
      i_berr <= 1'b0;
      i_avec <= 1'b0;
      unique case (st)
        S_IDLE: if (start) st <= S_START;
        S_START: begin
          unique case (kind_q)
            K_MEM:   begin im_req <= 1'b1; st <= S_MEM; end
            K_DEV:   st <= S_STEP;
            K_AVEC:  begin i_avec <= 1'b1; st <= S_IDLE; end
            K_ONES:  begin i_ack <= 1'b1; st <= S_IDLE; end
            default: st <= S_BERR;
          endcase
        end
        S_MEM: if (im_ack) begin
          im_req <= 1'b0;
          i_ack  <= 1'b1;
          st     <= S_IDLE;
        end
        S_STEP: begin
          if (lanes == 4'd0) begin
            i_ack <= 1'b1;
            st    <= S_IDLE;
          end else begin
            d_sel <= dsel_q;
            st    <= S_DEV;
          end
        end
        S_DEV: if (d_done) begin
          d_sel <= '0;
          st    <= S_STEP;
        end else if (d_nak) begin
          d_sel <= '0;
          st    <= S_BERR;
        end
        default: if (to == '0) begin
          i_berr <= 1'b1;
          st     <= S_IDLE;
        end
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (start) begin
      kind_q   <= kind;
      dsel_q   <= dsel;
      daddr_q  <= daddr;
      a20_q    <= i_addr[20];
      a23_q    <= i_addr[23];
      wide     <= |(dsel & D_WIDE);
      im_we    <= i_we;
      im_tas   <= i_addr[29:27] == 3'b001 && !i_we && i_be[3];
      im_addr  <= maddr;
      im_be    <= (i_addr[29:27] == 3'b001 && i_we) ? i_be & 4'b1000 : i_be;
      im_wdata <= i_wdata;
      to       <= BW'(BERR_CLK - 1);
    end else to <= to - 1'b1;
  end

  // the vector read is one byte, on lane 0
  always_ff @(posedge clk) begin
    if (start) lanes <= (i_fc == 3'd7) ? 4'b0001 : i_be;
    else if (st == S_STEP) lanes <= lanes & ~lane;
    if (st == S_STEP) begin
      d_we   <= im_we;
      d_a20  <= a20_q;
      d_slotc <= !a23_q;
      d_addr <= dsel_q[D_SCC] && daddr_q[2] ? 20'd4 : {daddr_q, off};
      d_be   <= wide ? (off[1] ? lane[1:0] : lane[3:2]) : 2'b01;
      if (wide) d_wd <= off[1] ? im_wdata[15:0] : im_wdata[31:16];
      else begin
        unique case (off)
          2'd0:    d_wd <= {8'd0, im_wdata[31:24]};
          2'd1:    d_wd <= {8'd0, im_wdata[23:16]};
          2'd2:    d_wd <= {8'd0, im_wdata[15:8]};
          default: d_wd <= {8'd0, im_wdata[7:0]};
        endcase
      end
    end
  end

  always_ff @(posedge clk) begin
    if (start)                          i_rdata <= kind == K_ONES ? '1 : '0;
    else if (st == S_MEM && im_ack)     i_rdata <= mem_rdata;
    else if (st == S_DEV && d_done) begin
      if (wide) begin
        if (d_addr[1]) i_rdata[15:0]  <= rd_mux;
        else           i_rdata[31:16] <= rd_mux;
      end else begin
        unique case (d_addr[1:0] | {2{dsel_q[D_SCC] && d_addr[2]}})
          2'd0:    i_rdata[31:24] <= rd_mux[7:0];
          2'd1:    i_rdata[23:16] <= rd_mux[7:0];
          2'd2:    i_rdata[15:8]  <= rd_mux[7:0];
          default: i_rdata[7:0]   <= rd_mux[7:0];
        endcase
      end
    end
  end

  // ------------------------------------------------------ platform device
  // d_addr: [8] clear 22/23: {A24, A23, 0, A4-A0}; set: 10x parallel, 11x
  // bell pitch, 13x PARK status, 14x index divide, 15x switches
  // Justification: (reg-a) the platform registers and interrupt flags.
  logic       p_go, p_wr, hi, nz;
  logic       tmr_en, ast_en, cpu_en, par_en, perr_en;
  logic       tmr_pend, soft_pend, cpu_pend, par_pend, ast_pend, busy_q, fault_q;
  logic       lo_wr, ipc_wr, par_wr;

  assign p_go   = d_sel[D_PLAT] && !p_ack;
  assign p_wr   = p_go && d_we;
  assign hi     = d_addr[8];
  assign nz     = d_wd[7:0] != 8'd0;
  assign lo_wr  = p_wr && !hi && d_addr[7:6] == 2'b00 && d_addr[4:3] == 2'b00;
  assign ipc_wr = p_wr && !hi && d_addr[7:6] == 2'b01;
  assign par_wr = p_wr && hi && d_addr[7:4] == 4'd0;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      p_ack    <= 1'b0;
      power_on <= 1'b1;
      romdis   <= 1'b0;
      perr_en  <= 1'b0;
      tmr_en   <= 1'b0;
      ast_en   <= 1'b0;
      led      <= 2'b00;
      cpu_run  <= 1'b0;
      iop_int  <= 1'b0;
      cpu_en   <= 1'b0;
      par_en   <= 1'b0;
      pr_strobe <= 1'b0;
      idx_div  <= 1'b0;
      bell_low <= 1'b1;
    end else begin
      p_ack   <= p_go;
      iop_int <= ipc_wr && d_addr[4:0] == 5'h08;
      if (lo_wr) begin
        unique case (d_addr[2:0])
          3'd0:    power_on <= nz;
          3'd1:    romdis   <= nz;
          3'd2:    perr_en  <= nz;
          3'd3:    tmr_en   <= nz;
          3'd4:    ;
          3'd5:    ast_en   <= nz;
          default: led[d_addr[0]] <= nz;
        endcase
      end
      if (ipc_wr && d_addr[4:0] == 5'h00) cpu_run <= nz;
      if (ipc_wr && d_addr[4:0] == 5'h10) cpu_en  <= nz;
      if (par_wr && d_addr[1:0] == 2'd1) pr_strobe <= nz;
      if (par_wr && d_addr[1:0] == 2'd3) par_en    <= nz;
      if (p_wr && hi && d_addr[7:4] == 4'd4) idx_div <= nz;
      if (p_wr && hi && d_addr[7:4] == 4'd1) bell_low <= d_wd[0];
    end
  end
  always_ff @(posedge clk) if (par_wr && d_addr[1:0] == 2'd0) pr_data <= d_wd[7:0];

  always_ff @(posedge clk) if (p_go) begin
    p_rd <= 8'd0;
    if (!hi && d_addr[7:6] == 2'b10)
      p_rd <= {1'b0, irq_scsi[0], irq_scsi[1], cpu_pend, irq_lance, irq_fdc, par_pend, irq_slot};
    else if (!hi && d_addr[7:6] == 2'b11)
      p_rd <= {7'd0, cpu_pend};
    else if (hi && d_addr[7:4] == 4'd3)
      p_rd <= {1'b0, pr_fault, ser_dsr_n[0], pr_busy, !par_pend, ser_ri_n[0], ser_dsr_n[1], ser_ri_n[1]};
    else if (hi && d_addr[7:4] == 4'd5 && d_addr[1:0] == 2'd0)
      p_rd <= cfg_sw1;
  end

  // Justification: (reg-a) the 100 Hz divider.
  logic [TCW-1:0] tcnt;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tcnt    <= '0;
      tick100 <= 1'b0;
    end else begin
      tick100 <= tcnt == TCW'(T100 - 1);
      tcnt    <= tcnt == TCW'(T100 - 1) ? '0 : tcnt + 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    busy_q  <= pr_busy;
    fault_q <= pr_fault;
    if (!rst_n) begin
      tmr_pend  <= 1'b0;
      soft_pend <= 1'b0;
      cpu_pend  <= 1'b0;
      par_pend  <= 1'b0;
      ast_pend  <= 1'b0;
    end else begin
      if (lo_wr && d_addr[2:0] == 3'd3 && !nz) tmr_pend <= 1'b0;
      else if (tick100 && tmr_en)              tmr_pend <= 1'b1;

      if (lo_wr && d_addr[2:0] == 3'd4) soft_pend <= nz;

      if (cpu_int)                                  cpu_pend <= 1'b1;
      else if (ipc_wr && d_addr[4:0] == 5'h18)      cpu_pend <= 1'b0;

      if (busy_q != pr_busy || fault_q != pr_fault) par_pend <= 1'b1;
      else if (par_wr && d_addr[1:0] == 2'd2)       par_pend <= 1'b0;

      if (!ast_en)                     ast_pend <= 1'b0;
      else if (start && !i_fc[2])      ast_pend <= 1'b1;
    end
  end

  // Justification: (reg-b) the level, off the devices' paths.
  always_ff @(posedge clk) begin
    irq5_vec <= irq_scc;
    if (!rst_n)                                                         i_ipl <= 3'd0;
    else if (drq_fdc)                                                   i_ipl <= 3'd7;
    else if (tmr_pend)                                                  i_ipl <= 3'd6;
    else if (irq_scc || irq_kb || irq_ms)                               i_ipl <= 3'd5;
    else if (irq_lance || irq_scsi != 2'd0 || (cpu_pend && cpu_en))     i_ipl <= 3'd4;
    else if (irq_fdc || (par_pend && par_en) || irq_slot)               i_ipl <= 3'd3;
    else if (soft_pend)                                                 i_ipl <= 3'd2;
    else if (ast_pend)                                                  i_ipl <= 3'd1;
    else                                                                i_ipl <= 3'd0;
  end

  logic unused;
  assign unused = ^{perr_en, i_addr[31:30], d_addr[19:9], d_rd[D_PLAT]};

endmodule
`default_nettype wire
