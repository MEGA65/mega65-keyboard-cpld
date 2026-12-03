-- tb_type3_uart: keyboard type 3 (async 2 Mb/s UART) frame timing of the
-- CPLD firmware (src/top.vhd) with its OSCH at NOM_FREQ (24.18 MHz),
-- run with tests/run_sim.sh (GHDL).
--
-- A host sends the type-3 byte pairs on KIO9 at exactly 2 Mb/s with KIO8
-- held low: the sync pair (address 127, data 0), words 1..19 with data
-- (37 w) mod 128 (the control frame: LED PWM values), word 20 = 0, repeated.
-- On KIO10 the testbench checks, for every byte pair the keyboard sends:
-- * 8N1 framing: start bit 0, stop bit 1, sampled at the middle of each
--   2 Mb/s bit; address byte (bit 7 = 1) then data byte (bit 7 = 0) back
--   to back, words in rotation 1..21;
-- * the bit time: over each rotation of 21 pairs (420 bits, back to back)
--   the mean bit time is within 1 % of 500 ns; and in every pair each edge
--   lies within one OSCH cycle of its ideal position k * l9 / 9 cycles
--   after the start edge (l9 = the auto-baud measurement of 9 host bit
--   times; the bit timer is a fractional accumulator, so single bits are a
--   cycle long or short but do not drift);
-- * the content: word 21 = protocol version 1, and the stream of words
--   1..19 carries the commit id of tests/version_sim.vhd at stream bits
--   96..127 (MK-I frame order).
-- Generic TRIM_PPM detunes the OSCH (the real one is +/-5.5 %): auto-baud
-- must still give 2 Mb/s within 1 %. TRACE names a file to which every
-- change of the outputs is written (time in fs, KIO10, SCAN_OUT, LEDs):
-- tests/run_sim.sh compares it with the open-flow netlist's
-- (tests/gl_sim.cc).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
library machxo2;
use machxo2.osch_sim_pkg.all;
use work.version.all;

entity tb_type3_uart is
  generic (TRIM_PPM : integer := 0; ROUNDS : positive := 3; TRACE : string := "");
end entity;

architecture tb of tb_type3_uart is
  constant T_BIT : time := 500 ns;              -- 2 Mb/s
  signal kio8 : std_logic := '0';
  signal kio9 : std_logic := '1';
  signal kio10 : std_logic;
  signal scan_out : std_logic_vector(9 downto 0);
  signal leds : std_logic_vector(13 downto 0);
  signal host_done, rx_done : boolean := false;
  -- RTL internals (not in the gate-level netlist)
  signal t3_p : std_logic := '0';
  signal l9_p : unsigned(7 downto 0) := (others => '0');
  signal ctrl_defined : boolean := false;
begin
  dut : entity work.top
    generic map (T3_TIMEOUT => 12_090)        -- 1 ms
    port map (KIO8 => kio8, KIO9 => kio9, KIO10 => kio10,
              SCAN_OUT => scan_out, SCAN_IN => (others => '1'), KEY_RESTORE => '1',
              LED_R0 => leds(0), LED_G0 => leds(1), LED_B0 => leds(2),
              LED_R1 => leds(3), LED_G1 => leds(4), LED_B1 => leds(5),
              LED_R2 => leds(6), LED_G2 => leds(7), LED_B2 => leds(8),
              LED_R3 => leds(9), LED_G3 => leds(10), LED_B3 => leds(11),
              LED_SHIFT => leds(12), LED_CAPS => leds(13));

  osch_trim_ppm <= TRIM_PPM;

  t3_p <= << signal .tb_type3_uart.dut.t3 : std_logic >>;
  l9_p <= << signal .tb_type3_uart.dut.l9 : unsigned(7 downto 0) >>;
  -- the control frame (LED PWM values) has no initial value in the RTL: the
  -- RGB LED outputs are only defined once the first one has been received
  -- (in the hardware and the netlist the flip-flops start at 0)
  ctrl_defined <= not is_x(std_logic_vector(<< signal .tb_type3_uart.dut.mega65_control_data :
                                               unsigned(127 downto 0) >>));

  trace_g : if TRACE /= "" generate
    trace_p : process
      file f : text open write_mode is TRACE;
      variable l : line;
      variable v : std_logic_vector(24 downto 0);
    begin
      wait for 1 us;                    -- after the first clock edges ('U' before)
      loop
        if ctrl_defined'event and ctrl_defined then
          write(l, "# control frame defined at " & time'image(now));
          writeline(f, l);
        end if;
        v := kio10 & scan_out & leds;
        write(l, time'image(now) & " " & to_string(v));
        writeline(f, l);
        exit when rx_done;
        wait on kio10, scan_out, leds, rx_done, ctrl_defined;
      end loop;
      wait;
    end process;
  end generate;

  host : process
    procedure send_byte(b : std_logic_vector(7 downto 0)) is
    begin
      kio9 <= '0';
      wait for T_BIT;
      for i in 0 to 7 loop
        kio9 <= b(i);
        wait for T_BIT;
      end loop;
      kio9 <= '1';
      wait for T_BIT;
    end procedure;
    procedure send_pair(a : natural; d : natural) is
    begin
      send_byte('1' & std_logic_vector(to_unsigned(a, 7)));
      send_byte('0' & std_logic_vector(to_unsigned(d, 7)));
    end procedure;
  begin
    wait for 120 us;                            -- KIO8 quiet (>= 64..85 us)
    while not rx_done loop
      send_pair(127, 0);                        -- sync pair (auto-baud)
      for w in 1 to 19 loop
        send_pair(w, (w * 37) mod 128);       -- LED PWM values (control frame)
      end loop;
      send_pair(20, 0);                         -- no lock LED override
    end loop;
    host_done <= true;
    wait;
  end process;

  rx : process
    -- 24.18 MHz period (detuned), plus 1 ns for rounding
    constant T_CYC : time := 41356 ps + (41356 ps * TRIM_PPM) / 1_000_000;
    type time_arr is array (natural range <>) of time;
    variable edges : time_arr(0 to 511);
    variable nedge : natural;
    variable t0, tr, t_first, tp : time := 0 ns;
    variable have_rot : boolean := false;
    variable byte_a, byte_d : std_logic_vector(7 downto 0);
    variable expect_w : natural := 0;
    variable stream : std_logic_vector(0 to 7 * 19 - 1);
    variable got_words : natural := 0;
    variable tb, tmin, tmax : time;
    variable lvl : std_logic;
    variable k : integer;
    variable rounds_done : natural := 0;
    variable pairs_ok, pairs_grid, nedges_ok, words_ok : natural := 0;

    -- receive one byte whose start bit began at ts; returns the data bits and
    -- records every edge of KIO10 until the middle of the stop bit
    procedure rx_byte(ts : time; b : out std_logic_vector(7 downto 0)) is
      variable v : std_logic_vector(7 downto 0);
      variable t_s : time;
    begin
      for i in 0 to 9 loop
        t_s := ts + i * T_BIT + T_BIT / 2;
        while now < t_s loop
          lvl := kio10;
          wait on kio10 for t_s - now;
          if kio10 /= lvl and nedge <= edges'high then
            edges(nedge) := now - t0;
            nedge := nedge + 1;
          end if;
        end loop;
        if i = 0 then
          assert kio10 = '0' report "start bit not 0 at " & time'image(now) severity failure;
        elsif i = 9 then
          assert kio10 = '1' report "stop bit not 1 at " & time'image(now) severity failure;
        else
          v(i - 1) := kio10;
        end if;
      end loop;
      b := v;
    end procedure;
  begin
    -- the first start bit begins with t3; KIO10 was already low (MK-I idle),
    -- so the first frame is taken from t3's rising edge, later ones from
    -- the falling edge of their start bit
    wait until t3_p = '1' for 1 ms;
    assert t3_p = '1' report "keyboard did not enter type 3" severity failure;
    report "type 3 at " & time'image(now) & ", auto-baud l9 = " & integer'image(to_integer(l9_p))
      & " cycles (nominal 9 bit times at 24.18 MHz: 108.8)";
    t0 := now;
    t_first := t0;
    tmin := 1 sec; tmax := 0 ns;
    loop
      nedge := 0;
      rx_byte(t0, byte_a);
      -- data byte: its start bit's falling edge 10 bits after t0
      wait until kio10 = '0' for 2 * T_BIT;
      assert kio10 = '0' report "no data byte after the address byte" severity failure;
      edges(nedge) := now - t0; nedge := nedge + 1;
      rx_byte(now, byte_d);
      assert byte_a(7) = '1' report "address byte bit 7 = 0" severity failure;
      assert byte_d(7) = '0' report "data byte bit 7 = 1" severity failure;
      k := to_integer(unsigned(byte_a(6 downto 0)));
      if expect_w /= 0 then
        assert k = expect_w report "word " & integer'image(k) & ", expected " &
          integer'image(expect_w) severity failure;
      end if;
      if k = 21 then
        assert byte_d(6 downto 0) = "0000001" report "version word" severity failure;
        expect_w := 1;
        if got_words = 19 then
          -- stream bits 96..127 = commit id, bit 0 first
          for i in 0 to 31 loop
            assert stream(96 + i) = git_version(i)
              report "commit id bit " & integer'image(i) & " in the word stream" severity failure;
          end loop;
          words_ok := words_ok + 1;
        end if;
        got_words := 0;
      else
        expect_w := k + 1;
        if k >= 1 and k <= 19 and got_words = k - 1 then
          stream(7 * (k - 1) to 7 * k - 1) := byte_d(0) & byte_d(1) & byte_d(2) & byte_d(3)
                                              & byte_d(4) & byte_d(5) & byte_d(6);
          got_words := k;
        end if;
      end if;
      -- next pair: the start bit's falling edge 20 bits after t0
      wait until kio10 = '0' for 2 * T_BIT;
      assert kio10 = '0' report "gap after a pair" severity failure;
      if k = 21 then
        -- a rotation (words 1..21 = 420 bits) ends here
        if have_rot then
          tb := (now - tr) / 420;
          if tb < tmin then tmin := tb; end if;
          if tb > tmax then tmax := tb; end if;
          assert tb > T_BIT * 99 / 100 and tb < T_BIT * 101 / 100
            report "bit time " & time'image(tb) & " not within 1 % of 500 ns" severity failure;
          rounds_done := rounds_done + 1;
        end if;
        have_rot := true;
        tr := now;
      end if;
      -- edges of this pair on its l9 grid (the first pair starts with t3,
      -- not with an edge: skipped; so is a pair during which auto-baud
      -- changed l9: the host's data bytes of value 0 are 9-bit low runs too,
      -- so l9 is re-measured at every pair and toggles by one cycle)
      if t0 /= t_first and l9_p'last_event > now - t0 then
        tp := (T_CYC * to_integer(l9_p)) / 9;
        edges(nedge) := now - t0; nedge := nedge + 1;   -- next start edge = bit 20
        for i in 0 to nedge - 1 loop
          k := (edges(i) + tp / 2) / tp;
          assert abs (edges(i) - k * tp) < T_CYC
            report "edge at bit " & integer'image(k) & " off by " &
                   time'image(edges(i) - k * tp) severity failure;
        end loop;
        nedges_ok := nedges_ok + nedge;
        pairs_grid := pairs_grid + 1;
      end if;
      pairs_ok := pairs_ok + 1;
      t0 := now;
      exit when rounds_done = ROUNDS;
    end loop;
    report "tb_type3_uart PASSED (OSCH trim " & integer'image(TRIM_PPM) & " ppm): " &
      integer'image(pairs_ok) & " pairs, " & integer'image(ROUNDS) & " rotations timed: mean bit time " &
      time'image(tmin) & " .. " & time'image(tmax) & ", " & integer'image(nedges_ok) &
      " edges in " & integer'image(pairs_grid) & " pairs within one OSCH cycle of their l9 bit grid; commit id in " & integer'image(words_ok) & " rotations";
    assert words_ok >= ROUNDS report "commit id not checked" severity failure;
    assert pairs_grid >= 10 report "too few pairs on a steady l9" severity failure;
    rx_done <= true;
    osch_stop <= true;
    wait;
  end process;
end architecture;
