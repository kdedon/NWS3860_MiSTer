// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/cpu/r3000_cache.sv, differs from 181dfb2 (MANIFEST).
// Direct-mapped cache, one word per line: 2^CB bytes, line = {valid, tag, data}.
// One write port, registered read. A write to the line being read in the
// same cycle is forwarded, so a read always returns the newest line.
//
// The line read in a cycle is checked the next cycle against pa, the
// physical word address it was read for: ok when pa's index was the one
// read (a virtually indexed read of a page whose color differs is not),
// hit when ok, valid and the tag matches. Tags keep physical address bits
// below PB only: a line at or above 2^PB bytes is written invalid and
// never hits.
//
// cb, held while the cache is in use, selects 2^cb bytes of the 2^CB
// built, for cb from CBMIN to CB: the index bits from cb up are forced to
// 0, and the tag starts at bit CBMIN so it holds them. With CBMIN = CB
// the size is fixed and cb unused.
`default_nettype none

module r3000_cache #(
  parameter int CB = 16,            // log2 bytes, 12..17
  parameter int CBMIN = CB,         // smallest size cb can select
  parameter int PB = 29             // physical address bits cached
) (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic [4:0]  cb,           // log2 bytes in use, CBMIN..CB
  input  logic [31:2] raddr,
  input  logic [31:2] pa,
  output logic        ok,
  output logic        hit,
  output logic [31:0] q_data,
  input  logic        we,
  input  logic [31:2] waddr,
  input  logic        wvalid,
  input  logic [31:0] wdata
);

  localparam int IW = CB - 2;
  localparam int W  = 1 + (PB - CBMIN) + 32;

  // index bits in use: [CBMIN-3:0] always, [k-2] while k < cb
  logic [IW-1:0] imask;
  always_comb begin
    imask = '1;
    for (int k = CBMIN; k < CB; k++) imask[k-2] = 5'(k) < cb;
  end

  // the RAM's own read-during-write result is never used (forwarded below)
  logic [W-1:0] q, fwd, line;
  logic [IW-1:0] ridx, ri, wi;
  logic         fwd_v;
  wire [W-1:0]  wline = {wvalid && waddr[31:PB] == '0, waddr[PB-1:CBMIN], wdata};

  assign ri = raddr[CB-1:2] & imask;
  assign wi = waddr[CB-1:2] & imask;

  ce_ram #(.AW(IW), .W(W)) u_ram (
    .clk, .en, .we, .waddr(wi), .wdata(wline), .raddr(ri), .q
  );

  // The index read and a same-cycle write to it, for the
  // next cycle's compare and forwarding.
  always_ff @(posedge clk) if (en) begin
    ridx  <= ri;
    fwd_v <= we && wi == ri;
    fwd   <= wline;
  end

  assign line   = fwd_v ? fwd : q;
  assign ok     = ridx == (pa[CB-1:2] & imask);
  assign hit    = ok && line[W-1] && {(32 - PB)'(0), line[W-2:32]} == pa[31:CBMIN];
  assign q_data = line[31:0];

  logic unused;
  assign unused = ^{raddr[31:CB], cb};

endmodule
