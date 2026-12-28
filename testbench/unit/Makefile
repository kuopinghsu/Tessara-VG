# testbench/unit/Makefile - run the block-level tests, each against the C core's own functions.
#
#   make            all of them, side by side
#   make vg_fe      one of them (SEED=n: other random numbers, where the test supports it)
#   CONFIG=small    the small set of options in rtl/vg_pkg.sv
ROOT  := $(abspath ../..)
BUILD ?= $(ROOT)/build
SMALL := $(filter small,$(CONFIG))
S     := $(SMALL:%=_%)
FLAGS := $(if $(SMALL),-DVG_SMALL)
UNITS := vg_rst_sync unit_mul vg_fe vg_grad unit_ramp unit_color unit_tex unit_tiler unit_tiler_spill

all:
	@$(MAKE) -s -j3 $(UNITS)
$(filter-out unit_tiler_spill,$(UNITS)):
	@mkdir -p $(BUILD)/rtl; BUILD=$(BUILD) SEED=$(SEED) TAG=$(SMALL) ./build.sh $@ $(FLAGS) > $(BUILD)/rtl/unit_$@$S.log 2>&1; r=$$?; tail -n 2 $(BUILD)/rtl/unit_$@$S.log | sed 's/^/$@$S: /'; exit $$r
# the same with 64 edges on the chip: most shapes go through memory
unit_tiler_spill:
	@mkdir -p $(BUILD)/rtl; BUILD=$(BUILD) SEED=$(SEED) TAG=spill$S ./build.sh unit_tiler $(FLAGS) -GEAW=6 > $(BUILD)/rtl/unit_$@$S.log 2>&1; r=$$?; tail -n 2 $(BUILD)/rtl/unit_$@$S.log | sed 's/^/$@$S: /'; exit $$r
clean:
	rm -rf $(BUILD)/rtl/unit $(BUILD)/rtl/unit_*.log
.PHONY: all clean $(UNITS)
