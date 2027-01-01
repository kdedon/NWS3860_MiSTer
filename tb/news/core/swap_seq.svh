    // ------------------------------------------------------------ live swaps
    // Both boards, the one on HDMI changed while running at random points:
    // mid-frame, during Bt458 writes, during a burst of the copy, with a turn
    // changed near it, or asked for and taken back. Each board's vsync stays
    // one a frame; the first whole frame after each change is right on the
    // video output and behind the scaler; the memory ports keep their rules.
    @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 0; dual <= 2'd1; hdmi <= 0; rot <= 0;
    repeat (20) @(posedge clk);
    @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
    bt_write(0, 256);
    ck("swap: the Bt458 written", bt_wr_n >= 256, 1);
    wait (hold_t == 0);
    ck("before the swaps: DDR3 rules", ddr_bad, 0);
    ck("before the swaps: SDRAM requests", mem_bad, 0);
    ddr_bad = 0; mem_bad = 0; bv_bad = 0; fbm_bad = 0; fbm_n = 0; cp_bad = 0; fw_bad = 0; fw_n = 0; hd_bad = 0; hd_n = 0;
    pf_bad = 0; pf_n = 0; po_bad = 0; po_n = 0;
    bv_on = 1;
    bl_n = 0;
    for (int i = 0; i < 12; i++) begin
      int kind, t, sw0;
      kind = i < 5 ? i : i >= 10 ? 5 : $urandom_range(0, 4);
      sw0 = fw_n;
      // every other swap, a PLL slower than B's wait for its raster
      hold_len = i % 2 == 1 ? $urandom_range(600000, 900000) : 100000;
      repeat ($urandom_range(1, 1700000)) @(posedge clk);
      case (kind)
        1: begin      // amid Bt458 writes
          fork
            bt_write($urandom_range(0, 255), $urandom_range(4, 40));
            begin repeat ($urandom_range(1, 2000)) @(posedge clk); hdmi <= !hdmi; end
          join
        end
        2: begin      // amid a burst of the copy
          if (fb_mode == 2'd1) @(posedge clk iff mf_we && cp_beat == 1);
          hdmi <= !hdmi;
        end
        3: begin      // with a turn, before or after
          t = $urandom_range(0, 1500000);
          if ($urandom_range(0, 1) == 1) begin rot <= 2'((rot + $urandom_range(1, 2)) % 3); repeat (t) @(posedge clk); hdmi <= !hdmi; end
          else begin hdmi <= !hdmi; repeat (t) @(posedge clk); rot <= 2'((rot + $urandom_range(1, 2)) % 3); end
        end
        4: begin      // asked for, then taken back: it is done, and undone
          hdmi <= !hdmi; repeat ($urandom_range(1, 3000000)) @(posedge clk); hdmi <= !hdmi;
        end
        5: begin      // the NWB-225A to the video output, asked for in its blanking before its vsync ends,
                      // its picture drawn anew while it was behind the scaler
          if (hdmi) begin
            wait (!u_core.u_swap.fb_pend && u_core.u_swap.st == 2'd0);
            fd_gen = !fd_gen;
            // past its last line, whose number takes a line to cross, and before the end
            // of its vsync, where it parks: line 0 is shown next
            @(posedge clk iff u_core.u_fbc.u_scan.vc >= 12'd1025 && u_core.u_fbc.u_scan.vc < 12'd1029);
            bl_n++; $display("  swap %0d: the NWB-225A asked for at its line %0d, %0t", i, u_core.u_fbc.u_scan.vc, $time);
          end
          hdmi <= !hdmi;
        end
        default: hdmi <= !hdmi;
      endcase
      n = 0;
      while (!(u_core.u_swap.st == 2'd0 && u_core.u_swap.cur_c == hdmi && !u_core.u_swap.fb_pend && fw_n > sw0) && n < 30000000) begin
        @(posedge clk); n++;
      end
      repeat (2) @(posedge clk);
      ck($sformatf("swap %0d (%0d): done", i, kind), n < 30000000, 1);
      ck($sformatf("swap %0d: video output", i), vid_color, !hdmi);
      ck($sformatf("swap %0d: scaler", i), fb_mode, hdmi ? 2'd2 : 2'd1);
      $display("  swap %0d (%0d) to the %s on HDMI, turn %0d: %0d clocks", i, kind, hdmi ? "NWB-225A" : "NWB-512", rot_on, n);
    end
    repeat (4000000) @(posedge clk);
    bv_on = 0; hold_len = 100000;
    ck("swaps: DDR3 rules", ddr_bad, 0);
    ck("swaps: SDRAM requests", mem_bad, 0);
    ck("swaps: vsyncs too close or too far apart", bv_bad, 0);
    ck("swaps: scaler changed outside its blanking", fbm_bad, 0);
    ck("swaps: first frames wrong", fw_bad, 0);
    ck("swaps: behind the scaler wrong", hd_bad, 0);
    ck("swaps: copied beats wrong", cp_bad, 0);
    ck("swaps: a board on again after its hold wrong", pf_bad, 0);
    ck("swaps: a board on its own raster before the pixel clock", po_bad, 0);
    ck("swaps: boards on again", pf_n >= 12 && po_n >= 12, 1);
    ck("swaps: the NWB-225A asked for in its blanking", bl_n >= 1, 1);
    ck("swaps: scaler changes", fbm_n >= 10, 1);
    ck("swaps: scaler checks", hd_n >= 10, 1);
    $display("  swaps: vsyncs NWB-512 %0d, %0d to %0d clocks apart; NWB-225A %0d, %0d to %0d; first frames %0d (%0d with Bt458 writes); on again %0d",
             bv_n[0], bv_lo[0], bv_hi[0], bv_n[1], bv_lo[1], bv_hi[1], fw_n, fw_dirty, pf_n);
    @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 0; dual <= 0; hdmi <= 0; rot <= 0; repeat (20) @(posedge clk);
    @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
