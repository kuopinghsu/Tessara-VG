# syn/Makefile - from RTL to layout in Nangate 45 nm / FreePDK45, everything in Docker.
#
# Two ways to use it, with the same targets, variables and results:
#   ./run.sh TARGET ..   Linux and macOS; on Windows: run.cmd TARGET ..   Needs only Docker: this file runs
#                        in the image vg-pnr, and one container does all steps
#   make TARGET ..       needs make, sed and awk as well: every step is a container of its own, with limits
#
#   make docker      build the image vg-pnr
#   make selftest    a small unit through all tools, some minutes       -> build/selftest
#   make ram         SRAM macros in lib/.  They are part of the repository: OpenRAM (image
#                    vg-openram) only runs if a file in lib/ is missing
#   make synth       gates: yosys + slang + ABC                         -> build/synth
#   make split       blocks of a size this computer can place, their positions, their share of
#                    the clock period                                   -> build/blocks
#                    Starts anew only if the netlist or these scripts have changed
#   make pnr         floorplan, placement, clock tree, routing: all blocks, then the chip.  Behind the
#                    placement every block gets a new share of the clock period (make budget)
#   make pnr-<b>     one block (names: build/blocks/list.txt), or  make pnr-top
#   make eco-<b>     repair of a finished block (or "top", the chip) that misses its timing by a little: stronger cells on the
#                    failing paths, and only their nets are routed again (GOAL: slack to reach, ns)
#   make sta         timing of the whole chip                           -> build/sta
#   make drc         design rules of all layouts                        -> build/drc
#   make report      timing, area, gate count, layout image             -> build/report
#   make all         all of these
#
# PERIOD    clock period, ns                       CPUS        processors for one step
# LAST      pnr stops behind this stage, without the chip
# MEM, NAME memory and name of the container of a step; run.sh and run.cmd take DOCKER_OPTS instead
# MODE      sta: groups (all gates, some blocks at a time), model (timing models of the blocks) or flat (all gates at
#           once, needs MEM=16g)
# JOBS      sta with MODE=groups: how many groups at once, each needs about 3 GB
# Every step starts where an interrupted run stopped; `make clean` removes build/, not lib/.
PERIOD  ?= 2.0
# four, or all if there are fewer: Docker does not start with more than the computer has
CPUS    ?= $(shell n=$$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4); if [ $$n -lt 4 ]; then echo $$n; else echo 4; fi)
MEM     ?= 4600m
DOCKER  ?= docker
ifdef VG_IMAGE
# In the image, started by run.sh or run.cmd: the steps run right here.  $(1) are variables for the script
SHELL   := sh
ROOT    :=
BUILD   := /build
LIB     := /sram
PNR      = env PERIOD=$(PERIOD) THREADS=$(CPUS) $(1)
else
ROOT    := $(abspath ..)
BUILD   ?= $(abspath build)
LIB     := $(abspath lib)
# Linux: the results belong to the user instead of root, and SELinux lets the container read the folders.  Docker
# without root (rootless) does the first by itself, and so does Docker Desktop on macOS and Windows.
ifeq ($(shell uname -s),Linux)
OWNER   := --security-opt label=disable $(if $(findstring rootless,$(shell $(DOCKER) info -f '{{.SecurityOptions}}' 2>/dev/null)),,--user $(shell id -u):$(shell id -g))
endif
RUN      = $(DOCKER) run --rm $(NAME:%=--name %) --network none --cpus $(CPUS) --memory $(MEM) $(OWNER) -e HOME=/tmp -e USER=vg \
           -v "$(ROOT)/rtl:/rtl:ro" -v "$(CURDIR)/ram:/ram:ro" -v "$(CURDIR)/scripts:/scripts:ro" -v "$(BUILD):/build" -v "$(LIB):/sram" \
           -e PERIOD=$(PERIOD) -e THREADS=$(CPUS)
PNR      = $(RUN) $(addprefix -e ,$(1)) vg-pnr
endif
# tia 0.60 -> tia; ras 0.60/2 -> ras1 ras2
BLOCKS  := $(shell awk '/^[a-z]/ && $$1 != "glue" && $$1 != "hub" {n = split($$2, u, "/"); if (n < 2) print $$1; else for (i = 1; i <= u[2]; i++) print $$1 i}' scripts/blocks.txt)
RAMS    := $(shell sed -n 's/^\(vg_ram_[0-9x]*\) .*/\1/p' ram/macros.txt)
# packages first; the SRAM model of the RTL is replaced by the wrapper for the macros
RTL     := /rtl/vg_rom_pkg.sv /rtl/vg_pkg.sv $(patsubst $(ROOT)/rtl/%,/rtl/%,$(filter-out %_pkg.sv %/vg_sram.sv,$(wildcard $(ROOT)/rtl/*.sv)))

all: docker ram synth split pnr sta drc report

docker:
ifdef VG_IMAGE
	@echo "this is the image vg-pnr"
else
	$(DOCKER) build --target pnr -t vg-pnr docker
endif

selftest:
	@mkdir -p $(BUILD)
	$(PNR) sh /scripts/selftest.sh

# files that are not there; the reports of the design rules are written last
RAMLESS := $(strip $(foreach r,$(RAMS),$(foreach e,gds lef lib v sp drc.txt,$(if $(wildcard lib/$(r).$(e)),,$(r).$(e)))))
ram:
ifneq ($(RAMLESS),)
	@echo "missing in lib/: $(RAMLESS)"
ifdef VG_IMAGE
	@echo "OpenRAM makes them: ./run.sh openram, on Windows run.cmd openram"; exit 1
else
	$(DOCKER) build --target openram -t vg-openram docker
	@mkdir -p $(BUILD)/openram lib
	$(RUN) -e JOBS=3 -e OUT=/build/openram vg-openram sh /ram/gen.sh
	$(MAKE) ram-views
endif
else
	@echo "SRAM macros: lib/ is complete, OpenRAM does not run"
endif
# the macros of OpenRAM (build/openram), corrected and checked -> lib/
ram-views:
	$(PNR) python3 /ram/views.py /build/openram /sram
	cp $(RAMS:%=$(BUILD)/openram/%.v) $(RAMS:%=$(BUILD)/openram/%.sp) lib/
	for r in $(RAMS); do $(PNR) python3 /scripts/drc.py /sram/$$r.gds --out /build/openram/$$r.drc --jobs $(CPUS) || exit 1; done
	cp $(RAMS:%=$(BUILD)/openram/%.drc.txt) lib/

synth: ram
	@mkdir -p $(BUILD)/synth/out
	$(PNR) python3 /scripts/synth.py --rtl $(RTL) /ram/vg_sram_45.sv /ram/vg_ram_bb.sv --top vg_top --period $(PERIOD) \
	  --macros $(RAMS:%=/sram/%.lib) --work /build/synth --out /build/synth/out --jobs $(CPUS) \
	  --recipes r1,s8,k8 --goal 0.45 $(SYNTHFLAGS)
	@echo "commit $$(git describe --always --dirty --exclude '*' 2>/dev/null || echo unknown)" > $(BUILD)/synth/rtl.txt   # for the report

# the timing models of whole units need more memory than a block; MEM=... on the command line wins
split-new budget: MEM = 8500m
# what the blocks depend on: a checksum, because synth writes the same netlist again.  "later" is only for budget.py
SPLITSUM = { echo $(PERIOD); cat $(BUILD)/synth/out/vg_top.v $(BUILD)/synth/out/static.txt $(addprefix scripts/,partition.py shortcut.py model.tcl blocks.txt floorplan.py); \
             grep -v '^later' scripts/chip.txt; } | cksum
split:
	@if [ "$$($(SPLITSUM))" = "$$(cat $(BUILD)/blocks/split.sum 2>/dev/null)" ]; then echo "blocks: nothing has changed, they stay"; else $(MAKE) split-new; fi
split-new:
	# Discard old layouts in place so Windows bind mounts can keep the blocks directory.
	@blocks="$(BUILD)/blocks"; \
	if [ -d "$$blocks" ] && [ ! -L "$$blocks" ]; then \
	  find "$$blocks" -mindepth 1 -delete; \
	elif [ -e "$$blocks" ] || [ -L "$$blocks" ]; then \
	  rm -f "$$blocks"; \
	fi
	$(PNR) python3 /scripts/partition.py --netlist /build/synth/out/vg_top.v --static /build/synth/out/static.txt \
	  --macros $(RAMS:%=/sram/%.lef) --out /build/blocks
	$(PNR) python3 /scripts/shortcut.py /build/blocks
	$(PNR) python3 /scripts/floorplan.py /build/blocks
	$(PNR) python3 /scripts/budget.py /build/blocks --jobs 3
	cp $(BUILD)/synth/rtl.txt $(BUILD)/blocks/rtl.txt
	$(SPLITSUM) > $(BUILD)/blocks/split.sum

# new shares of the clock period, from the blocks behind placement and repair
budget:
	$(PNR) python3 /scripts/budget.py /build/blocks --jobs 3 --placed

pnr:
ifeq ($(or $(LAST),route),route)
	$(MAKE) $(BLOCKS:%=pnr-%) LAST=opt
	$(MAKE) budget
	$(MAKE) $(BLOCKS:%=pnr-%)
	$(MAKE) pnr-top
else
	$(MAKE) $(BLOCKS:%=pnr-%)
endif
pnr-%:
	$(PNR) sh /scripts/pnr.sh $* $(LAST)

eco-%:
	$(call PNR,$(GOAL:%=GOAL=%)) sh /scripts/eco.sh $*

MODE    ?= model
JOBS    ?= 2
ifeq ($(MODE),groups)
sta:
	@mkdir -p $(BUILD)/sta
	$(call PNR,JOBS=$(JOBS)) python3 /scripts/sta_groups.py /build $(BLOCKS)
else
sta:
	@mkdir -p $(BUILD)/sta
	$(call PNR,MODE=$(MODE)) sh -c 'export BLOCKS="$(BLOCKS)"; cd /build/sta; [ ! -e $(MODE).txt ] || mv $(MODE).txt $(MODE).old; \
	  sta -no_splash -exit /scripts/sta.tcl > $(MODE).log 2>&1; r=$$?; \
	  grep -E "^===|^worst|^tns|Error" $(MODE).log; [ $$r = 0 ] || exit $$r; mv $(MODE).log $(MODE).txt'
endif

drc:
	$(PNR) sh /scripts/drc_all.sh $(BLOCKS) top

report:
	$(PNR) python3 /scripts/report.py --build /build --out /build/report --blocks $(BLOCKS)

clean:
	rm -rf $(BUILD)
.PHONY: all docker selftest ram ram-views synth split split-new budget pnr sta drc report clean
