-- Fixed stand-in for the generated src/version.vhdl (version.sh), so the
-- testbench can check the commit id in the keyboard's frame.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package version is
  constant git_version : unsigned(31 downto 0) := x"C0DE1234";
  constant git_date : unsigned(13 downto 0) := to_unsigned(2534, 14);
end version;
