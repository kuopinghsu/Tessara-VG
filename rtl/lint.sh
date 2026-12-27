#!/bin/bash
# Lint the whole core with Verilator, without the checks (as for synthesis) and with them.
cd "$(dirname "$0")" || exit 2
lint() {
  verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDPARAM -Wno-UNUSEDSIGNAL -Wno-VARHIDDEN "$@" -I. \
    $(cat files.f)
}
top=${1:-vg_top}
# SYNCASYNCNET: the checks look at the reset in a clock
lint --top-module "$top" && lint --top-module "$top" --assert -DVG_ASSERT -Wno-SYNCASYNCNET && echo "lint: clean"
