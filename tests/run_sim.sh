#!/usr/bin/env bash
# Run the keyboard CPLD testbenches with GHDL (RTL, src/top.vhd):
#   tb_type3_uart at the nominal OSCH frequency and at both ends of its
#   +/-5.5 % tolerance. Work files in build_sim/.
# Gate level (when build_open/top.json exists, i.e. after ./build_open.sh):
# the open flow's synthesised netlist simulated with CXXRTL (yosys, g++;
# tests/gl_sim.cc) under the same stimulus, its type-3 stream checked, and
# every output change compared with the RTL's (GHDL, with the version
# package the build embedded, src/version.vhdl).
set -euo pipefail
cd "$(dirname "$0")/.."
W=build_sim
mkdir -p "$W"
O=(--std=08 -fsynopsys --workdir="$W" -P"$W")
ghdl -a "${O[@]}" --work=machxo2 tests/osch_sim.vhd
ghdl -a "${O[@]}" tests/version_sim.vhd src/top.vhd tests/tb_type3_uart.vhd
ghdl -e "${O[@]}" tb_type3_uart
fail=0
# OSCH 5.5 % slow (period +5.82 %) and 5.5 % fast (period -5.21 %)
for trim in 0 58200 -52100; do
	if ghdl -r "${O[@]}" tb_type3_uart -gTRIM_PPM=$trim --assert-level=error \
		--ieee-asserts=disable > "$W/tb_type3_uart_$trim.log" 2>&1; then
		grep -h "auto-baud\|PASSED" "$W/tb_type3_uart_$trim.log"
	else
		tail -20 "$W/tb_type3_uart_$trim.log"
		fail=1
	fi
done

# ---- gate level: the open flow's netlist, CXXRTL ---------------------------
if [[ ! -f build_open/top.json ]]; then
	echo "gate level: skipped (no build_open/top.json; run ./build_open.sh)"
else
	[[ -f toolchain/env.sh ]] && source toolchain/env.sh
	G=$W/gl
	mkdir -p "$G"
	# netlist -> CXXRTL: yosys' MachXO2 cell models flattened in, the OSCH
	# cut out and its output (the clock) made an input port
	yosys -q -l "$G/yosys.log" -p "
		read_json build_open/top.json
		read_verilog -lib +/lattice/cells_bb_xo2.v
		read_verilog -overwrite +/lattice/cells_sim_xo2.v
		hierarchy -top top
		flatten
		proc
		delete t:OSCH
		expose -input w:oscinst0_OSC
		opt_clean -purge
		rename top top_gl
		write_cxxrtl -header $G/top_gl.cc" > /dev/null 2> "$G/yosys.err"
	CXXRTL=$(yosys-config --datdir)/include/backends/cxxrtl/runtime
	g++ -std=c++14 -O1 -I"$CXXRTL" -I"$G" -DDUT_H='"top_gl.h"' tests/gl_sim.cc "$G/top_gl.cc" -o "$G/gl_sim"
	# the RTL with the version package the build embedded, tracing outputs
	R=$W/rtl_build_version
	mkdir -p "$R"
	RO=(--std=08 -fsynopsys --workdir="$R" -P"$R")
	ghdl -a "${RO[@]}" --work=machxo2 tests/osch_sim.vhd
	ghdl -a "${RO[@]}" src/version.vhdl src/top.vhd tests/tb_type3_uart.vhd
	ghdl -e "${RO[@]}" tb_type3_uart
	COMMIT=$(sed -n 's/.*git_version.*x"\([0-9a-fA-F]*\)".*/\1/p' src/version.vhdl)
	for trim in 0 58200 -52100; do
		ghdl -r "${RO[@]}" tb_type3_uart -gTRIM_PPM=$trim -gTRACE="$G/rtl_$trim.trace" \
			--assert-level=error --ieee-asserts=disable > "$G/rtl_$trim.log" 2>&1 ||
			{ tail -5 "$G/rtl_$trim.log"; fail=1; continue; }
		end_us=$(( $(tail -1 "$G/rtl_$trim.trace" | cut -d' ' -f1) / 1000000000 + 1 ))
		if "$G/gl_sim" $trim "$G/gl_$trim.trace" "$COMMIT" $end_us > "$G/gl_$trim.log"; then
			grep -h "gate level (" "$G/gl_$trim.log"
		else
			tail -5 "$G/gl_$trim.log"; fail=1
		fi
		python3 -I tests/compare_traces.py "$G/rtl_$trim.trace" "$G/gl_$trim.trace" || fail=1
	done
fi
[[ $fail -eq 0 ]] && echo "all testbenches passed"
exit $fail
