#!/bin/sh
# Layout (GDS) and design rule check of finished blocks and of the chip ("top").  Runs inside the
# vg-pnr image.   usage: drc_all.sh <block> ...
# Blocks without a layout are skipped.  A result newer than its layout is kept, a GDS file if it is newer
# than the wires (.def) and the layouts of the cells in it.
# In a block the SRAM macros count as known: lib/*.drc.txt has their own check.  In the chip the
# blocks do.  Around and across known cells everything is checked.
# The complete layout of the chip has 4.6 GB, and writing it needs 10 GB of memory (MEM=10g).  The check works with
# out/vg_top.light.gds: all of the chip, but of the blocks only what the check looks at (see drc.py --own).
set -eu
B=${WORK:-/build}
LIGHT=60,19                                       # width of the edges in um, first of the upper layers
out=$B/drc
mkdir -p $out
for b in "$@"; do
  d=$B/blocks/$b
  if [ "$b" = top ]; then
    top=vg_top cells=$(ls "$B"/blocks/*/out/*.gds | grep -v '/vg_top\.' || true)
    known=$(for c in $cells; do basename "$c" .gds; done | tr '\n' '|')
    known="(${known%|})" own="--own $LIGHT"
  else
    top=$b cells="" known='vg_ram_.*' own=""
    for g in /sram/*.gds; do
      if grep -q "  $(basename "$g" .gds) " "$d/net.v"; then cells="$cells $g"; fi
    done
  fi
  def=$d/out/$top.def gds=$d/out/$top.gds
  [ -s "$def" ] || { echo "$b: no layout yet"; continue; }
  make_gds() {                                    # <file> [LIGHT=..]
    old=
    for f in "$def" $cells; do if [ ! -s "$1" ] || [ "$f" -nt "$1" ]; then old=1; fi; done
    [ -n "$old" ] || return 0
    part=$d/out/.$top.part.gds                    # gds.py writes in several steps
    # shellcheck disable=SC2086
    env ${2:+"$2"} python3 /scripts/gds.py "$def" "$part" "$top" $cells > "$out/$b.gds.log" 2>&1 ||
      { tail -5 "$out/$b.gds.log"; rm -f "$part"*; echo "$b: no layout, not enough memory?"; exit 1; }
    rm -f "$part".*
    mv "$part" "$1"
  }
  if [ "$b" = top ]; then
    full=$gds gds=$d/out/$top.light.gds
    make_gds "$gds" "LIGHT=$LIGHT"
  else
    full="" && make_gds "$gds"
  fi
  if [ -s "$out/$b.txt" ] && [ "$out/$b.txt" -nt "$gds" ]; then echo "$b: checked before"; head -1 "$out/$b.txt"
  else
    # shellcheck disable=SC2086
    python3 /scripts/drc.py "$gds" --out "$out/$b" --jobs "${THREADS:-4}" --known "$known" $own
  fi
  [ -z "$full" ] || make_gds "$full"
done
