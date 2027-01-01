// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// R3000 side of the board: the processor's bus decode and its registers
// (A28-A0 are decoded). All registers are 32 bits, data bit 0.
//   00000000  main RAM                  08000000  the same, test-and-set
//   10000000  UBUS slots, empty
//   18000000  R {UBUS, IOP} interrupt pending; W parity check enable
//   18000004  W 100 Hz timer enable (0 also clears the interrupt)
//   18000020  W interrupt the IOP       18000024  W interrupt UBUS
//   18000040  W boot vector map off     18000044  W UBUS interrupt enable
//   18000060  W clear IOP interrupt     18000064  W clear UBUS interrupt
//   18000080, 84  W LEDs                (all mirrored through FFFF00)
//   1C000000  R address of the last bus error; any access clears the write error
//   1F000000  RAM with A28-A24 as 0, until 18000040 is written with bit 0 set
// Anywhere else, and RAM that is not fitted, is a bus error after BERR_CE
// processor clocks: a read gets it, a write raises Int4.
//
// int_req: 0 UBUS, 1 IOP, 2 timer, 4 write bus error, 5 parity (none here).
// cpu_run low holds the processor and these registers in reset.
//
// ce_* registers step only with ce. The others step on every clock: the
// interrupt flags, which the IOP and the timer set.
`default_nettype none

module n38_cpu_io #(
  parameter int BERR_CE = 32
) (
  input  logic        clk,
  input  logic        ce,
  input  logic        rst_n,
  input  logic [2:0]  cfg_bank,        // last 16 MB of main memory
  input  logic        disk_held,       // the machine stopped for a new disk image
  output logic        cpu_go,          // the processor's pipeline enable

  // I/O processor side
  input  logic        cpu_run,
  input  logic        iop_int,       // pulse: interrupt the R3000
  output logic        cpu_int,       // pulse: interrupt the IOP
  input  logic        tick100,       // pulse, 100 Hz
  output logic        cpu_rst_n,     // the processor's reset
  output logic [5:0]  int_req,
  output logic [1:0]  led,

  // processor bus
  input  logic        bus_req,
  input  logic        bus_we,
  input  logic [31:2] bus_paddr,
  input  logic [3:0]  bus_be,
  input  logic [31:0] bus_wdata,
  input  logic [5:0]  bus_burst,
  output logic        bus_ack,
  output logic        bus_last,
  output logic [31:0] bus_rdata,
  output logic        bus_berr,

  // memory
  output logic        r_req,
  output logic        r_we,
  output logic        r_tas,
  output logic [26:2] r_addr,
  output logic [3:0]  r_be,
  output logic [31:0] r_wdata,
  output logic [3:0]  r_burst,
  input  logic        r_ack,
  input  logic        r_last,
  input  logic [31:0] r_rdata
);

  localparam int TW = $clog2(BERR_CE + 1);

  typedef enum logic [1:0] {RG_MEM, RG_REG, RG_BEA, RG_NONE} region_e;

  // Justification: (reg-d) the register access being served: active, its
  // timer, the answer. (reg-a) reset, the board registers.
  logic          ce_run, ce_act, ce_ack, ce_berr, ce_mapoff, ce_tmr_en, ce_ub_en, ce_par_en;
  logic [TW-1:0] ce_to;
  logic [31:0]   ce_rdata;
  logic [28:0]   ce_bea;
  logic [1:0]    ce_led;

  assign cpu_rst_n = ce_run;
  assign led       = ce_led;
  initial ce_run = 1'b0;
  always_ff @(posedge clk) if (ce) begin
    ce_run <= rst_n && cpu_run;
  end

  // Justification: (reg-b) cfg_bank beside the decode, on the enable's
  // timing; it changes only in reset.
  logic [2:0] ce_bank;
  always_ff @(posedge clk) if (ce) begin
    ce_bank <= cfg_bank;
  end

  // Justification: (reg-b) disk_held taken on ce, so the pipeline enable
  // is timed like the processor; the stop comes up to one ce later.
  logic ce_go;
  always_ff @(posedge clk) if (ce) begin
    ce_go <= !disk_held;
  end
  assign cpu_go = ce_go;

  // --------------------------------------------------------------- decode
  region_e     rg;
  logic        ram_space, vec_space, fitted;
  assign ram_space = !bus_paddr[28];
  assign vec_space = bus_paddr[28:24] == 5'h1F;
  assign fitted    = bus_paddr[26:24] <= ce_bank;

  always_comb begin
    rg = RG_NONE;
    if (ram_space && fitted)                                rg = RG_MEM;
    else if (vec_space && !ce_mapoff)                       rg = RG_MEM;
    else if (bus_paddr[28:24] == 5'h18)                     rg = RG_REG;
    else if (bus_paddr[28:2] == 27'(29'h1C000000 >> 2))     rg = RG_BEA;
  end

  // memory: the processor holds its request until the last word is taken.
  // The test-and-set image works on D31-D24 alone.
  assign r_req   = bus_req && rg == RG_MEM;
  assign r_we    = bus_we;
  assign r_tas   = ram_space && bus_paddr[27] && !bus_we && bus_be[3];
  assign r_addr  = {vec_space ? 3'd0 : bus_paddr[26:24], bus_paddr[23:2]};
  assign r_be    = (ram_space && bus_paddr[27] && bus_we) ? bus_be & 4'b1000 : bus_be;
  assign r_wdata = bus_wdata;
  assign r_burst = bus_we ? 4'd1 : bus_burst[3:0];

  assign bus_ack   = rg == RG_MEM ? r_ack : ce_ack;
  assign bus_last  = rg == RG_MEM ? r_last : 1'b1;
  assign bus_rdata = rg == RG_MEM ? r_rdata : ce_rdata;
  assign bus_berr  = rg != RG_MEM && ce_berr;

  // ------------------------------------------------------------ registers
  // A register access takes its first ce clock to start and ends on the
  // next; the answer is taken on the one after. Registers answer a burst
  // with a bus error: nothing caches them.
  logic        start, done, none, err, wr, bit0;
  logic [7:2]  ra;
  assign ra    = bus_paddr[7:2];
  assign bit0  = bus_wdata[0];
  assign start = bus_req && rg != RG_MEM && !ce_act && !ce_ack;
  assign none  = rg == RG_NONE || (!bus_we && bus_burst > 6'd1);
  assign done  = ce_act && (!none || ce_to == '0);
  assign err   = done && none;
  assign wr    = done && rg == RG_REG && bus_we;

  always_ff @(posedge clk) if (ce) begin
    if (!ce_run) begin
      ce_act <= 1'b0;
      ce_ack <= 1'b0;
    end else begin
      ce_act <= start || (ce_act && !done);
      ce_ack <= done;
    end
  end

  logic ub_pend, iop_pend, tmr_pend, wberr_pend;
  always_ff @(posedge clk) if (ce) begin
    ce_to   <= start ? TW'(BERR_CE - 1) : ce_to - 1'b1;
    ce_berr <= err && !bus_we;
    unique case (rg)
      RG_REG:  ce_rdata <= ra == 6'd0 ? {30'd0, ub_pend, iop_pend} : 32'd0;
      default: ce_rdata <= {3'd0, ce_bea};
    endcase
  end

  always_ff @(posedge clk) if (ce) begin
    if (!ce_run) begin
      ce_mapoff <= 1'b0;
      ce_tmr_en <= 1'b0;
      ce_ub_en  <= 1'b0;
      ce_par_en <= 1'b0;
      ce_bea    <= '0;
      ce_led    <= 2'b00;
    end else begin
      if (err) ce_bea <= {bus_paddr[28:2], 2'b00};
      if (wr) begin
        unique case (ra)
          6'h00:   ce_par_en <= bit0;
          6'h01:   ce_tmr_en <= bit0;
          6'h10:   ce_mapoff <= bit0;
          6'h11:   ce_ub_en  <= bit0;
          6'h20:   ce_led[0] <= bit0;
          6'h21:   ce_led[1] <= bit0;
          default: ;
        endcase
      end
    end
  end

  // Justification: (reg-a) interrupts pending; (reg-d) the pulse to the IOP.
  logic stb;
  assign stb = ce && wr;
  always_ff @(posedge clk) begin
    if (!rst_n || !cpu_run) begin
      iop_pend   <= 1'b0;
      ub_pend    <= 1'b0;
      tmr_pend   <= 1'b0;
      wberr_pend <= 1'b0;
      cpu_int    <= 1'b0;
    end else begin
      cpu_int <= stb && ra == 6'h08;

      if (iop_int)                  iop_pend <= 1'b1;
      else if (stb && ra == 6'h18)  iop_pend <= 1'b0;

      if (stb && ra == 6'h19)       ub_pend <= 1'b0;

      if (tick100 && ce_tmr_en)                tmr_pend <= 1'b1;
      else if (stb && ra == 6'h01 && !bit0)    tmr_pend <= 1'b0;

      if (ce && err && bus_we)                               wberr_pend <= 1'b1;
      else if (ce && done && rg == RG_BEA)        wberr_pend <= 1'b0;
    end
  end

  assign int_req = {1'b0, wberr_pend, 1'b0, tmr_pend, iop_pend, ub_pend && ce_ub_en};

  logic unused;
  assign unused = ^{bus_paddr[31:29], bus_burst[5:4], ce_par_en};

endmodule
`default_nettype wire
