#!/bin/sh
# Repair of a finished block that misses its timing by a little: eco.tcl makes some cells stronger, then the
# router connects them again, which takes a fraction of the time of the whole block.  Runs inside the
# vg-pnr image.   usage: eco.sh <block>
# The layout from before stays in old_<date>.
set -eu
b=$1
d=/build/blocks/$b
[ -s "$d/out/$b.lib" ] && [ -s "$d/out/final.odb" ] || { echo "$b: not finished, nothing to repair"; exit 1; }
export TOP=$b OUT=$d/out MAXLAYER=metal7 IO_BUDGET=$d/budget.tcl
MACROS=""
for l in /sram/*.lib; do
  if grep -q "  $(basename "$l" .lib) " "$d/net.v"; then MACROS="$MACROS ${l%.lib}"; fi
done
export MACROS
rm -rf "$OUT/eco"
for s in eco eco_place; do
  cp "/scripts/$s.tcl" /tmp
  echo "$b: $s.tcl, log $OUT/$s.log"
  openroad -exit -no_splash "/tmp/$s.tcl" > "$OUT/$s.log" 2>&1 || { tail -20 "$OUT/$s.log"; exit 1; }
  grep -hE '^===|^  .*->|longest move' "$OUT/$s.log"
  [ -s "$OUT/eco/cells.txt" ] || exit 0      # nothing to change
done
old=$d/old_$(date +%Y%m%d_%H%M%S)
mv "$OUT" "$old"
mkdir -p "$OUT"
mv "$old/eco/groute.odb" "$OUT"
cp -p "$old/groute.sdc" "$OUT"
touch "$OUT/groute.odb"
echo "$b: the layout from before is in $old"
exec sh /scripts/pnr.sh "$b"
