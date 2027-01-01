// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Two-flop synchronizer for one level. d comes straight from a register
// of the other clock domain, or from a pin.
`default_nettype none

module news_sync (
  input  wire  clk,
  input  wire  d,
  output logic q
);

  (* useioff = 0 *) (* PRESERVE *)
  (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
  logic [1:0] s;

  always_ff @(posedge clk) s <= {s[0], d};

  assign q = s[1];

endmodule
`default_nettype wire
