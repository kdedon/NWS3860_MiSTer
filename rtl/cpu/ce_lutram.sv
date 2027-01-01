// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/cpu/ce_lutram.sv, differs from 181dfb2 (MANIFEST).
// MLABs with one write port and R asynchronous read ports, in B banks that
// share the write address.
//
// An MLAB takes its write address, data and enable on every clock. Here they
// come from one set of registers for all copies, loaded only with en:
//
//   clk     0     1     2     3     4      en on 0, 2, 4
//   w_*       A     A     B     B          loaded on 0 and 2
//   RAM             A     A     B     B    written on 1 and again on 2
//
// The word is written on every clock up to the next enabled one, with the
// same data. The RAM's output is undefined for the word being written; until
// the next enabled clock a read of it returns w_data. So what is taken from
// the RAM on an enabled clock was written two clocks before or earlier. This
// is FWD = 1, the only value allowed.
//
// A read returns what was written up to the last enabled clock. Contents are 0
// at power-up.
`default_nettype none

module ce_lutram #(
  parameter int AW  = 4,
  parameter int W   = 32,
  parameter int R   = 2,
  parameter int B   = 2,
  parameter bit FWD = 1'b1
) (
  input  logic                       clk,
  input  logic                       en,
  input  logic [B-1:0]               we,
  input  logic [AW-1:0]              waddr,
  input  logic [B-1:0][W-1:0]        wdata,
  input  logic [R-1:0][AW-1:0]       raddr,
  output logic [R-1:0][B-1:0][W-1:0] q
);

  // Justification: (reg-a) the write in progress, held for the RAM's pins
  logic [B-1:0]        w_v;
  logic [AW-1:0]       w_addr;
  logic [B-1:0][W-1:0] w_data;

  always_ff @(posedge clk) if (en) begin
    w_v    <= we;
    w_addr <= waddr;
    w_data <= wdata;
  end

`ifdef VERILATOR
  initial w_v = '0;
  // +ce_lutram_garbage: a word is random for one clock after each write to it
  logic          garbage;
  logic [B-1:0]  g_v;
  logic [AW-1:0] g_addr;
  logic [W-1:0]  g_data;
  initial {garbage, g_v} = {$test$plusargs("ce_lutram_garbage") != 0, {B{1'b0}}};
  always @(posedge clk) begin
    g_v    <= w_v & {B{garbage}};
    g_addr <= w_addr;
    g_data <= W'({(W + 31) / 32{$urandom}});
  end
`endif

  genvar r, b;
  generate
  // no such module: elaboration stops here
  if (!FWD) begin : g_fwd
    ce_lutram_needs_FWD_1 u_error ();
  end
  for (r = 0; r < R; r++) begin : g_read
    wire hit = FWD && w_addr == raddr[r];
    for (b = 0; b < B; b++) begin : g_bank
      logic [W-1:0] word;
`ifdef VERILATOR
      (* ramstyle = "MLAB, no_rw_check" *) logic [W-1:0] mem [2**AW] /*verilator public_flat_rw*/;
      always_ff @(posedge clk) if (w_v[b]) mem[w_addr] <= w_data[b];
      assign word = (g_v[b] && g_addr == raddr[r]) ? g_data : mem[raddr[r]];
`else
      // nws3860: byteena is open on purpose: Quartus takes it as 1. A two-state
      // simulator with Intel's model must tie it.
      altdpram #(
        .intended_device_family             ("Cyclone V"),
        .lpm_type                           ("altdpram"),
        .ram_block_type                     ("MLAB"),
        .width                              (W),
        .widthad                            (AW),
        .numwords                           (2**AW),
        .width_byteena                      (1),
        .indata_reg                         ("INCLOCK"),
        .indata_aclr                        ("OFF"),
        .wraddress_reg                      ("INCLOCK"),
        .wraddress_aclr                     ("OFF"),
        .wrcontrol_reg                      ("INCLOCK"),
        .wrcontrol_aclr                     ("OFF"),
        .rdaddress_reg                      ("UNREGISTERED"),
        .rdaddress_aclr                     ("OFF"),
        .rdcontrol_reg                      ("UNREGISTERED"),
        .rdcontrol_aclr                     ("OFF"),
        .outdata_reg                        ("UNREGISTERED"),
        .outdata_aclr                       ("OFF"),
        .read_during_write_mode_mixed_ports ("DONT_CARE")
      ) mem (
        .inclock    (clk),
        .inclocken  (1'b1),
        .wren       (w_v[b]),
        .wraddress  (w_addr),
        .data       (w_data[b]),
        .rdaddress  (raddr[r]),
        .q          (word)
      );
`endif
      assign q[r][b] = (hit && w_v[b]) ? w_data[b] : word;
    end
  end
  endgenerate

endmodule
`default_nettype wire
