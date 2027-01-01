// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Sony DMAC 0266: moves bytes between a SCSI chip and 4 KB pages of memory.
//
//   00 control  1 enable, 2 to memory, 4 reset
//   04 status   R: 1 enable, 2 to memory, 8 SCSI interrupt, 10 count ran out
//   08 count    0C tag    10 offset in the page    14 map[tag], 15 bits
//
// Address = map[tag] * 4096 + offset. The offset wraps into the next tag;
// 512 KB at any offset takes 129 entries. The registers are 32 bits,
// big-endian, written a byte at a time.
//
// Memory is accessed in words: a word is read ahead and handed out as four
// bytes, or collected and written when it is full, the count ends, the SCSI
// chip interrupts or the channel is disabled. irq is held back until the
// last bytes are in memory.
//
// Past the end of the count, requests get zeros or are dropped until the
// SCSI chip interrupts: drivers end a short block this way.
//
//   drq      __/~~~~~~\______
//   dack     ______/~~\______   dma_wd valid with dack, dma_rd with drq
`default_nettype none

module news_dmac0266 (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        sel,
  input  logic        we,
  input  logic [4:0]  addr,
  input  logic [7:0]  wd,
  output logic [7:0]  rd,
  output logic        ack,

  input  logic        drq,
  output logic        dack,
  output logic [7:0]  dma_wd,
  input  logic [7:0]  dma_rd,
  input  logic        irq_in,
  output logic        irq,

  output logic        m_req,
  output logic        m_we,
  output logic [26:2] m_addr,
  output logic [3:0]  m_be,
  output logic [31:0] m_wdata,
  input  logic        m_ack,
  input  logic [31:0] m_rdata
);

  // Justification: (reg-a) programmed registers.
  logic        en, to_mem, tcz;
  logic [23:0] count;
  logic [7:0]  tag;
  logic [11:0] offs;
  logic [6:0]  map_hi;       // upper byte of a map entry until the lower one comes
  // Justification: (reg-a) the word being split or collected.
  logic [31:0] word;
  logic [3:0]  have;         // to memory: bytes collected
  logic        full;         // from memory: word holds the bytes at offs
  logic        stale;        // the read under way belongs to an ended transfer
  logic        map_ok;       // map_q follows tag
  logic        done;         // access served, sel still high

  (* ramstyle = "M10K, no_rw_check" *) logic [14:0] map [256];
  logic [14:0] map_q;

  logic        go, wr, map_we, ctl_we, last, take, give, flush, fetch;
  logic [1:0]  lane;         // 3 = bits 31:24

  assign go     = sel && !ack && !done;
  assign wr     = go && we;
  assign map_we = wr && addr == 5'h17;
  assign ctl_we = wr && addr == 5'h03;

  assign last  = count == 24'd0;
  assign lane  = ~offs[1:0];
  assign take  = en && to_mem && drq && !dack && (last ? !irq_in : (map_ok && !m_req && !have[0]));
  assign give  = en && !to_mem && drq && !dack && (last ? !irq_in : full);
  assign flush = have != 4'd0 && !m_req && (have[0] || last || irq_in || !en);
  assign fetch = en && !to_mem && !last && !full && have == 4'd0 && !m_req && map_ok;

  always_ff @(posedge clk) begin
    if (map_we) map[tag] <= {map_hi, wd};
    map_q <= map[tag];
  end

  always_ff @(posedge clk) begin
    ack    <= rst_n && go;
    done   <= rst_n && sel && (ack || done);
    map_ok <= !((take || give) && offs == 12'hFFF) && !(wr && addr[4:2] >= 3'd3) && !ctl_we;
    if (go) begin
      unique case (addr)
        5'h03:   rd <= {6'd0, to_mem, en};
        5'h07:   rd <= {3'd0, tcz, irq, 1'b0, to_mem, en};
        5'h09:   rd <= count[23:16];
        5'h0A:   rd <= count[15:8];
        5'h0B:   rd <= count[7:0];
        5'h0F:   rd <= tag;
        5'h12:   rd <= {4'd0, offs[11:8]};
        5'h13:   rd <= offs[7:0];
        5'h16:   rd <= {1'b0, map_q[14:8]};
        5'h17:   rd <= map_q[7:0];
        default: rd <= 8'h00;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      en     <= 1'b0;
      to_mem <= 1'b0;
      tcz    <= 1'b0;
      count  <= 24'd0;
      tag    <= 8'd0;
      offs   <= 12'd0;
      map_hi <= 7'd0;
    end else begin
      if ((take || give) && !last) begin
        count <= count - 24'd1;
        offs  <= offs + 12'd1;
        if (offs == 12'hFFF) tag <= tag + 8'd1;
        if (count == 24'd1)  tcz <= 1'b1;
      end
      if (wr) begin
        unique case (addr)
          5'h03: begin
            en     <= wd[0] && !wd[2];
            to_mem <= wd[1] && !wd[2];
            if (wd[2]) begin
              tcz   <= 1'b0;
              count <= 24'd0;
              tag   <= 8'd0;
              offs  <= 12'd0;
            end
          end
          5'h09: begin
            count[23:16] <= wd;
            tcz          <= 1'b0;
          end
          5'h0A:   count[15:8] <= wd;
          5'h0B:   count[7:0]  <= wd;
          5'h0F:   tag         <= wd;
          5'h12:   offs[11:8]  <= wd[3:0];
          5'h13:   offs[7:0]   <= wd;
          5'h16:   map_hi      <= wd[6:0];
          default: ;
        endcase
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      dack  <= 1'b0;
      have  <= 4'd0;
      full  <= 1'b0;
      stale <= 1'b0;
      m_req <= 1'b0;
      m_we  <= 1'b0;
      irq   <= 1'b0;
    end else begin
      dack <= take || give;
      irq  <= irq_in && have == 4'd0;

      if (take && !last) have[lane] <= 1'b1;
      if (give && lane == 2'd0) full <= 1'b0;
      if (!en || last)          full <= 1'b0;

      if (flush || fetch) begin
        m_req <= 1'b1;
        m_we  <= flush;
      end
      if (m_req && !m_we && (ctl_we || !en)) stale <= 1'b1;
      if (m_req && m_ack) begin
        m_req <= 1'b0;
        stale <= 1'b0;
        if (m_we) have <= 4'd0;
        else      full <= en && !stale && !ctl_we;
      end
    end
  end

  always_ff @(posedge clk) begin
    if ((take && !last) || fetch) m_addr <= {map_q, offs[11:2]};
    if (m_req && !m_we && m_ack)  word <= m_rdata;
    else if (take && !last)       word[8*lane +: 8] <= dma_rd;
    if (give)                     dma_wd <= last ? 8'h00 : word[8*lane +: 8];
  end

  assign m_be    = m_we ? have : 4'hF;
  assign m_wdata = word;

endmodule
`default_nettype wire
