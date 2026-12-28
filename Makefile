# Tessara-VG – Top-level Makefile
# Run make help for the target list.

.PHONY: cts-setup cmodel-gen cmodel-compare cmodel-report cmodel-all cts rtl-test rtl-cts rtl-format rtl-check rtl-configs rtl-sizes rtl-ddr5 rtl-ramulator rtl-tiles rtl-freetype freetype tiger datasheet clean help

cts-setup:
	@sh sw/scripts/cts_setup.sh

cmodel-gen:
	$(MAKE) -C sw/cmodel gen

cmodel-compare:
	$(MAKE) -C sw/cmodel compare

cmodel-report:
	$(MAKE) -C sw/cmodel report

cmodel-all cts:
	$(MAKE) -C sw/cmodel cts

# CTS on the SystemVerilog core (Verilator), compared byte for byte with the C model
# BATCH=16: the operations overlap, up to 16 in one command list
BATCH ?= 0
# TILED=1: the RTL has all its buffers in the tiled memory layout, 2: a random choice of them
TILED ?= 0
export TILED
# CONFIG=small: the small set of options in rtl/vg_pkg.sv, for every target with rtl- and for tiger
CONFIG ?= full
export CONFIG
RTLJ = -j$(shell sysctl -n hw.ncpu 2>/dev/null || nproc)
rtl-test:
	@$(MAKE) -s $(RTLJ) -C testbench/cosim test TEST="$(TEST)" CFG="$(CFG)" BATCH=$(BATCH)

rtl-cts:
	@$(MAKE) -s $(RTLJ) -C testbench/cosim cts TEST="$(TEST)" CFG="$(CFG)" BATCH=$(BATCH)

# VERIBLE_FORMAT=/path/to/verible-verilog-format if it isn't in PATH
VERIBLE_FORMAT ?= $(firstword $(shell command -v verible-verilog-format) $(wildcard $(HOME)/opt/verible/bin/verible-verilog-format) verible-verilog-format)
rtl-format:
	$(VERIBLE_FORMAT) --flagfile=.verible-format.flags --failsafe_success=false --inplace $(wildcard rtl/*.sv)

rtl-check:
	rtl/lint.sh
	$(MAKE) -C testbench/unit
	$(MAKE) -s $(RTLJ) -C testbench/cosim ddr5_test
	$(MAKE) -s $(RTLJ) -C testbench/cosim examples
	$(MAKE) -s $(RTLJ) -C testbench/cosim fuzz
	$(MAKE) -s $(RTLJ) -C testbench/cosim shapes
	$(MAKE) -s $(RTLJ) -C testbench/cosim scenes
	$(MAKE) -s $(RTLJ) -C testbench/cosim overlap
	$(MAKE) -s $(RTLJ) -C testbench/cosim tiled

# The same program on all three; pictures in build/tiger
SIZE ?= 512
tiger:
	@$(MAKE) -s $(RTLJ) -C testbench/cosim tiger SIZE="$(SIZE)"

# FreeType adapter (sw/driver/vg_ft.h); FT_CFLAGS, FT_LIBS and FONT: see sw/examples/freetype/freetype.mk
freetype:
	@$(MAKE) -C sw/examples freetype
rtl-freetype:
	@$(MAKE) -s $(RTLJ) -C testbench/cosim freetype

# DDR5 memory behind the AXI master of the RTL (testbench/cosim/ddr5.h)
rtl-ddr5:
	@$(MAKE) -s $(RTLJ) -C testbench/cosim ddr5

# The same with Ramulator 2 in DIR; RAMULATOR=DIR is needed only the first time
rtl-ramulator:
	@$(MAKE) -s $(RTLJ) -C testbench/cosim ramulator $(if $(RAMULATOR),RAMULATOR="$(abspath $(RAMULATOR))")

# Pictures cut into tiles of other shapes than those of the core, as the memory sees them
rtl-tiles:
	@$(MAKE) -s $(RTLJ) -C testbench/cosim $(if $(RAMULATOR),tiles_ramulator RAMULATOR="$(abspath $(RAMULATOR))",tiles)

rtl-configs:
	@$(MAKE) -s -C testbench/cosim configs

# Benchmark: the full size against the small one
rtl-sizes:
	@$(MAKE) -s $(RTLJ) -C testbench/cosim sizes

# Run the synthesis flow in Docker using the same entry points as syn/README.md.
ifeq ($(OS),Windows_NT)
SYN_RUN = cmd /d /c syn\run.cmd
else
SYN_RUN = sh syn/run.sh
endif
SYN_VARS := PERIOD CPUS LAST GOAL MODE JOBS SYNTHFLAGS
SYN_ARGS = $(foreach var,$(filter $(SYN_VARS),$(.VARIABLES)),"$(var)=$($(var))")
SYN_STEPS := ram synth split budget pnr sta drc report
SYN_SETUP := syn-docker syn-selftest syn-openram

.PHONY: syn syn-all $(SYN_SETUP) $(SYN_STEPS)
syn: synth

syn-all: syn-docker
	$(SYN_RUN) all $(SYN_ARGS)

$(SYN_SETUP): syn-%:
	$(SYN_RUN) $* $(SYN_ARGS)

$(SYN_STEPS):
	$(SYN_RUN) $@ $(SYN_ARGS)

pnr-%:
	$(SYN_RUN) $@ $(SYN_ARGS)

eco-%:
	$(SYN_RUN) $@ $(SYN_ARGS)

# The image contains asciidoctor-pdf (docs/Dockerfile); docs/ is mounted into the container
DOCKER ?= docker
datasheet: docs/datasheet.pdf
docs/datasheet.pdf: docs/datasheet.adoc docs/datasheet-theme.yml docs/Dockerfile $(wildcard docs/images/*.svg)
	$(DOCKER) build -q -t vg-docs docs
	$(DOCKER) run --rm --network none --user $$(id -u):$$(id -g) -v "$(CURDIR)/docs:/docs" vg-docs $(<F)

clean:
	$(MAKE) -C sw/cmodel clean
	$(MAKE) -C testbench/cosim clean
	$(MAKE) -C testbench/unit clean

define MAKE_HELP
Targets:
  make cts-setup       Get the Khronos conformance tests into sw/OpenVG-CTS, once
  make cmodel-gen      Generate CTS answer files (RI + cmodel)
  make cmodel-compare  Score cmodel answers with the official CTS limits (STRICT=1: identical bytes;
                       OFFICIAL=1: against the pictures of Khronos instead of those of the RI)
  make cmodel-report   Generate summary report
  make cmodel-all      Full pipeline: gen + compare + report
  make cts             Alias for cmodel-all
  make rtl-test TEST=A10101 [CFG="1 6"]
                       Run CTS tests on the RTL (Verilator) and on the cmodel; the answer
                       files must be identical. TEST: IDs or beginnings of IDs ("A1 G2").
                       CFG: configs or all (default 1)
  make rtl-cts         The same with all tests on all configs (CFG="1 6": only these)
                       BATCH=16, for both: operations overlap, up to 16 in one command list
                       TILED=1, for both: the RTL has its buffers in the tiled memory layout
                       CHECKS=0, for all RTL tests: without the assertions in the RTL, faster
  make rtl-format      Format the RTL with Verible, options in .verible-format.flags
  make rtl-check       Lint the RTL, run its unit tests, the examples and random tests
  make tiger [SIZE=512]
                       Draw the tiger with the RI, the cmodel and the RTL; the last two must
                       be identical. Pictures in build/tiger, side by side in compare.png
  make freetype [FONT=file.ttf]
                       Text from a font file through the FreeType adapter, on the cmodel;
                       needs FreeType. Pictures in build/examples/freetype
  make rtl-freetype    The same on the RTL; the picture must be identical
  make rtl-configs     Random tests on the RTL with other cache, FIFO and edge store sizes
  make rtl-sizes       Benchmark: the full size of the core against the small one
                       CONFIG=small, for all RTL targets and tiger: the small core
  make rtl-ddr5        Check the DDR5 model, then compare rows and tiles with DDR5 memory
  make rtl-ramulator RAMULATOR=DIR
                       The same with Ramulator 2 in DIR as the memory, see rtl/README.md
  make rtl-tiles       Matrix of the times: tiles of ten shapes on four DDR5 memories;
                       with RAMULATOR=DIR also on DDR4 and LPDDR5
  make datasheet       Build docs/datasheet.pdf from docs/datasheet.adoc (needs Docker)
  make clean           Remove C model and RTL build artefacts
  make help            Show this help

Synthesis and layout (Docker, see syn/README.md):
  make syn-docker      Build the vg-pnr image before running individual steps
  make syn-selftest    Run a small design through all tools
  make syn [PERIOD=2.0]
                       Synthesize the RTL to gates (alias: synth)
  make syn-all         Build the image and run the full flow through the layout report
  make ram             Check that the SRAM macros are available
  make syn-openram     Regenerate the SRAM macros
  make split           Partition and floorplan the synthesized design
  make budget          Update timing budgets from placed blocks
  make pnr [LAST=route]
                       Place and route the blocks and assemble the chip
  make pnr-<block>     Place and route one block from syn/build/blocks/list.txt
  make pnr-top         Assemble and route the chip from routed blocks
  make eco-<block>     Repair timing on a routed block (or use eco-top with an ECO file)
  make sta [MODE=model]
                       Run static timing analysis on the chip
  make drc             Run layout design rule checks
  make report          Generate the timing, area and layout report
endef

help:
	@$(info $(MAKE_HELP))cd .
