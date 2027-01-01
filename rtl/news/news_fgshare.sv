// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The frame buffer boards' memory port. With one board fitted it is that
// board's; with both, the one that asks, changing hands only while its
// owner asks for nothing, so that a request is held until its ack.
// own: 1 the NWB-225A.
`default_nettype none

module news_fgshare (
  input  logic clk,
  input  logic rst_n,
  input  logic both,       // steady
  input  logic color,     // the one board; steady
  input  logic m_req,      // NWB-512
  input  logic c_req,      // NWB-225A
  output logic own
);

  // Justification: (reg-a) the owner while there are two.
  logic q;
  always_ff @(posedge clk) begin
    if (!rst_n)              q <= 1'b0;
    else if (!(q ? c_req : m_req)) q <= q ? !m_req : c_req;
  end
  assign own = both ? q : color;

endmodule
`default_nettype wire
