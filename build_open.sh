#!/usr/bin/env bash
# Open-source build of the keyboard CPLD (LCMXO2-1200HC-5TG100C), no Diamond
# licence needed:
#   GHDL (VHDL -> Verilog) -> yosys synth_lattice -family xo2
#   -> nextpnr-machxo2 (megakey.lpf) -> ecppack --compress (.bit)
#   -> scripts/bit2jed.py (.jed for the configuration flash)
# then checks timing, the OSCH frequency and every pin against the lpf, and
# packages impl1/ like build.sh (Diamond): impl1/megakey_impl1.jed,
# impl1/megakey_impl1.bit, impl1/megakey_impl1.xcf (program.sh) in
# mega65-kbd-cpld-<version>-open.tgz.
#
# Toolchain: scripts/setup_toolchain.sh (once). Intermediate files and
# reports: build_open/. SEEDS="1 2 3" sets the nextpnr placement seeds tried.
set -euo pipefail
cd "$(dirname "$0")"
ROOT=$(pwd)
[[ -f toolchain/env.sh ]] && source toolchain/env.sh
PY=${PYTHON:-/usr/bin/python3}
DEVICE=LCMXO2-1200HC-5TG100C
PACKAGE=TQFP100
LPF=megakey.lpf
TOP=top
B=build_open
TRELLIS_DB=${TRELLIS_DB:-$(dirname "$(command -v ecppack)")/../share/trellis/database}

for t in ghdl yosys nextpnr-machxo2 ecppack ecpunpack; do
	command -v $t >/dev/null || { echo "$t not found: run scripts/setup_toolchain.sh" >&2; exit 1; }
done

rm -rf "$B" impl1
mkdir -p "$B/ghdl" impl1

./version.sh
VERSION=$(cat version.txt)

# OSCH frequency from the source (attribute on the instance; must agree with
# the simulation generic). GHDL drops the attribute, so it is set below.
FREQ=$(python3 -I scripts/open_flow_checks.py osch-freq src/top.vhd)
echo "OSCH NOM_FREQ = $FREQ MHz"

# ---- VHDL -> Verilog (GHDL) ------------------------------------------------
# top.vhd says 'library machxo2; use machxo2.all;' (Diamond's primitive
# library); its OSCH component is declared locally, so an empty library will
# do: GHDL leaves OSCH as a black box instance.
echo "package machxo2_open_flow_stub is end package;" > "$B/ghdl/machxo2_stub.vhd"
GHDL_OPTS=(--std=08 -fsynopsys --workdir="$B/ghdl" -P"$B/ghdl")
ghdl -a "${GHDL_OPTS[@]}" --work=machxo2 "$B/ghdl/machxo2_stub.vhd"
ghdl -a "${GHDL_OPTS[@]}" src/version.vhdl src/top.vhd
ghdl --synth "${GHDL_OPTS[@]}" --out=verilog $TOP > "$B/$TOP.v" 2> "$B/ghdl.log" || { cat "$B/ghdl.log"; exit 1; }

# ---- synthesis -------------------------------------------------------------
yosys -q -l "$B/yosys.log" -p "
	read_verilog $B/$TOP.v
	synth_lattice -family xo2 -top $TOP
	setparam -set NOM_FREQ \"$FREQ\" t:OSCH
	tee -o $B/synth_stat.txt stat
	write_json $B/$TOP.json"

# ---- place and route -------------------------------------------------------
# The heap placer occasionally fails to legalise one flip-flop for a given
# seed ("Unable to find legal placement"); try the next seed then. Fixed
# thread count so a seed always gives the same result.
ok=
for seed in ${SEEDS:-1 2 3 4 5}; do
	if nextpnr-machxo2 --device $DEVICE --json "$B/$TOP.json" --lpf $LPF \
		--seed "$seed" --threads 2 \
		--textcfg "$B/$TOP.config" --write "$B/routed.json" \
		--report "$B/report.json" -l "$B/nextpnr.log" -q; then
		ok=$seed
		break
	fi
	echo "nextpnr seed $seed failed, see $B/nextpnr.log" >&2
done
[[ -n $ok ]] || { echo "place and route failed for all seeds" >&2; exit 1; }
echo "place and route: seed $ok"

# ---- bitstream and JEDEC ---------------------------------------------------
ecppack --compress "$B/$TOP.config" --bit impl1/megakey_impl1.bit
$PY -I scripts/bit2jed.py impl1/megakey_impl1.bit impl1/megakey_impl1.jed \
	--device $DEVICE --design "megakey_impl1 ($VERSION)"

# ---- checks ----------------------------------------------------------------
ecpunpack impl1/megakey_impl1.bit "$B/readback.config" 2> "$B/ecpunpack.log"
{
	echo "MEGA65 keyboard CPLD, open-source build $VERSION ($DEVICE), nextpnr seed $ok"
	echo
	$PY -I scripts/open_flow_checks.py summary "$B/report.json" "$B/readback.config" "$FREQ"
	echo
	echo "yosys cells:"
	sed -n '/Number of cells/,/^$/p' "$B/synth_stat.txt"
} | tee "$B/summary.txt"
$PY -I scripts/open_flow_checks.py pins $LPF "$B/routed.json" impl1/megakey_impl1.bit \
	"$TRELLIS_DB" $PACKAGE 2>/dev/null | tee "$B/pins.txt"

# ---- package (same layout as build.sh) -------------------------------------
JCS=$(sed -n 's/^C\([0-9A-F]\{4\}\)\*.*/\1/p' impl1/megakey_impl1.jed | tr -d '\r')
FT=$(date -r impl1/megakey_impl1.jed '+%m/%d/%y %H:%M:%S')
sed -e "s|<JedecChecksum>[^<]*</JedecChecksum>|<JedecChecksum>0x${JCS,,}</JedecChecksum>|" \
	-e "s|<FileTime>[^<]*</FileTime>|<FileTime>$FT</FileTime>|" \
	megakey_impl1.xcf > impl1/megakey_impl1.xcf
cp "$B/summary.txt" impl1/megakey_impl1_open_summary.txt
cp "$B/pins.txt" impl1/megakey_impl1_open_pins.txt
cp "$B/nextpnr.log" impl1/megakey_impl1_open_nextpnr.log
tar zcf "mega65-kbd-cpld-$VERSION-open.tgz" impl1
echo
echo "built mega65-kbd-cpld-$VERSION-open.tgz:"
tar tzvf "mega65-kbd-cpld-$VERSION-open.tgz"
