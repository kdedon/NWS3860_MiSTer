-- The scaler in frame buffer mode, 8 bits a pixel, 2560 x NL at 1:1: every
-- pixel shown comes from its own source column, through palette entries
-- 0-255 left of column 1280 and 256-511 from there on. Byte (x, y) of the
-- picture is (x + 3 y + 77 (x / 256)) mod 256, so columns 256 apart differ;
-- entry e is R = e mod 256, G = 33 + 80 for the upper half, B = C5.
LIBRARY ieee;
USE ieee.std_logic_1164.ALL;
USE ieee.numeric_std.ALL;

ENTITY tb_ascal_pal IS
	GENERIC (OHRES : natural := 2560; FRAMES : natural := 4; SEED : natural := 1);
END ENTITY;

ARCHITECTURE sim OF tb_ascal_pal IS
	CONSTANT W      : natural := 2560;
	CONSTANT NL     : natural := 6;
	CONSTANT STRIDE : natural := 4096;
	CONSTANT BASE   : natural := 16#31000000#;

	SIGNAL o_clk, avl_clk, i_clk, pal_clk : std_logic := '0';
	SIGNAL reset_na : std_logic := '0';
	SIGNAL o_r, o_g, o_b : unsigned(7 DOWNTO 0);
	SIGNAL o_hs, o_vs, o_de, o_vbl, o_brd : std_logic;
	SIGNAL pal_a  : unsigned(8 DOWNTO 0) := (OTHERS => '0');
	SIGNAL pal_dw : unsigned(23 DOWNTO 0) := (OTHERS => '0');
	SIGNAL pal_wr : std_logic := '0';
	SIGNAL pal_done : boolean := false;

	SIGNAL avl_wait, avl_valid, avl_rd : std_logic := '0';
	SIGNAL avl_rdata : std_logic_vector(127 DOWNTO 0) := (OTHERS => '0');
	SIGNAL avl_addr : std_logic_vector(27 DOWNTO 0);
	SIGNAL avl_burst : std_logic_vector(7 DOWNTO 0);
	SIGNAL done : boolean := false;

	FUNCTION pix(a : natural) RETURN natural IS
		VARIABLE off, x, y : natural;
	BEGIN
		IF a < BASE THEN RETURN 16#EE#; END IF;
		off := a - BASE; y := off / STRIDE; x := off MOD STRIDE;
		RETURN (x + 3 * y + 77 * (x / 256)) MOD 256;
	END FUNCTION;
BEGIN
	o_clk   <= NOT o_clk AFTER 2.758 ns WHEN NOT done;   -- 181.25 MHz
	avl_clk <= NOT avl_clk AFTER 5 ns WHEN NOT done;
	i_clk   <= NOT i_clk AFTER 6 ns WHEN NOT done;
	pal_clk <= NOT pal_clk AFTER 5 ns WHEN NOT done;

	PalLoad: PROCESS
	BEGIN
		WAIT UNTIL rising_edge(pal_clk);
		FOR e IN 0 TO 511 LOOP
			pal_a  <= to_unsigned(e, 9);
			pal_dw <= to_unsigned(e MOD 256, 8) & to_unsigned(16#33# + 16#80# * (e / 256), 8) & x"C5";
			pal_wr <= '1';
			WAIT UNTIL rising_edge(pal_clk);
		END LOOP;
		pal_wr <= '0';
		pal_done <= true;
		WAIT;
	END PROCESS;

	reset_na <= '1' AFTER 200 ns;

	-- Avalon: bursts in order, waits and gaps from an LFSR
	Mem: PROCESS
		TYPE burst_t IS RECORD a : natural; n : natural; END RECORD;
		TYPE q_t IS ARRAY (0 TO 15) OF burst_t;
		VARIABLE q : q_t;
		VARIABLE qn : natural := 0;
		VARIABLE lfsr : unsigned(15 DOWNTO 0) := to_unsigned(16#ACE1# + SEED, 16);
		VARIABLE d : std_logic_vector(127 DOWNTO 0);
		VARIABLE delay : natural := 0;
	BEGIN
		WAIT UNTIL rising_edge(avl_clk);
		lfsr := lfsr(14 DOWNTO 0) & (lfsr(15) XOR lfsr(13) XOR lfsr(12) XOR lfsr(10));
		IF avl_rd = '1' AND avl_wait = '0' THEN
			ASSERT qn < 16 REPORT "too many reads" SEVERITY failure;
			q(qn) := (a => to_integer(unsigned(avl_addr)) * 16, n => to_integer(unsigned(avl_burst)));
			qn := qn + 1;
			IF qn = 1 THEN delay := 8 + to_integer(lfsr(3 DOWNTO 0)); END IF;
		END IF;
		avl_wait  <= lfsr(4) AND lfsr(7);
		avl_valid <= '0';
		IF qn > 0 THEN
			IF delay > 0 THEN delay := delay - 1;
			ELSIF lfsr(9 DOWNTO 8) /= "00" THEN
				FOR k IN 0 TO 15 LOOP
					d(8 * k + 7 DOWNTO 8 * k) := std_logic_vector(to_unsigned(pix(q(0).a + k), 8));
				END LOOP;
				avl_rdata <= d;
				avl_valid <= '1';
				q(0).a := q(0).a + 16;
				q(0).n := q(0).n - 1;
				IF q(0).n = 0 THEN
					FOR i IN 0 TO 14 LOOP q(i) := q(i + 1); END LOOP;
					qn := qn - 1;
				END IF;
			END IF;
		END IF;
	END PROCESS;

	Check: PROCESS
		VARIABLE x, y, frame, bad, shown, sx, idx : integer := 0;
		VARIABLE de_q, vs_q : std_logic := '0';
		VARIABLE hi_seen, lo_seen : natural := 0;
		VARIABLE off : integer := -9999;
	BEGIN
		WAIT UNTIL rising_edge(o_clk);
		IF o_vs = '1' AND vs_q = '0' THEN
			frame := frame + 1; y := 0;
			IF frame = FRAMES + 2 THEN
				IF bad = 0 AND shown = W * NL * FRAMES AND lo_seen > 0 AND hi_seen > 0 THEN
					REPORT "PASS " & integer'image(shown) & " pixels, " & integer'image(lo_seen) & " left and " &
					       integer'image(hi_seen) & " right of column 1280" SEVERITY note;
				ELSE
					REPORT "FAIL " & integer'image(bad) & " wrong of " & integer'image(shown) SEVERITY failure;
				END IF;
				done <= true; WAIT;
			END IF;
		END IF;
		IF o_de = '1' AND de_q = '0' THEN x := 0; END IF;
		IF o_de = '1' AND frame >= 2 THEN
			shown := shown + 1;
			IF o_b /= x"C5" OR (o_g /= x"33" AND o_g /= x"B3") THEN
				IF bad < 10 THEN REPORT "pixel " & integer'image(x) & "," & integer'image(y) & ": not a palette color" SEVERITY warning; END IF;
				bad := bad + 1;
			ELSE
				sx := x;
				idx := (x + 3 * y + 77 * (x / 256)) MOD 256;
				IF to_integer(o_r) /= idx THEN
					IF bad < 10 THEN REPORT "pixel " & integer'image(x) & "," & integer'image(y) & " shows " & integer'image(to_integer(o_r)) & ", not " & integer'image(idx) SEVERITY warning; END IF;
					bad := bad + 1;
				ELSIF (o_g = x"B3") /= (sx >= 1280) THEN
					IF bad < 10 THEN REPORT "pixel " & integer'image(x) & "," & integer'image(y) & ": wrong palette half" SEVERITY warning; END IF;
					bad := bad + 1;
				ELSIF o_g = x"B3" THEN hi_seen := hi_seen + 1;
				ELSE lo_seen := lo_seen + 1;
				END IF;
			END IF;
			x := x + 1;
		END IF;
		IF o_de = '0' AND de_q = '1' THEN y := y + 1; END IF;
		de_q := o_de; vs_q := o_vs;
	END PROCESS;

	dut: ENTITY work.ascal
		GENERIC MAP (RAMBASE => x"20000000", RAMSIZE => x"00800000", FRAC => 8, OHRES => OHRES, N_DW => 128, N_AW => 28)
		PORT MAP (
			i_r => x"00", i_g => x"00", i_b => x"00", i_hs => '0', i_vs => '0', i_fl => '0', i_de => '0', i_ce => '0', i_clk => i_clk,
			o_r => o_r, o_g => o_g, o_b => o_b, o_hs => o_hs, o_vs => o_vs, o_de => o_de, o_vbl => o_vbl, o_brd => o_brd,
			o_ce => '1', o_clk => o_clk,
			o_fb_ena => '1', o_fb_hsize => W, o_fb_vsize => NL, o_fb_format => "000011",
			o_fb_base => to_unsigned(BASE, 32), o_fb_stride => to_unsigned(STRIDE, 14),
			pal1_clk => '0', pal1_dw => (OTHERS => '0'), pal1_a => (OTHERS => '0'), pal1_wr => '0',
			pal_n => '1', pal2_clk => pal_clk, pal2_dw => pal_dw, pal2_a => pal_a, pal2_wr => pal_wr,
			o_lltune => OPEN, iauto => '1', himin => 0, himax => 0, vimin => 0, vimax => 0, i_hdmax => OPEN, i_vdmax => OPEN,
			run => '1', freeze => '0', mode => "00000", bob_deint => '0',
			htotal => 2720, hsstart => 2608, hsend => 2640, hdisp => W, hmin => 0, hmax => W - 1,
			vtotal => NL + 10, vsstart => NL + 3, vsend => NL + 5, vdisp => NL, vmin => 0, vmax => NL - 1,
			vrr => '0', vrrmax => 0, swblack => '0', format => "01",
			poly_clk => '0', poly_dw => (OTHERS => '0'), poly_a => (OTHERS => '0'), poly_wr => '0',
			avl_clk => avl_clk, avl_waitrequest => avl_wait, avl_readdata => avl_rdata, avl_readdatavalid => avl_valid,
			avl_burstcount => avl_burst, avl_writedata => OPEN, avl_address => avl_addr, avl_write => OPEN,
			avl_read => avl_rd, avl_byteenable => OPEN,
			reset_na => reset_na);
END ARCHITECTURE;
