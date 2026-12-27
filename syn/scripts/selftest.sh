#!/bin/sh
# Self-test of the flow on this computer: a small memory, one SRAM macro with some latches and gates, goes through
# all tools and scripts of a block: synthesis, place and route, timing, layout, design rules.  Runs inside the vg-pnr
# image.  Everything is in /build/selftest, every run starts anew, and the blocks of the chip stay as they are.
set -eu
export WORK=/build/selftest
b=unit d=$WORK/blocks/unit t0=$(date +%s)
rm -rf /build/selftest
mkdir -p "$d" $WORK/synth
echo "self-test on $(uname -m), $(nproc) processors, THREADS=${THREADS:-4}"

# 272 words of 32 bits: a macro with 256 words, 16 words of latches
python3 /scripts/synth.py --rtl /rtl/vg_rom_pkg.sv /rtl/vg_pkg.sv /ram/vg_sram_45.sv /ram/vg_ram_bb.sv --top vg_sram \
  --param W=32 D=272 --macros /sram/vg_ram_256x32.lib --work $WORK/synth --out $WORK/synth/out --jobs "${THREADS:-4}" \
  --recipes r1 --period "${PERIOD:-2.0}" > $WORK/synth.log 2>&1 || { tail -n 20 $WORK/synth.log; exit 1; }
echo "synthesis: $(grep '^total area' $WORK/synth.log)"
# names as partition.py makes them: no special characters
python3 - $WORK/synth/out/vg_sram.v "$d/net.v" $b <<'X'
import re, sys
s = re.sub(r'\\(\S+) ', lambda m: re.sub(r'\W', '_', m[1]) + ' ', open(sys.argv[1]).read())
open(sys.argv[2], 'w').write(re.sub(r'(?m)^module vg_sram\b', 'module ' + sys.argv[3], s))
X
: > "$d/static.txt"; : > "$d/quiet.txt"; : > "$d/budget.tcl"

# the SRAM below, the gates above it; the tool puts the ports anywhere
cat > "$d/fp.tcl" <<'X'
set die {0 0 260.30 250.60}
set core {5.70 5.60 254.60 245.00}
set density 0.45
set macros {}
foreach i [[ord::get_db_block] getInsts] {
  if {[[$i getMaster] isBlock]} { lappend macros [list [string map {\\ {}} [$i getName]] 12.92 15.40 R0] }
}
X
sh /scripts/pnr.sh $b > $WORK/pnr.log 2>&1 || { tail -n 20 $WORK/pnr.log; exit 1; }
echo "place and route: $(grep 'worst slack' $WORK/pnr.log | tail -n 2 | tr '\n' ' ')"
sh /scripts/drc_all.sh $b > $WORK/drc.log 2>&1 || { tail -n 20 $WORK/drc.log; exit 1; }
head -n 1 $WORK/drc/$b.txt

bad=0
grep -q ': 0 violations' $WORK/drc/$b.txt || { echo "design rules broken, see build/selftest/drc/$b.txt"; bad=1; }
grep 'worst slack' $WORK/pnr.log | tail -n 2 | grep -q -- ' -[0-9.]*[1-9]' && { echo "too slow"; bad=1; }
for f in def gds lef lib spef; do [ -s "$d/out/$b.$f" ] || { echo "$b.$f is missing"; bad=1; }; done
[ $bad = 0 ] || exit 1
echo "self-test: passed, $(($(date +%s) - t0)) s"
