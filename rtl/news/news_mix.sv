// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The sound output with the CD-ROM drive's audio, cabled to the line input.
// The drive peaks at a quarter of full scale (news_cdda), less 6 dB a step
// of cd_att; the rest is taken at three quarters: the sum never clips.
`default_nettype none

module news_mix (
  input  logic               clk,
  input  logic [1:0]         cd_att,       // 0, -6, -12, -18 dB
  input  logic signed [15:0] snd_l, snd_r,
  input  logic signed [15:0] cd_l, cd_r,
  output logic signed [15:0] aud_l, aud_r
);

  function automatic logic signed [15:0] mix(input logic signed [15:0] s, input logic signed [15:0] c);
    logic signed [17:0] v;
    v   = 18'(s) - 18'(16'(s >>> 2)) + 18'(16'(c >>> cd_att));
    mix = v > 18'sd32767 ? 16'sd32767 : v < -18'sd32768 ? -16'sd32768 : v[15:0];
  endfunction

  // Justification: (reg-b) the sum stays out of the audio output path.
  always_ff @(posedge clk) begin
    aud_l <= mix(snd_l, cd_l);
    aud_r <= mix(snd_r, cd_r);
  end

endmodule
`default_nettype wire
