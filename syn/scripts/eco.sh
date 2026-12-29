#!/bin/sh
# Repair of a finished block that misses its timing by a little: eco.tcl makes some cells stronger, then the
# router connects them again, which takes a fraction of the time of the whole block.  All other wires stay or get
# their old route back (eco_keep.py).  Runs inside the
# vg-pnr image.   usage: eco.sh <block>, or eco.sh top for the chip
# With a file blocks/<block>/eco.txt eco.tcl is left out, and the changes are the ones in there (see eco_place.tcl).  The
# chip needs one.
# The layout from before stays in old_<date>.
set -eu
b=$1
d=/build/blocks/$b
top=$b
[ "$b" = top ] && top=vg_top
[ -s "$d/out/$top.lib" ] && [ -s "$d/out/final.odb" ] || { echo "$b: not finished, nothing to repair"; exit 1; }
export TOP=$top OUT=$d/out MAXLAYER=metal7 IO_BUDGET=$d/budget.tcl
MACROS=""
if [ "$b" = top ]; then
  [ -s "$d/eco.txt" ] || { echo "top: the changes have to be in $d/eco.txt"; exit 1; }
  MAXLAYER=metal10
  for l in /build/blocks/*/out/*.lib; do [ "$(basename "$l")" = vg_top.lib ] || MACROS="$MACROS ${l%.lib}"; done
else
  for l in /sram/*.lib; do
    if grep -q "  $(basename "$l" .lib) " "$d/net.v"; then MACROS="$MACROS ${l%.lib}"; fi
  done
fi
export MACROS
rm -rf "$OUT/eco"
for s in eco eco_place; do
  if [ $s = eco ] && [ -s "$d/eco.txt" ]; then
    mkdir -p "$OUT/eco"
    grep -v '^#' "$d/eco.txt" > "$OUT/eco/cells.txt"
    echo "$b: the changes of $d/eco.txt"
    continue
  fi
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
[ ! -e "$d/eco.txt" ] || mv "$d/eco.txt" "$old/eco"
touch "$OUT/groute.odb"
echo "$old" > "$OUT/before.txt"      # for eco_keep.py, which runs behind the router
echo "$b: the layout from before is in $old"
exec sh /scripts/pnr.sh "$b"
