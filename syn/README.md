# Synthesis and layout in 45 nm

This folder takes `rtl/` to a layout: SRAM macros, synthesis, place and route, design rule check, and a
report with timing, area, gate count and a picture. All tools are open source and run in Docker.

| | |
|---|---|
| Process | FreePDK45, a free 45 nm kit for teaching and research. It can't be manufactured. |
| Cells | Nangate 45 nm Open Cell Library, typical corner: 1.1 V, 25 °C |
| SRAMs | OpenRAM, FreePDK45 |
| Tools | Yosys with slang and ABC, OpenROAD, OpenSTA, KLayout |
| Goal | 500 MHz (2.0 ns, of which 0.05 ns are kept for clock uncertainty) |

## Result

The last complete layout is from 2026-12-29. Its gates come from commit 843e10f, so the corrections of the review of
2026-12-28 (ef441aa and later) are not in it.

| | |
|---|---|
| Clock | 500 MHz. Smallest margin with all gates and wires: 0.009 ns for setup, 0.005 ns for hold, behind 0.05 ns for clock uncertainty |
| Size | 5.10 mm × 5.66 mm = 28.9 mm², in 27 blocks |
| Gates | 6.8 million gate equivalents (NAND2_X1) without SRAMs; 4.0 million cells after place and route |
| SRAMs | 166 macros |
| Design rules | 0 violations in all blocks and in the chip, 0 antenna violations |

These numbers hold for typical conditions only. A real chip would also have to be checked with slow and fast transistors,
other voltages and temperatures, and for noise and voltage drop. 3,505 outputs are beyond a limit of the library, nearly
all with too much load; their delays count in the timing, but are extrapolated. The layout has not been compared with the netlist
by a tool of its own (LVS).

## Use

The computer needs [Docker](https://docs.docker.com/get-started/get-docker/) and nothing else. The same image serves
Linux, macOS and Windows, on x86-64 and ARM.

Linux, macOS and WSL:

```bash
syn/run.sh docker       # build the image, once; it downloads about 1.5 GB
syn/run.sh selftest     # a small unit through all tools, about two minutes
syn/run.sh all          # everything; many hours
```

Windows, in PowerShell or the command prompt, with Docker Desktop set to Linux containers:

```bat
syn\run.cmd docker
syn\run.cmd selftest
syn\run.cmd all
```

`selftest` ends with `self-test: passed` if synthesis, place and route, timing, layout and design rules all work on
this computer. It leaves the results of the chip alone.

Or step by step: `syn/run.sh synth`, `syn/run.sh pnr-top` and so on. Every step starts where an interrupted one stopped.

| Step | What it does | Result in `syn/build` |
|---|---|---|
| `ram` | SRAM macros with OpenRAM. Only runs if `syn/lib` is missing | `../lib` |
| `synth` | gates; modules that didn't change come from a cache | `synth/out` |
| `split` | blocks, their places, their share of the clock period. Starts anew if the netlist or its scripts have changed, and then deletes the old layouts | `blocks` |
| `selftest` | a small unit through all tools | `selftest` |
| `pnr`, `pnr-<block>`, `pnr-top` | place and route: the blocks, then the chip | `blocks/<block>/out` |
| `budget` | new shares of the clock period, from the placed blocks; `pnr` calls it | `blocks/<block>/budget.tcl` |
| `eco-<block>` | repairs a finished block that is a little too slow: stronger cells, and only their nets are routed again. `eco-top` for the chip needs a list of changes. The layout from before stays in `old_<date>` | `blocks/<block>/out` |
| `sta` | timing of the whole chip: with the timing models of the blocks, or with `MODE=groups` with all gates | `sta` |
| `drc` | layouts (GDS) and design rules | `blocks/<block>/out`, `drc` |
| `report` | the tables and pictures | `report` |

Variables stand behind the step, as in `syn/run.sh pnr-top PERIOD=2.2`: `PERIOD` (ns), `CPUS` (processors for one
step, 4 by default), `LAST` (last stage of place and route: `floorplan place opt cts groute route`), `GOAL` (slack that
`eco` has to reach, ns). The environment variable `DOCKER_OPTS` holds more options for `docker run`, such as
`--memory 12g --name vg`. With a name, `docker stop vg` ends the run.

`syn/build` is not part of the repository, `syn/lib` is: so nobody has to run OpenRAM again. To make
the macros again, delete `syn/lib` and run `syn/run.sh openram`.

### Memory

A block needs up to 5 GB of memory, `split` and `budget` 8.5 GB, the complete layout of the chip at the end of `drc` 10 GB.
On macOS and Windows that must fit into the virtual
machine of Docker:

- Docker Desktop on macOS: Settings, Resources, Memory.
- Docker Desktop on Windows with WSL 2: half of the computer's memory by default. For more, write
  `[wsl2]` and `memory=12GB` into `%UserProfile%\.wslconfig`, then run `wsl --shutdown`.

### Notes for each system

- **Linux**: the results belong to the user who starts the script, not to root. That user must be allowed to use Docker.
- **Windows**: `.gitattributes` keeps the line endings that the scripts need. A checkout from before that file existed has
  to be made again. Docker reads and writes Windows folders slowly; a checkout inside WSL, with `run.sh`, is faster.

### With make

`make -C syn all` does the same as `run.sh all`. It needs `make`, `sed` and `awk` on the computer. Every step is then a
container of its own, with the limits `CPUS` and `MEM` and the name `NAME`.

## How it works

### SRAMs

`ram/macros.txt` lists five macros with one read and one write port. `ram/vg_sram_45.sv` replaces
`rtl/vg_sram.sv` and builds the memories of `vg_top` from them. Memories with a write enable per bit or
with up to 32 words are latches, because OpenRAM can't make them.

OpenRAM needed corrections, which `ram/gen.sh` and `ram/views.py` make:

- two shapes in the layout that broke the design rules (width of a via2, a step in metal3)
- blockages in the LEF file that let the router run wires over the macro's own
- limits for load and slope in the Liberty file, and its slope thresholds (30 and 70 %)
- signal pins that lie on the 5 nm grid of the router: they grow by less than 5 nm on a side

An OpenRAM macro drops its read data with the next rising edge of its clock, although the Liberty file
doesn't say so. The latches behind the macros in `vg_sram_45.sv` hold the data. `ram/test_sram.sh` compares
all sizes with the model in `rtl/`.

### Synthesis

`scripts/synth.py` maps every module on its own, first with a small recipe and, if the module is too slow, with
two fast ones. FIFOs become latches with a clock gate per word, which take less than half the area of
flip-flops. The script stops if the enable of a latch also reaches its data.

### Blocks

The chip has 2.8 million cells. An ordinary computer can't route that as a whole, so
`scripts/partition.py` cuts it into 27 blocks of up to 173,000 cells:

1. `scripts/blocks.txt` names the units of each block.
2. Big units are cut again where the fewest wires cross. A wire with little slack counts up to 3000 times, so
   slow paths stay in one block.
3. `scripts/shortcut.py` moves single gates that a signal only passes on its way through a block. Such a detour
   costs two borders, two buffers and two long wires for one gate. `--keep` protects blocks with a finished
   layout, and `--move GATE:BLOCK` moves a gate by hand.
4. `scripts/floorplan.py` places the blocks. `--search` looks for a better arrangement and writes `chip.txt`.
   A line `border A B um` there gives a block with very many wires more room at the cost of its right neighbour.
   `middle A um` limits the height between the rows of SRAMs in block A, and `swap A X Y` exchanges two of its
   SRAMs, both for slow paths that start or end at an SRAM: a block with much free space would else have its
   SRAMs far from the logic. `beside A left` (or `right`) puts all SRAMs of block A at that side.
   `wider A um` lets a block at the right edge of the chip grow outwards; the others stay where they are.
   `move DX DY A B ..` moves blocks in the chip to make a channel wider. Their ports stay, so finished layouts stay valid:
   only the chip has to be assembled again.
5. `scripts/budget.py` gives every port its share of the clock period. A block gets time for its gates and
   0.4 ns more for wires and port buffers, so a block that only passes a signal on has enough as well.
   `later PORTS ns` in `chip.txt` corrects a share by hand: the block that drives these ports gets more time and
   the block behind them less, or the other way round if the number is negative. Run the script again after a change.
   Before placement the shares rest on estimates without wires. Behind placement and repair `make budget` sets them
   again from the real places and buffers. A routed block counts with its extracted wires, and the time to spare
   goes to the blocks that can still use it.

### Place and route

`scripts/pnr.tcl` and `scripts/route.tcl` do the work for a block and for the chip. In the blocks wires use metal2 to metal7.
The chip connects the blocks in the channels between them and on metal8 to metal10.

The sRGB tables are gates with very many wires. Their cells keep a free site on both sides (`space_tables` in
`pnr.tcl`), or they make spots with half as many wires again as anywhere else, where the router starts with
very many shorts.
A data register that feeds more than 512 latches at one bit gets copies (`split_registers`), because its
data has only half a clock to reach them.
SRAM outputs with a wire longer than 60 um get a buffer in the nearest row of cells (`buffer_srams`), because an
SRAM drives long wires badly.
A free part of a block above its SRAMs (`middle` in `chip.txt`) is closed to cells.

The clock gets a tree, and so does every gated clock with more than 40 latches; the many small ones are driven
by their clock gate alone. The tree moves clock gates to their latches, which leaves long wires in front of them, so slow
signals are repaired once more behind it.

In a block global routing first holds back half of the tracks on metal2 and metal3 and a quarter above. If the wires
don't fit, it tries again with less held back, twice at most. A block that is too slow once the detours of its wires are
known is repaired again, and the changed nets get new routes. If that makes it slower, the state before the repair
counts. Long wires go to the upper layers, because their resistance decides how fast they are.

In the chip the channels between the blocks are the bottleneck, so little is held back, and nothing on the thick layers.
There only the clock and the 2 % of the nets with the least slack get the thick layers on purpose; with all long wires
the router would fill them beyond their tracks. The tracks beside the wide power stripes are closed for the global
router (`block_beside_power`): the design rules forbid wires there, and it does not know that. The first track beside a
stripe is closed for the detailed router, too (`close_beside_power`): it knows the rule, but where a channel has one wire
too many it can leave it there and report no violation. Only `drc` found that. The power stripes on metal8
and metal9 are few and wide, because each one costs 1.5 um on both sides however wide it is. The kit's quick value for the
capacitance of metal10 is 4 to 9 times what its own extraction rules say, so the flow uses that of metal9 for the
estimates; the final timing comes from the extraction.

`scripts/clock.txt` has settings for blocks that need something else than the others. `one_tree`: by itself
the tool builds one tree for SRAMs and clock gates and another one for flip-flops, and holds one of them back to line them
up. In the big block with 64 SRAMs that missed by 0.1 ns, so there everything hangs on one tree; in two others that gained
0.01 ns, and five more came out the same or slower. `late_gates`: some buffers in front of the clock gates give their
enables more time. `density` and `leaves`: cells are placed
further apart, and the clock trees end in smaller buffers. In a big memory of latches the trees of all words have the same
shape, and their buffers would otherwise pile up so much that the block can't be routed.

The model of a finished block says how long its clock takes to the flip-flops (`model_latency` in `pnr.tcl`), and
`scripts/chip_clock.tcl` builds the clock tree of the chip by that: it divides the blocks in halves until one is left, and
gives every block as many buffers more as it takes to let the clock arrive at all flip-flops together. The tool's own
tree builder left 0.65 ns between the first block and the last one.

Five blocks get their clock 0.05 to 0.09 ns later on purpose (`later` in `scripts/clock.txt`): paths that end there were
the last ones to miss, while those that start there had time to spare.

The ports of the chip are timed against a clock `io` that is as late as the clock at the flip-flops, worked out again from
the real wires once the chip is routed. That assumes that the logic around the core has a clock tree of the same length.
Without that, the delay of the tree would count against every output and in favour of every input.

Before routing the tool leaves out the resistance of every wire that ends at a block. A wire of 2.9 mm then costs nothing,
and 0.7 ns once it is routed, so the timing repair does not see it. `buffer_wires` works it out from the length: the slack
must leave 0.05 ns and 0.55 ns per mm, measured on the routed chip. Where it doesn't, a buffer goes behind the output of
the block, and one more every 0.7 mm on the way to the load, at places in the channels that cost no detour.

The configuration registers have four clocks to reach the other blocks, because they only change while the engine that
reads them is idle; the chip needs that exception as well as the blocks (`quiet.txt`, `QUIET_DIR` in `vg_top.sdc`).

Detailed routing makes wires longer than global routing expects, and blocks came out up to 0.15 ns slower than their
estimate. So all steps up to the router keep 0.07 ns of the clock period free (`ROUTE_RESERVE`). The last report, with
extracted wires, doesn't.

Power vias that the power grid leaves without metal on one side are removed (`drop_loose_vias`).

Some library cells break the design rules by themselves (`CLKGATE_X1`, `CLKGATE_X2`, `OAI221_X4` and others). The
flow replaces them or doesn't use them.

`eco-<block>` finds out by itself which cells of a block have to be stronger. With a file `eco.txt` in the folder of the
block it makes the changes in there instead: another master for a cell, a buffer in front of a pin, or some nets routed
again, on given layers (`scripts/eco_place.tcl` has the format). The router moves other wires, too, for no reason or
because it finds faults that it missed the first time. `scripts/eco_keep.py` gives all wires their old route back, unless
that one was too close to something. Wires to pins that are close together can't all go to
thick layers: there is no room for the vias. That repairs hold times, too, and works for the chip, where
a new run would take more than an hour and move every other wire.

### Timing of the whole chip

`sta` checks the finished chip once more in OpenSTA, a tool of its own. With the timing models of the blocks that takes a
minute. `MODE=groups` uses the gates and wires inside the blocks instead of the models. All of them at once need more
memory than most computers have to spare, so `scripts/sta_groups.py` runs OpenSTA several times, each time with the gates
of about six blocks and the models of the others. Any two blocks with a wire between them are together in one group at
least once. Two groups run at the same time and need 6 GB (`JOBS`, `MEM`).

OpenSTA does not count the wires that go into a block with all its gates: it only looks at one of the three pieces, inside
the first block, in the chip and inside the second one. `scripts/join_spef.py` makes one wire of them first.

### Design rules

`scripts/drc.py` runs the unchanged FreePDK45 rules of KLayout in tiles. Antenna rules are checked by
OpenROAD instead. An SRAM inside a block, or a block inside the chip, counts as checked; everything
around and across it is checked again.

The chip is checked in `vg_top.light.gds`. That file has everything of the chip itself, but of the blocks only what a wire
of the chip can come close to: all layers along the edges and the layers from metal5 on inside. The complete layout,
`vg_top.gds`, has 4.6 GB and is written after the check.

When `scripts/gds.py` writes the layout, it closes notches between a wire and the pin of an SRAM, and fills corners
where two wires meet in less than the smallest width, in the blocks and in the chip. It only adds metal where that breaks
no other rule.
