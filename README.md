# mega65-keyboard-cpld

Program for the CPLD in the MEGA65 custom keyboard

## Build

Make sure to edit env.sh to reflect your lattice-diamond installation and
provide a license.dat!

Use `./build.sh` to build the binary and package it.

Use `./program.sh` to program the binary to the keyboard CPLD. Attention!
This requires you to hotwire a JTAG to the keyboard! The keyboard must not
be connected to the MEGA65 mainboard.

Use `./clean.sh` to remove files that where build. Also removes the archive!


## Keyboard type 3 (branch `type3`)

Besides the MK-I synchronous protocol (unchanged, works on every MEGA65)
this firmware speaks keyboard type 3: an asynchronous 2 Mb/s UART mode for
keyboard cables up to 3 m, used by the FPGA-DUT-Manager supervisor. The
protocol is specified in FPGA-DUT-Manager `docs/adrs/0014-keyboard-type3-async.md`
(issue 0046). OSCH runs at 24.18 MHz; the MK-I logic runs on a clock enable
at the old 12.09 MHz rate. Simulation (nvc) lives in FPGA-DUT-Manager:
`tb_megakey_mk1_compat` (MK-I identical to 2ed09bd), `tb_kbd_t3_host`,
`tb_kbd_phys_host`.
