// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// With both boards fitted: which one the video output shows and which one
// goes to HDMI through the scaler, changed while running.
//
// Each board's vertical interrupt comes from its own raster (on the pixel
// clock) while it is on the video output, from a raster in core clocks
// (news_vtiming) while it is behind the scaler. A board changes from one to
// the other at the end of its vertical sync, where the other raster waits:
//
//   S_PARK  the board going to the video output (B) runs its own raster to
//           the end of its vsync and holds it there (park); the other's
//           core-clock raster is held there already
//   S_A     the board leaving the video output (A) takes its core-clock
//           raster as its own vsync ends; the video output shows B, held,
//           and the pixel clock is set for B
//   S_B     B's core-clock raster stops at its next vsync's end; once B's
//           raster is held there and the pixel clock is set, B goes on from
//           there on its own raster
//
// So each board takes one vsync a frame throughout; B's frame of the change
// is longer by the time its raster waits for the pixel clock. The scaler
// takes A's picture in its next vertical blanking (vbl) once it is whole:
// for the NWB-512's copy, after A's first frame behind the scaler; it
// takes that blanking's rising edge, or a time-out without HDMI.
`default_nettype none

module news_swap (
  input  logic       clk,
  input  logic       rst_n,      // the machine's reset: the setting is taken as it is
  input  logic       dual,       // both boards; steady
  input  logic       one_c,      // one board, the NWB-225A; steady
  input  logic       want_c,     // with both: the NWB-225A to HDMI, else the NWB-512

  input  logic       m_vs,       // the boards' own vsyncs, in clk
  input  logic       c_vs,
  input  logic       m_parked,   // their own rasters held at the end of the vsync
  input  logic       c_parked,
  output logic       m_park,
  output logic       c_park,
  output logic       m_ext,      // the board's vsync from its core-clock raster
  output logic       c_ext,

  input  logic       m_at,       // the core-clock rasters held at the end of the vsync
  input  logic       c_at,
  input  logic       m_xvs,      // the NWB-512's, its vsync
  output logic       m_hold,
  output logic       c_hold,

  input  logic       pix_ok,     // the pixel clock is as asked
  input  logic       vbl,        // HDMI's vertical blanking
  output logic       vid_c,      // the video output shows the NWB-225A
  output logic [1:0] fb_mode     // the scaler shows: 0 nothing, 1 the NWB-512's copy, 2 the NWB-225A
);

  localparam int TMO = 22;       // 42 ms

  typedef enum logic [1:0] {S_RUN, S_PARK, S_A, S_B} st_e;

  // Justification: (reg-a) the step, the setting in force, the board on
  // HDMI as the scaler has it, a change waiting for the scaler and whether
  // its picture is whole; (reg-c) A's own vsync, vbl and the NWB-512's
  // core-clock vsync, for their edges; clocks in S_B and towards the time-out.
  st_e        st;
  logic       cur_c, fb_c, fb_pend, fb_rdy, a_vs_q, vbl_q, xvs_q;
  logic [5:0] wait_n;
  logic [TMO-1:0] tmo;
  logic       a_m, a_vs, a_at, b_at, b_parked, a_go, b_go;

  // A is the NWB-512 when the NWB-225A is on HDMI now
  assign a_m      = cur_c;
  assign a_vs     = a_m ? m_vs : c_vs;
  assign a_at     = a_m ? m_at : c_at;
  assign b_at     = a_m ? c_at : m_at;
  assign b_parked = a_m ? c_parked : m_parked;
  assign a_go     = st == S_A && a_vs_q && !a_vs && a_at;
  assign b_go     = st == S_B && &wait_n && pix_ok && b_at && b_parked;

  always_ff @(posedge clk) begin
    a_vs_q <= a_vs;
    vbl_q  <= vbl;
    xvs_q  <= m_xvs;
  end

  always_ff @(posedge clk) begin
    if (!rst_n || !dual) begin
      st     <= S_RUN;
      cur_c  <= want_c;
      m_ext  <= dual && !want_c;
      c_ext  <= dual && want_c;
      m_park <= 1'b0;
      c_park <= 1'b0;
      vid_c  <= dual ? !want_c : one_c;
    end else begin
      unique case (st)
        S_RUN:   if (want_c != cur_c && !fb_pend) begin
                   st <= S_PARK;
                   if (a_m) c_park <= 1'b1; else m_park <= 1'b1;
                 end
        S_PARK:  if (b_parked && a_at) st <= S_A;
        S_A:     if (a_go) begin
                   if (a_m) m_ext <= 1'b1; else c_ext <= 1'b1;
                   vid_c <= a_m;
                   st    <= S_B;
                 end
        S_B:     if (b_go) begin
                   if (a_m) {c_ext, c_park} <= 2'b00; else {m_ext, m_park} <= 2'b00;
                   cur_c <= !cur_c;
                   st    <= S_RUN;
                 end
        default: st <= S_RUN;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (st != S_B)     wait_n <= '0;
    else if (!(&wait_n)) wait_n <= wait_n + 6'd1;
  end

  // a core-clock raster runs only for a board behind the scaler, and stops
  // for B in S_B
  assign m_hold = !m_ext || (st == S_B && !a_m);
  assign c_hold = !c_ext || (st == S_B && a_m);

  // ------------------------------------------------------------ the scaler
  always_ff @(posedge clk) begin
    if (!rst_n || !dual) begin
      fb_c    <= want_c;
      fb_pend <= 1'b0;
      fb_rdy  <= 1'b0;
    end else if (a_go) begin
      fb_pend <= 1'b1;
      fb_rdy  <= !a_m;
    end else if (fb_pend && !fb_rdy) begin
      if (m_xvs && !xvs_q) fb_rdy <= 1'b1;
    end else if (fb_pend && ((vbl && !vbl_q) || &tmo)) begin
      fb_c    <= !fb_c;
      fb_pend <= 1'b0;
    end
  end
  always_ff @(posedge clk) begin
    if (!(fb_pend && fb_rdy)) tmo <= '0;
    else                      tmo <= tmo + 1'b1;
  end
  always_ff @(posedge clk) fb_mode <= !dual ? 2'd0 : fb_c ? 2'd2 : 2'd1;

endmodule
`default_nettype wire
