#!/bin/bash
# Lint the whole core with Verilator, without the checks (as for synthesis) and with them.
cd "$(dirname "$0")" || exit 2
lint() {
  verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDPARAM -Wno-UNUSEDSIGNAL -Wno-VARHIDDEN "$@" -I. \
    $(cat files.f)
}
top=${1:-vg_top}
# full size and small one, at the same time; SYNCASYNCNET: the checks look at the reset in a clock
jobs=()
for size in "" -DVG_SMALL; do
  lint $size --top-module "$top" & jobs+=($!)
  lint $size --top-module "$top" --assert -DVG_ASSERT -Wno-SYNCASYNCNET & jobs+=($!)
done
bad=0
for j in "${jobs[@]}"; do wait "$j" || bad=1; done
[ $bad = 0 ] && echo "lint: clean, full size and small one"
exit $bad
