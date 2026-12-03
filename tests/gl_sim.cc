// Gate-level simulation of the open-flow netlist (CXXRTL, built by
// tests/run_sim.sh from build_open/top.json with yosys' MachXO2 cell models;
// the OSCH is cut out and its clock driven from here).
//
// Same stimulus as tests/tb_type3_uart.vhd: OSCH at 24.18 MHz (first rising
// edge at 0, half period 20678 ps, detuned by TRIM_PPM exactly as
// tests/osch_sim.vhd does), KIO8 low, SCAN_IN all high, KEY_RESTORE high,
// and from 120 us the host's type-3 byte pairs on KIO9 at 2 Mb/s (sync
// pair 127/0, words 1..19 with data (37 w) mod 128, word 20 = 0, repeated).
//
// Writes every change of the outputs from 1 us on (time in fs, KIO10,
// SCAN_OUT(9:0), LED_CAPS, LED_SHIFT, B3 G3 R3 B2 G2 R2 B1 G1 R1 B0 G0 R0) in
// the format of the testbench's TRACE file, for comparison with the RTL,
// and checks the type-3 stream itself: 8N1 framing at 2 Mb/s, words 1..21
// in rotation, version word 1, the commit id at stream bits 96..127, mean
// bit time per rotation within 1 % of 500 ns.
//
// usage: gl_sim TRIM_PPM TRACE_FILE COMMIT_HEX END_US
#include DUT_H
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <string>
#include <vector>

using namespace cxxrtl_yosys;
typedef long long ll;

int main(int argc, char **argv) {
  if (argc != 5) {
    fprintf(stderr, "usage: %s TRIM_PPM TRACE_FILE COMMIT_HEX END_US\n", argv[0]);
    return 2;
  }
  const ll trim = atoll(argv[1]);
  FILE *tf = fopen(argv[2], "w");
  const uint32_t commit = strtoul(argv[3], nullptr, 16);
  const ll end_fs = atoll(argv[4]) * 1000000000LL;
  const ll HALF = 20678000LL + (20678000LL * trim) / 1000000LL;   // fs
  const ll TBIT = 500000000LL, HOST0 = 120000000000LL;            // fs

  std::vector<int> bits;
  auto byte = [&](int b) {
    bits.push_back(0);
    for (int i = 0; i < 8; i++) bits.push_back((b >> i) & 1);
    bits.push_back(1);
  };
  while ((ll)bits.size() * TBIT < end_fs) {
    byte(0x80 | 127); byte(0);
    for (int w = 1; w <= 19; w++) { byte(0x80 | w); byte((w * 37) % 128); }
    byte(0x80 | 20); byte(0);
  }

  cxxrtl_design::p_top__gl d;
  d.p_KIO8.set<bool>(false);
  d.p_SCAN__IN.set<unsigned>(0xff);
  d.p_KEY__RESTORE.set<bool>(true);
  d.p_KIO9.set<bool>(true);
  d.p_oscinst0__OSC.set<bool>(false);
  d.step();

  auto outputs = [&]() {
    std::string s;
    s += d.p_KIO10.get<bool>() ? '1' : '0';
    unsigned so = d.p_SCAN__OUT.get<unsigned>();
    for (int i = 9; i >= 0; i--) s += (so >> i) & 1 ? '1' : '0';
    bool l[14] = {d.p_LED__R0.get<bool>(), d.p_LED__G0.get<bool>(), d.p_LED__B0.get<bool>(),
                  d.p_LED__R1.get<bool>(), d.p_LED__G1.get<bool>(), d.p_LED__B1.get<bool>(),
                  d.p_LED__R2.get<bool>(), d.p_LED__G2.get<bool>(), d.p_LED__B2.get<bool>(),
                  d.p_LED__R3.get<bool>(), d.p_LED__G3.get<bool>(), d.p_LED__B3.get<bool>(),
                  d.p_LED__SHIFT.get<bool>(), d.p_LED__CAPS.get<bool>()};
    for (int i = 13; i >= 0; i--) s += l[i] ? '1' : '0';
    return s;
  };

  // events: clock edges every HALF from 0 (rising first), host bits at
  // HOST0 + k * TBIT; at equal times both change before evaluation
  std::vector<std::pair<ll, int>> k10;          // KIO10 edges
  std::string last;
  ll tc = 0, th = HOST0;
  int clk = 0;
  size_t hb = 0;
  bool traced = false;
  while (true) {
    ll t = tc < th ? tc : th;
    if (t > end_fs) break;
    if (th == t) {
      d.p_KIO9.set<bool>(hb < bits.size() ? bits[hb] : 1);
      hb++;
      th += TBIT;
    }
    if (tc == t) {
      clk ^= 1;
      d.p_oscinst0__OSC.set<bool>(clk);
      tc += HALF;
    }
    // a second step, so outputs computed from the flip-flops just committed
    // are up to date (CXXRTL evaluates the edge, commits, and may return
    // before re-evaluating combinational outputs)
    d.step();
    d.step();
    if (t >= 1000000000LL) {
      if (!traced) {             // state at 1 us, as the testbench's first line
        fprintf(tf, "%lld fs %s\n", 1000000000LL, outputs().c_str());
        last = outputs();
        traced = true;
      }
      std::string o = outputs();
      if (o != last) {
        fprintf(tf, "%lld fs %s\n", t, o.c_str());
        if (o[0] != last[0]) k10.push_back({t, o[0] - '0'});
        last = o;
      }
    }
  }
  fclose(tf);

  // type-3 stream on KIO10
  auto level = [&](ll t) {
    int l = 0;
    for (auto &e : k10) { if (e.first <= t) l = e.second; else break; }
    return l;
  };
  // KIO10 is low before type 3 (MK-I idle); entering type 3 it goes high
  // for one OSCH cycle (the idle transmitter) and then low: the start bit
  // of the first pair
  size_t i = 0;
  while (i < k10.size() && k10[i].second != 0) i++;
  if (i == k10.size()) { printf("no type-3 output\n"); return 1; }
  ll s = k10[i].first;
  int expect = 1, errors = 0, rotations = 0, got = 0, rot_ok = 0;
  ll rot_start = -1;
  std::vector<int> stream;
  double tmin = 1e9, tmax = 0;
  while (s + 21 * TBIT < k10.back().first) {
    int v[2];
    ll st[2] = {s, 0};
    for (int b = 0; b < 2; b++) {
      if (b == 1) {                 // data byte: start edge 10 bits on
        st[1] = -1;
        for (auto &e : k10) if (e.first > s + 9 * TBIT && e.second == 0) { st[1] = e.first; break; }
        if (st[1] < 0 || st[1] > s + 11 * TBIT) { printf("no data byte at %lld fs\n", s); return 1; }
      }
      if (level(st[b] + TBIT / 2) != 0) { printf("start bit at %lld fs\n", st[b]); errors++; }
      v[b] = 0;
      for (int k = 0; k < 8; k++) v[b] |= level(st[b] + TBIT * (k + 1) + TBIT / 2) << k;
      if (level(st[b] + 9 * TBIT + TBIT / 2) != 1) { printf("stop bit at %lld fs\n", st[b]); errors++; }
    }
    int w = v[0] & 0x7f;
    if (!(v[0] & 0x80) || (v[1] & 0x80)) { printf("bit 7 of the pair at %lld fs\n", s); errors++; }
    if (w != expect) { printf("word %d, expected %d\n", w, expect); errors++; }
    if (w == 1) {
      if (rot_start >= 0) {
        double tb = (double)(s - rot_start) / 420.0 / 1e6;   // ns
        if (tb < tmin) tmin = tb;
        if (tb > tmax) tmax = tb;
        if (tb < 495.0 || tb > 505.0) { printf("bit time %.3f ns\n", tb); errors++; }
        rotations++;
      }
      rot_start = s;
      stream.clear();
      got = 0;
    }
    if (w >= 1 && w <= 19 && got == w - 1) {
      for (int k = 0; k < 7; k++) stream.push_back((v[1] >> k) & 1);
      got = w;
    }
    if (w == 21) {
      if ((v[1] & 0x7f) != 1) { printf("version word %d\n", v[1] & 0x7f); errors++; }
      if (got == 19) {
        for (int k = 0; k < 32; k++)
          if (stream[96 + k] != (int)((commit >> k) & 1)) { printf("commit id bit %d\n", k); errors++; }
        rot_ok++;
      }
    }
    expect = w == 21 ? 1 : w + 1;
    // next pair: falling edge 20 bits on
    ll n = -1;
    for (auto &e : k10) if (e.first > s + 19 * TBIT && e.second == 0) { n = e.first; break; }
    if (n < 0 || n > s + 21 * TBIT) break;
    s = n;
  }
  printf("gate level (OSCH trim %lld ppm): %d rotations timed, mean bit time %.3f .. %.3f ns, "
         "commit id %08x in %d rotations, %d errors\n", trim, rotations, tmin, tmax, commit, rot_ok, errors);
  if (errors || rotations < 3 || rot_ok < 3) { printf("gate level FAILED\n"); return 1; }
  printf("gate level PASSED\n");
  return 0;
}
