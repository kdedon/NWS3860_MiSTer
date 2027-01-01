// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Keeps the DDRAM port whole over a framework RESET. From the second RESET
// on, the framework drops every command while RESET lasts and ends an open
// write burst with empty beats.
//
//   RUN --RESET--> HOLD --2^QB quiet clocks--> FILL --256 empty writes--> REST --> RUN
//
// RESET passes two flops here, as in the framework, which acts a clock
// later, so nothing new goes out once it drops commands. In HOLD the user
// sees busy; a read waiting at RESET is kept on the port until taken, and
// its words, which come after those still owed, are dropped. Reads under way
// end normally. FILL closes a burst the framework left open. REST sends the
// rest of a cut write burst, the user's own beats, as single writes. The
// user sees only a long busy.
// Any number of reads may be under way; words go to the user while owed.
`default_nettype none

module news_ddr_guard #(
  parameter int QB = 12
) (
  input  logic        clk,        // DDRAM_CLK
  input  logic        rst,        // power-up
  input  logic        reset_in,   // the framework's RESET

  output logic        u_busy,
  input  logic [7:0]  u_burstcnt,
  input  logic [28:0] u_addr,
  output logic        u_dout_ready,
  input  logic        u_rd,
  input  logic [7:0]  u_be,
  input  logic        u_we,

  input  logic        ddr_busy,
  output logic [7:0]  ddr_burstcnt,
  output logic [28:0] ddr_addr,
  input  logic        ddr_dout_ready,
  output logic        ddr_rd,
  output logic [7:0]  ddr_be,
  output logic        ddr_we
);

  typedef enum logic [1:0] {RUN, HOLD, FILL, REST} st_e;

  // Justification: (reg-c) RESET's synchronizer. (reg-a) the state, quiet
  // clocks, words owed, the open write burst (beats to come, next address),
  // the beats to send again, the read kept on the port.
  (* useioff = 0 *) (* PRESERVE *)
  (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
  logic [1:0]    rs;
  st_e           st;
  logic [QB-1:0] t;
  logic [11:0]   owe;
  logic [7:0]    wl, rl;
  logic [28:0]   wa, ra, ka;
  logic [7:0]    kb;
  logic          kr;

  logic r, run, took, u_acc;
  assign r     = rs[1];
  assign run   = st == RUN;
  assign took  = !ddr_busy;
  assign u_acc = !u_busy;

  always_comb begin
    ddr_rd       = 1'b0;
    ddr_we       = 1'b0;
    ddr_be       = 8'h00;
    ddr_addr     = ra;
    ddr_burstcnt = 8'd1;
    u_busy       = 1'b1;
    unique case (st)
      RUN: begin
        ddr_rd = u_rd; ddr_we = u_we; ddr_be = u_be; ddr_addr = u_addr; ddr_burstcnt = u_burstcnt;
        u_busy = ddr_busy || r;
      end
      HOLD: begin
        ddr_rd = kr; ddr_addr = ka; ddr_burstcnt = kb;
      end
      FILL: ddr_we = 1'b1;
      REST: begin
        ddr_we = u_we; ddr_be = u_be;
        u_busy = ddr_busy || r;
      end
      default: ;
    endcase
  end
  assign u_dout_ready = ddr_dout_ready && owe != 12'd0;

  always_ff @(posedge clk) rs <= {rs[0], reset_in};

  always_ff @(posedge clk) begin
    if (rst) owe <= 12'd0;
    else     owe <= owe + (run && u_acc && u_rd ? {4'd0, u_burstcnt} : 12'd0) - {11'd0, u_dout_ready};
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      st <= HOLD; t <= '0; wl <= 8'd0; rl <= 8'd0; kr <= 1'b0;
    end else begin
      unique case (st)
        RUN:
          if (r) begin
            // the command on the port now goes out once, unseen by the user
            st <= HOLD; t <= '0;
            kr <= u_rd && ddr_busy; ka <= u_addr; kb <= u_burstcnt;
            if (wl != 8'd0)                         begin rl <= wl; ra <= wa; end
            else if (u_we && u_burstcnt != 8'd1)    begin rl <= u_burstcnt; ra <= u_addr; end
            else                                    rl <= 8'd0;
          end else if (u_acc && u_we) begin
            if (wl == 8'd0) begin wl <= u_burstcnt - 8'd1; wa <= u_addr + 29'd1; end
            else            begin wl <= wl - 8'd1;         wa <= wa + 29'd1; end
          end
        HOLD: begin
          if (took) kr <= 1'b0;
          t <= r || kr || ddr_dout_ready ? '0 : t + 1'b1;
          if (&t) begin st <= FILL; t <= '0; wl <= 8'd0; end
        end
        FILL:
          if (r) begin st <= HOLD; t <= '0; end
          else if (took) begin
            t <= t + 1'b1;
            if (&t[7:0]) st <= rl != 8'd0 ? REST : RUN;
          end
        REST:
          if (r) begin st <= HOLD; t <= '0; end
          else if (u_acc && u_we) begin
            rl <= rl - 8'd1; ra <= ra + 29'd1;
            if (rl == 8'd1) st <= RUN;
          end
        default: st <= HOLD;
      endcase
    end
  end

endmodule

`default_nettype wire
