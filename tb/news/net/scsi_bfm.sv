// The SCSI chip as whole commands called from a bench: cmd selects a target,
// sends a command and moves the data as fast as the target goes. A machine
// reset ends the command; done tells.
`default_nettype none
module news_cxd1180 #(parameter int CLK_MHZ = 100) (
  input  wire        clk, rst_n, sel, we,
  input  wire  [2:0] addr,
  input  wire  [7:0] wd,
  output logic [7:0] rd,
  output logic       ack, irq, drq,
  input  wire        dack,
  input  wire  [7:0] dma_wd,
  output logic [7:0] dma_rd,
  output logic       o_rst, o_bsy, o_sel, o_atn, o_ack,
  output logic [7:0] o_db,
  input  wire        i_bsy, i_req, i_msg, i_cd, i_io,
  input  wire  [7:0] i_db
);
  initial begin {rd, irq, drq, dma_rd, o_rst, o_bsy, o_sel, o_atn, o_ack, o_db, ack} = '0; end
  always @(posedge clk) ack <= sel && !ack;

  logic [7:0] data [131072];
  task automatic cmd(input int id, input logic [7:0] cdb [10], input int n, output logic ok, output logic [7:0] status);
    int c, d, t; logic [7:0] b;
    c = 0; d = 0; t = 0; ok = 0; status = 8'hFF;
    o_db <= 8'(1 << id); o_sel <= 1; while (!i_bsy && t < 1000 && rst_n) begin @(posedge clk); t++; end
    o_sel <= 0; repeat (4) @(posedge clk);
    while (i_bsy && rst_n && t < 4000000) begin
      @(posedge clk); t++;
      if (i_req && rst_n) begin
        b = 0;
        case ({i_msg, i_cd, i_io})
          3'b010: begin b = cdb[c]; c++; end
          3'b000: begin b = data[d]; d++; end
          3'b001: begin data[d] = i_db; d++; end
          3'b011: status = i_db;
          default: ok = d == n;
        endcase
        o_db <= b; repeat (2) @(posedge clk); o_ack <= 1;
        while (i_req && rst_n) @(posedge clk);
        o_ack <= 0; @(posedge clk);
      end
    end
    {o_sel, o_ack, o_db} <= '0;
    if (!rst_n) ok = 0;
  endtask
endmodule
`default_nettype wire
