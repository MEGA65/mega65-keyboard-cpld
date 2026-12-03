-- Simulation model of the MachXO2 internal oscillator OSCH, analysed into
-- library machxo2 (top.vhd: 'library machxo2; use machxo2.all;', with a
-- local OSCH component that binds to this entity). Simulation only.
--
-- NOM_FREQ is the frequency string of the primitive in MHz ("24.18").
-- osch_trim_ppm stretches the period (positive = slower) to model the
-- +/-5.5 % tolerance of the real oscillator; osch_stop ends the clock.
package osch_sim_pkg is
  signal osch_trim_ppm : integer := 0;
  signal osch_stop     : boolean := false;
end package;

library ieee;
use ieee.std_logic_1164.all;
use work.osch_sim_pkg.all;

entity OSCH is
  generic (NOM_FREQ : string := "2.08");
  port (STDBY : in std_logic; OSC : out std_logic := '0'; SEDSTDBY : out std_logic);
end entity;

architecture sim of OSCH is
  -- "24.18" -> 2418 (units of 10 kHz)
  function freq_10khz(s : string) return positive is
    variable v : natural := 0;
    variable frac : integer := -1;
  begin
    for i in s'range loop
      if s(i) = '.' then
        frac := 0;
      else
        v := v * 10 + character'pos(s(i)) - character'pos('0');
        if frac >= 0 then frac := frac + 1; end if;
      end if;
    end loop;
    for i in 1 to 2 - frac loop
      v := v * 10;
    end loop;
    return v;
  end function;
  -- half period in ps = 1e12 / (2 * f) = 5e7 / f[10 kHz]
  constant HALF_PS : positive := (50_000_000 + freq_10khz(NOM_FREQ) / 2) / freq_10khz(NOM_FREQ);
begin
  SEDSTDBY <= '0';
  process
    variable h : time;
  begin
    OSC <= '1';                       -- first rising edge at time 0
    wait for 0 ns;                    -- osch_trim_ppm from its first value
    while not osch_stop loop
      h := HALF_PS * 1 ps;
      h := h + (h * osch_trim_ppm) / 1_000_000;
      wait for h;
      OSC <= '0';
      wait for h;
      OSC <= '1';
    end loop;
    wait;
  end process;
end architecture;
