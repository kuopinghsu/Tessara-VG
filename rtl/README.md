# Tessara-VG: the core in SystemVerilog

The RTL computes the same integers as the C core `sw/cmodel/vg_core.c`: same registers, same
memory contents, same result for every byte. The C core is the reference; change both together.

`docs/datasheet.adoc` describes signals, clock and reset, registers and integration; `make datasheet`
builds `docs/datasheet.pdf` with Docker.

## Structure

```
AXI4-Lite registers (vg_regs), also written by command lists (vg_list)
  -> control (vg_ctl), copies of the registers (vg_ctx)
  -> path front end (vg_fe): fetch, float to fixed, transform, curves to edges
  -> two edge stores and tile walkers (vg_tiler), tiles of 64x8 pixels, only those inside the scissor area (vg_area)
  -> rasteriser (vg_raster), 1 to 32 samples per pixel      or coverage resolver (vg_resolve)
  -> dispatch -> mask -> shade -> split (vg_pixel)
       shade: gradients (vg_grad, vg_ramp), images (vg_tex, vg_ewa, vg_cache), colour (vg_color)
  -> blending and destination line cache (vg_rop)
  -> memory interface (vg_axi), one 128-bit AXI4 master
```

`vg_core.sv` connects the units and has a group of ports for every SRAM. `vg_top.sv` connects
`vg_core` to the SRAMs, contains the reset synchroniser (`vg_rst_sync.sv`) and is the block to
integrate. `vg_pkg.sv` holds types and shared
functions, `vg_lib.sv` FIFOs, dividers and roots, `vg_sram.sv` the SRAM model. `vg_rom_pkg.sv` is
generated from the C headers: `python3 rtl/gen_rom_pkg.py > rtl/vg_rom_pkg.sv`.

Parameters of `vg_top` and `vg_core`; illegal values stop the build with a message:

| Parameter | Full | Small | Meaning |
|---|---|---|---|
| `TC_SIZE` | 16384 | 4096 | texture cache, bytes; a power of 2 |
| `TC_WAYS` | 4 | 2 | ways: 1, 2, 4, 8, 16 |
| `TC_LINE` | 64 | 32 | bytes per line: 16, 32, 64, 128 |
| `MC_SIZE`, `MC_WAYS`, `MC_LINE` | 1024, 2, 64 | 256, 1, 32 | the same for the mask cache |
| `TC_RD` | 2048 / `TC_LINE` | 16 | read data FIFO of the texture cache: lines in flight, 4 to 128 |
| `DST_RD` | 16 | 8 | read data FIFO for destination lines, 2 to 128; also for the coverage lines of a resolve, at most 16 there |
| `RQD` | 4 | 2 | read request FIFO |
| `WQD` | 16 | 8 | write address and write data FIFOs, in lines of 64 bytes |
| `EAW` | 12 | 10 | 2^EAW edges on the chip, 6 to 14; larger shapes go through the edge buffer in memory |
| `LANES` | 16 | 8 | samples per clock and edge in the rasteriser: 8, 16, 32 |
| `TILERS` | 2 | 1 | 2: operations overlap; 1: they don't, and one edge store is saved (73 KB with `EAW` 12) |
| `RST_STAGES` | 2 | 2 | flip-flops of the reset synchroniser, at least 2 (`vg_top` only) |

The texture cache always has 4 banks, so it has `TC_SIZE / (4 x TC_WAYS x TC_LINE)` sets, at least 2.
The results don't depend on any of these parameters.

### Two sizes

`vg_pkg.sv` holds two sets of values: the full size, the default, and a small one with `+define+VG_SMALL`. Single options can be
changed on top of either, by their macro or at the instance. Both sizes have the same registers, take the same command lists and
draw the same pictures; software doesn't have to know which one it has. `make rtl-sizes` compares them, see [below](#full-and-small-size).

### Options as macros

The macro `VG_` + name sets the default of each parameter, for example `+define+VG_LANES=8`, so a system on a chip can choose
the size without a change of any file; a parameter that is set at the instance comes first. The values of both sizes are in `vg_pkg.sv`.
More options exist only as macros. They trade logic against speed or DSP slices, and they don't change the results either.
Numbers of units and engines are 1 or more:

| Macro | Full | Small | Meaning |
|---|---|---|---|
| `VG_COLOR_DSP` | 0 | 0 | colours are divided by alpha with 0: dividers made of logic, 1: a table and multipliers, 10 DSP slices and one block RAM each |
| `VG_AHEAD` | 128 | 32 | pixels that can wait for memory in the texture unit, the mask unit and the blend unit: 8 to 128, a power of 2 |
| `VG_PERSP_UNITS` | 12 | 4 | units of the divider for images in perspective |
| `VG_SCALE_UNITS` | 4 | 1 | units of the dividers for the scale of mip levels |
| `VG_FILTER_UNITS` | 4 | 1 | units of the divider behind the elliptical filter (EWA) |
| `VG_EWA_ENGINES` | 2 | 1 | engines that set up this filter |
| `VG_EDGE_UNITS` | 8 | 2 | units of the divider for the slope of edges, one divider per tiler |
| `VG_ROOT_UNITS` | 10 | 4 | units of the square roots for radial gradients; the divider behind them gets as many as it needs to keep up |

Measured with `VG_PERSP_UNITS=3 VG_SCALE_UNITS=1 VG_FILTER_UNITS=1 VG_EWA_ENGINES=1 VG_EDGE_UNITS=2`: images in perspective take 8.0
instead of 2.0 clocks per pixel, rotated images with the best quality 13.0 instead of 3.6. Colours, gradients and other images
are as fast as before.

`files.f` lists the files in the order of the compilation. `rtl/` has to be an include directory.

## SRAMs

The large memories are outside of `vg_core`. All have one read and one write port and the same signals:
`we wa wd` write, `re ra rd` read. Data is valid one clock after `re` and must stay until the next `re`.
The core never uses data that it reads from a word written in the same clock, so any macro will do; the
simulation returns wrong data in that case to prove it (`VG_SRAM_CHECK`).

288 KB in total in the full size, 147 KB in the small one:

| Ports | Contents | Full: SRAMs | Words x bits | Kbit | Small: SRAMs | Words x bits | Kbit | |
|---|---|---|---|---|---|---|---|---|
| `tct_*` | texture cache tags | 4 | 16 x 104 | 6.5 | 4 | 16 x 54 | 3.4 | write enable per way |
| `tcd_*` | texture cache lines | 4 | 64 x 512 | 128.0 | 4 | 32 x 256 | 32.0 |  |
| `mct_*` | mask cache tags | 1 | 8 x 52 | 0.4 | 1 | 8 x 27 | 0.2 | write enable per way |
| `mcd_*` | mask cache lines | 1 | 16 x 512 | 8.0 | 1 | 8 x 256 | 2.0 |  |
| `edg_*` | edges | 2 | 4096 x 125 | 1000.0 | 1 | 1024 x 125 | 125.0 | one per tiler |
| `lnk_*` | links of the edge lists | 2 | 4096 x 21 | 168.0 | 1 | 1024 x 19 | 19.0 | one per tiler |
| `wnd_*` | winding deltas | 64 | 512 x 16 | 512.0 | 64 | 512 x 16 | 512.0 | one per sample, two buffers |
| `stp_*` | gradient stops as written | 1 | 2064 x 33 | 66.5 | 1 | 2064 x 33 | 66.5 |  |
| `rmp_*` | gradient intervals | 2 | 258 x 667 | 336.1 | 2 | 258 x 667 | 336.1 | two copies: two reads per clock |
| `dst_*` | destination lines | 2 | 16 x 512 | 16.0 | 2 | 16 x 512 | 16.0 | write enable per bit |
| `reg_*` | register copy for reading back | 1 | 2048 x 32 | 64.0 | 1 | 2048 x 32 | 64.0 |  |

To use macros, replace the contents of `vg_sram.sv`, or connect them to `vg_core` in place of `vg_top`.
FIFOs, delay lines, the list heads of the edge store, and the valid bits and ages of the caches stay
inside the core as registers.

## Memory interface

`vg_axi.sv` joins 7 read and 3 write clients on one AXI4 master. A read request waits in a FIFO of `RQD`
entries and is only sent when the client's read data FIFO has room, so read data is never held up.
A cache line is one burst: 1 to 8 beats of 16 bytes. Written lines wait in FIFOs of `WQD` entries.

| Clocks per pixel | `WQD` 4 | 8 | 16 | 32 |
|---|---|---|---|---|
| solid, opaque | 0.36 | 0.32 | 0.27 | 0.27 |
| solid, 4 samples per pixel | 1.30 | 1.18 | 1.02 | 1.02 |

The limit of a 128-bit bus with 4 bytes per pixel is 0.25. The depth of the read request FIFO makes no
difference in simulation, where the memory accepts a request in every clock.

### Tiled layout

The surface, the coverage buffer, the mask and each texture can be stored in tiles of 256 bytes x 8 rows instead of
rows, chosen by `SURF_LAYOUT` and `TEX_LAYOUT`; see the datasheet for the layout and its rules. A row of a
tile is a whole number of cache lines, so a line holds the same pixels in both layouts, and only the address calculation
knows the difference: `tl_row` in `vg_pkg.sv` clears the lowest 3 bits of the row in front of the multiplication with the
stride, and `tl_ofs` puts them between the byte in the tile and the number of the tile. The set index of the caches leaves
them out (`tl_line`), because the rows of a tile would otherwise fall into few sets.

## Overlapping operations

The front part of the core (`vg_fe` and one of the two tilers) works on the next operation while the back part
(everything behind the tilers) still draws the last one. `vg_ctl.sv` keeps the order:

- A start command locks the registers of the operation in `vg_regs`. `vg_ctx` copies them, once for the front
  part and once for the back part; then the registers are free again. A write that comes earlier waits.
- The tilers take turns. Each has its own SRAMs; the edge buffer in memory belongs to one operation at a time.
- Back parts never overlap: an operation is complete in memory before the next one begins to draw. So the
  results are the same as without overlap, also if an operation reads what the last one has drawn.
- After an AXI error response all operations that have started are given up together.

`vg_list.sv` reads command lists: register writes in memory, 8 bytes each, which take the same way as writes by
software. With a list, any number of operations need one start and one interrupt.

Clocks of the Khronos tiger, filled and stroked (383 operations), in thousands:

| Pixels | one at a time | command list | register writes without waiting |
|---|---|---|---|
| 512x663 | 2270 | 2011 | 2009 |
| 128x166 | 877 | 732 | 730 |
| 64x83 | 577 | 478 | 477 |

These are clocks of the core only. One at a time, software also needs its time between an interrupt and the next
start, 383 times.

## Edge store

The edges of a shape are collected in an SRAM of 2^`EAW` entries and then visited tile by tile, 64x8
pixels each. Three ways, chosen by the core:

- A shape inside one tile with at most 31 edges, as most pieces of a stroke, leaves through a queue
  while the next shape is already being stored.
- A shape that fits in the SRAM is sorted into bands of 8 rows and then into tiles.
- A larger shape is written to the edge buffer in memory in portions of 2^`EAW` edges, each sorted by
  band. Then the bands are drawn one after the other while the next edges of every portion are read, so
  every edge is written and read once. With more than 16 portions, or if the edges needed at the same
  time don't fit, all edges are read again for each group of bands.

`vg_area.sv` finds the smallest rectangle around all scissor rectangles, cut to the surface, while `vg_ctl` waits for
the copies of the registers. Edges above, below and right of it are dropped before they are stored. Edges on its left
count for its first tile, as they change the winding numbers there. So neither the surface nor the hidden part of a path costs
time in the tilers and the rasteriser.

For the Khronos tiger in 512x663 pixels (490,000 edges), one operation at a time, `LANES` = 32 saves 7 % of the
clocks, `EAW` = 13 saves 2 %.

## Texture cache

By default 16 KB, 4 banks, 4-way, least recently used line replaced. Neighbouring rows and neighbouring
lines are in different banks, so a bilinear footprint takes one clock, except across the seam of a repeated image.
A miss doesn't stop the pipeline:
the pixel waits in a queue of 128 while later pixels are looked up, and up to 32 lines are on
their way from memory. Every draw starts with an empty cache, so software never has to flush it.
Bit 0 of register `0x310` switches the cache off, for measurements.

Clocks per pixel / texture bytes read per pixel, one parameter changed at a time:

| Bilinear image | default | 4 KB | 32 KB | 1 way | 2 ways | 16-byte lines | 32-byte lines | 128-byte lines |
|---|---|---|---|---|---|---|---|---|
| 1:1 | 1.09 / 4.0 | 1.09 / 4.0 | 1.09 / 4.0 | 1.09 / 4.0 | 1.09 / 4.0 | 1.09 / 4.0 | 1.09 / 4.0 | 1.09 / 4.5 |
| rotated 30° | 1.09 / 7.6 | 1.12 / 8.7 | 1.09 / 6.2 | 1.58 / 20.2 | 1.20 / 11.3 | 1.09 / 4.4 | 1.09 / 5.0 | 1.35 / 12.8 |
| rotated 90° | 1.55 / 12.0 | 4.60 / 68.5 | 1.55 / 12.0 | 3.26 / 47.0 | 1.57 / 13.4 | 1.09 / 4.1 | 1.09 / 4.2 | 2.12 / 24.5 |
| reduced 2x | 1.67 / 21.6 | 1.86 / 24.6 | 1.62 / 20.8 | 2.40 / 33.2 | 2.10 / 28.5 | 1.38 / 17.0 | 1.48 / 18.5 | 2.17 / 29.6 |

The memory of this simulation delivers short bursts as fast as long ones. Real DRAM doesn't, which costs lines
of 16 and 32 bytes part of their lead.

Clocks per pixel, 256x192 pixels, RGBA8888, 40 clocks memory latency (`make -C testbench/cosim perf`):

| Job | Cache on | Cache off | Texture bytes per pixel, on / off |
|---|---|---|---|
| image 1:1 | 1.09 | 4.32 | 4.0 / 64 |
| image rotated 30°, bilinear | 1.09 | 8.82 | 7.5 / 136 |
| image rotated 90°, bilinear | 1.54 | 6.76 | 12.0 / 103 |
| image reduced 2x, bilinear | 1.67 | 8.82 | 21.6 / 136 |
| image in perspective, bilinear | 2.01 | 8.82 | 2.7 / 136 |
| image rotated 30°, best quality | 3.59 | 16.09 | 8.2 / 252 |
| image reduced 3x, best quality | 7.99 | 29.20 | 20.9 / 462 |

| Job without texture | Clocks per pixel |
|---|---|
| solid, opaque | 0.27 |
| solid, translucent | 1.01 |
| through a mask | 1.10 |
| linear gradient | 1.09 |
| radial gradient | 1.81 |

With a memory latency of 120 clocks the numbers with the cache on grow by about 14 % at most.

Operations that the scissor limits, on the same surface: clear of 16x16 pixels 266 clocks, of 1 pixel 187; path over the
whole surface with a scissor of 16x16 pixels 351.

## Full and small size

| | Full | Small | Small / full |
|---|---|---|---|
| SRAM | 288 KB | 147 KB | 0.51 |
| logic cells, mm² | 5.15 | 3.96 | 0.77 |
| SRAM macros, mm² | 9.54 | 4.81 | 0.50 |
| sum, mm² | 14.69 | 8.76 | 0.60 |

The area is that of the synthesis in `syn/` with its 45 nm cells and OpenRAM macros, before place and route. Use it to compare the
two sizes, not as the size of a chip.

`make rtl-sizes` measures the clocks: one rectangle of 256x192 pixels each, RGBA8888, and the Khronos tiger, one operation at a time
and as command lists of up to 16 operations. The memory is either one with 40 clocks latency that delivers 16 bytes in every clock, or
DDR5-4800 with 32 bits. Only clocks are compared; the small core may reach another frequency.

| Clocks per pixel | Full | Small | Small / full | Full, DDR5 | Small, DDR5 | Small / full |
|---|---|---|---|---|---|---|
| solid, opaque | 0.27 | 0.32 | 1.20 | 0.30 | 0.32 | 1.08 |
| solid, translucent | 1.01 | 1.01 | 1.00 | 1.01 | 1.01 | 1.00 |
| solid, 4 samples per pixel | 1.02 | 1.18 | 1.15 | 1.02 | 1.18 | 1.15 |
| solid through a mask | 1.10 | 1.71 | 1.56 | 1.21 | 1.73 | 1.44 |
| linear gradient | 1.09 | 1.12 | 1.03 | 1.09 | 1.12 | 1.03 |
| radial gradient | 1.81 | 4.51 | 2.49 | 1.81 | 4.51 | 2.49 |
| image 1:1, nearest | 1.09 | 1.77 | 1.62 | 1.20 | 1.87 | 1.55 |
| image 1:1, bilinear | 1.09 | 1.77 | 1.62 | 1.20 | 1.85 | 1.54 |
| image rotated 30°, bilinear | 1.09 | 1.78 | 1.63 | 1.32 | 2.12 | 1.61 |
| image rotated 90°, bilinear | 1.54 | 1.91 | 1.24 | 1.70 | 2.19 | 1.29 |
| image enlarged 4x, bilinear | 1.09 | 1.77 | 1.62 | 1.20 | 1.70 | 1.42 |
| image reduced 2x, bilinear | 1.67 | 1.91 | 1.15 | 1.85 | 2.63 | 1.42 |
| image rotated 30°, best quality | 3.59 | 13.01 | 3.62 | 3.71 | 13.10 | 3.53 |
| image reduced 3x, best quality | 7.99 | 28.01 | 3.51 | 8.19 | 28.01 | 3.42 |
| image in perspective, bilinear | 2.01 | 6.01 | 2.99 | 2.01 | 6.01 | 2.99 |
| pattern paint, bilinear | 1.09 | 1.77 | 1.62 | 1.24 | 2.01 | 1.63 |

| Clocks | Full | Small | Small / full | Full, DDR5 | Small, DDR5 | Small / full |
|---|---|---|---|---|---|---|
| clear, whole surface | 13,219 | 15,910 | 1.20 | 14,792 | 15,893 | 1.07 |
| clear, 16x16 pixels | 266 | 266 | 1.00 | 267 | 267 | 1.00 |
| clear, 1x1 pixel | 187 | 187 | 1.00 | 188 | 188 | 1.00 |
| whole surface, scissor 16x16 | 351 | 351 | 1.00 | 351 | 351 | 1.00 |
| tiger, 64 wide | 575 k | 637 k | 1.11 | 561 k | 624 k | 1.11 |
| tiger, 64 wide, command lists | 486 k | 627 k | 1.29 | 475 k | 616 k | 1.30 |
| tiger, 128 wide | 866 k | 1,144 k | 1.32 | 860 k | 1,145 k | 1.33 |
| tiger, 128 wide, command lists | 739 k | 1,127 k | 1.52 | 728 k | 1,126 k | 1.55 |
| tiger, 512 wide | 2,125 k | 3,765 k | 1.77 | 2,177 k | 3,921 k | 1.80 |
| tiger, 512 wide, command lists | 1,893 k | 3,707 k | 1.96 | 1,949 k | 3,871 k | 1.99 |

- Translucent colours and linear gradients take at most 3 % longer in the small size. Opaque fills and 4 samples per pixel take up to
  1.2 times as long because of the shorter write FIFO (`WQD` 8).
- Images and masks take up to 1.6 times as long, because only 32 pixels can wait for memory. With `VG_AHEAD=128` a 1:1 image and a
  mask are as fast as in the full size.
- Radial gradients, images in perspective and the best image quality take 2.5 to 3.6 times as long: the small size has fewer
  dividers, roots and engines. `VG_ROOT_UNITS`, `VG_PERSP_UNITS` and `VG_EWA_ENGINES` change them one by one.
- The tiger takes 1.1 times as long at 64 pixels width and twice as long with command lists at 512, because its large shapes don't fit
  in an edge store of 1024 entries. At 512 pixels, `VG_EAW=12` brings 3.76 million clocks down to 2.21, a second tiler saves 4 % at
  most. `VG_EAW=9` would save 0.25 mm², but take 7.3 million clocks.

## Rules for software

- Write whole 32-bit words. Registers can be written at any time: while they are locked, the write waits.
  Look at `STATUS` bit 3 first, or use a command list, if the processor must not wait.
- Don't write the registers of an operation while a command list is in work.
- Don't change a path, an image, a mask or a list until its operation has finished.
- After reset the core accepts register accesses after 2048 clocks; until then the bus waits.
- An AXI error response (SLVERR, DECERR) stops all started operations and the command list: the core
  finishes the open transactions, sets the error bits in `STATUS` and `IRQ_STATUS` (31 and 30) and raises `irq`. Registers keep their values.
- After a reset and after any AXI error, the core no longer knows which part of the coverage buffer is in use, even if the operation
  with the error didn't use it. If shapes were waiting there for their resolve, set the buffer to 0 and draw them again. An illegal path
  or too many edges change nothing.
- Keep `SURF_WIDTH`, `SURF_SAMPLES`, `AA_SAMPLES` and `SURF_LAYOUT` the same from the first draw into the
  coverage buffer to its resolve.
- Addresses and strides are multiples of the pixel size, for the surface as for every mip level of an image. `COV_ADDR` is a multiple of 4,
  `TILE_LIST_ADDR` and `LIST_ADDR` of 64. In the tiled layout every address is a multiple of 2048 and every stride a positive multiple of 256.
- With 32 samples per pixel, `MASK_ADDR` and `MASK_STRIDE` are multiples of 4.
- `IMAGE_MODE` takes 0, 1, 2 (normal, multiply, stencil), not the `VGImageMode` values of OpenVG.
- Ramp stops (`0x2000` and up) are write-only.

## Format

`make rtl-format` formats `rtl/*.sv` with [Verible](https://github.com/chipsalliance/verible); the options are in
`.verible-format.flags`. Verible doesn't change:

- code between `// verilog_format: off` and `// verilog_format: on`: a few statements with nested casts, which it would
  break up badly, and the generated `vg_rom_pkg.sv`, whose layout comes from `gen_rom_pkg.py`
- the alignment of ports if a line would then be longer than 100 characters: keep comments at ports short

Loops over more than one line need `begin` and `end`, or their body isn't indented. `inf` can't be a name; Verible takes it for a
keyword.

## Checks in the RTL

Nearly every module ends with a block of assertions, about 500 in the source and many more after
elaboration, because most of them exist once per lane, stage or instance. `vg_assert.svh` has their macros.
They exist only if `VG_ASSERT` is defined: all simulations define it, synthesis does not and sees the same
logic as without them.

| Kind | What is checked | Macro |
|---|---|---|
| protocol | a valid word stays, unchanged, until it is taken, at every stream between two units; the rules of AXI4 and AXI4-Lite on both sides of the port: burst length, size, alignment, order per ID, `last`, one response per request | `VG_HOLD`, `VG_CHK` |
| pipeline | FIFOs and cuts give back their words in order; a delay line gives them after the right number of clocks; two units that work in step stay in step; configuration does not change while a unit uses it; copies of the registers have settled when a part starts; something moves at least every 200,000 clocks (more with an edge store that takes longer: 18 x 2^`EAW` / `VG_EDGE_UNITS` clocks are added) | `VG_CHK` |
| completeness | what goes in comes out: edges, tiles, pixels, items, texels, cache lines, bytes to memory, register writes of a list. The balance never falls below 0 and is 0 when the unit is at rest. A job of a cache reads the line it has asked for | `VG_BALANCE` |
| range | states, pointers, counters, colours up to 1.0, premultiplied colours up to alpha, weights that add up to 1.0, texels inside of the level, pixels inside of the surface and the scissor, addresses inside of a buffer | `VG_CHK` |
| arithmetic | products of the pipelined multipliers, quotients, remainders and roots against the exact value; no divisor is 0; sums and casts that drop bits lose nothing; no counter wraps | `VG_CHK` |

Names: `a_*` is an assertion, `w_*` a warning (legal, but probably not wanted: colour stops out of order, a
winding number that wraps), `ck_*` logic that only the checks use. A check that fails prints the clock, its
path and a message, and ends the program; the test then fails even if all pictures are right:

```
[1203] %Error: vg_core.sv:1211: Assertion failed in TOP.vg_top.u_core.a_aw_d: ... a waiting word changes
vg_sim: FAILED, a check in the RTL, operation 14
```

The simulation takes about twice as long with the checks. `CHECKS=0` leaves them out, for example
`make rtl-cts CHECKS=0`; `VG_SIM_ERRORS=n` lets a program go on until the n-th message. In other simulators
define `VG_ASSERT` and add `rtl/` to the include path.

## Tests

Run from the top folder:

```bash
make rtl-check                       # lint, unit tests, examples, random tests, many shapes (1 to 2 min)
make rtl-check CONFIG=small          # the same on the small size of the core; CONFIG works for every target with rtl- and for tiger
make rtl-configs                     # random tests on 9 other sets of parameters and options, the small size among them (a few minutes)
make rtl-sizes                       # benchmark: the full size against the small one (a few minutes)
make rtl-test TEST=A10101            # one CTS test on the C model and on the RTL
make rtl-test TEST="A1 G2" CFG="1 6" # all tests whose IDs begin with A1 or G2, configs 1 and 6
make rtl-cts                         # all CTS tests on all 48 configs (one to three hours)
make rtl-cts BATCH=16                # the same with overlapping operations, up to 16 in one command list
make rtl-cts TILED=1                 # the same with all buffers of the RTL in the tiled layout
make rtl-ddr5                        # DDR5 memory: check of the model, then rows against tiles (a few minutes)
make rtl-ramulator RAMULATOR=DIR     # the same with Ramulator 2 as the memory, next to the model (a few minutes)
make rtl-tiles                       # pictures cut into tiles of ten shapes on four DDR5 memories: a matrix (up to an hour)
make rtl-tiles RAMULATOR=DIR         # the same with Ramulator 2, and with DDR4 and LPDDR5 as well
make rtl-freetype                    # text through FreeType (sw/driver/vg_ft.h) on the RTL; needs FreeType installed (a minute)
make tiger                           # the Khronos tiger on the reference implementation, the C model and the RTL
```

`rtl-test` and `rtl-cts` run the CTS once on the C model and once on the RTL alone and compare the
answer files byte for byte, without the limits of the CTS. For a difference they name the test, the
draw and the pixel. Add `JOBS=n` for the number of processes.

With `BATCH=n` the operations overlap. The C core draws every operation at once, so the program goes on with
its results; the RTL gets up to n operations in one command list and draws into copies of the memory. After
each list all memory that the C core or the RTL has written must be equal, or the program stops with an error.
`make -C testbench/cosim overlap` does the same with random operations, as command lists and as register
writes, with resets and bus errors.

With `TILED=1` the program and the C core go on with buffers in rows, while the RTL gets every buffer in the tiled layout
(`TILED=2`: a random choice): the memory of the simulator changes the addresses. A write to a byte that doesn't belong to the
picture stops the program. This works for every target. `make -C testbench/cosim tiled` does it with random
operations; `fuzz` and `overlap` also contain buffers that are in tiles for both.

While they run, a terminal shows the tests done, the elapsed and the remaining time, the current
config and the number of different files; a log file gets such a line every minute. Results are in
`build/rtl/cosim/cts_run1` (`cts_run2` for a second run at the same time). Ctrl-C stops a run.

Half of the random tests start with random values in the SRAMs and most registers instead of zeros, so a result that depends on
the state after power-up is noticed. `VG_SIM_RAND=n` does this in any target; n is the seed. Registers that Verilator keeps in a
variable for the port of a module (`__Vcellout__`) always start at 0.

`tiger` links `sw/examples/07_tiger/main.c`, fills and strokes, with all three and compares the pictures.
The RTL must match the C model exactly, the C model must be close to the reference. Pictures are in
`build/tiger`; `compare.png` shows them side by side. `SIZE=1024` sets the width in pixels.
`make -C testbench/cosim tiger PROF=1` also prints what the core did in every clock and how often each
interface of the pipeline was empty.

`rtl-freetype` runs `make freetype` first: `test_adapter.c` checks the adapter, its glyph cache and the renderer module without the core,
`main.c` draws text with the C core. Then `main.c` runs on the RTL, one operation at a time and as command lists. Every operation must match the C core, and
the pictures must be the same. They are in `build/examples/freetype`. `FT_CFLAGS`, `FT_LIBS` and `FONT` choose another FreeType or font.

`testbench/cosim/ddr5.h` is a timing model of a DDR5 channel with its controller. `VG_SIM_DDR5=4800` puts it behind the AXI master
in any target; `vg_sim.cpp` lists its options. It only decides when data arrive, and in which order. It isn't a controller that can be
synthesized: a chip needs a DDR5 controller and PHY with an AXI port. `ddr5_test.cpp` compares every command with
timing rules written a second time, and makes sure that it notices each wrong value. The timing values are those of public models
(Ramulator 2) for speed bin 4800B, except for the 20 ns between writes with masked bytes in one bank group. None of them has been compared
with the JEDEC standard itself. `rtl-ddr5` writes its results to `build/rtl/cosim/ddr5.csv`, the datasheet has the main ones.

[Ramulator 2](https://github.com/CMU-SAFARI/ramulator2), a DRAM simulator with a controller of its own, can take the place of
`ddr5.h` as a second opinion. It isn't part of this repository. Get it and the two libraries it needs:

```
git clone https://github.com/CMU-SAFARI/ramulator2 DIR
git clone -b yaml-cpp-0.9.0 https://github.com/jbeder/yaml-cpp DIR/ext/yaml-cpp
git clone -b 10.2.1 https://github.com/fmtlib/fmt DIR/ext/fmt
make rtl-ramulator RAMULATOR=DIR
```

`ramulator.sh` compiles it without CMake into `build/rtl/ramulator` and leaves `DIR` as it is; tested with commit `7bead6c` and Apple
clang 21. `rtl-ramulator` lets both models check each other's commands (`ramulator_test.cpp`), runs random operations on the RTL
with it, and compares rows with tiles on both (`build/rtl/cosim/ramulator.csv`). Programs whose names end in `_ram` are linked
with it: there `VG_SIM_DDR5_MODEL=ramulator` prefers open pages, `ramulator_ready` takes whatever is ready first. Chips, timing
and the map from addresses to banks are the same as in `ddr5.h`, so the comparison tests the controller, not the timing values.
Ramulator knows no byte masks: a write with masked bytes is as fast as a whole one.

`VG_SIM_TILE=64x16`, together with `VG_SIM_TILED=1` and `VG_SIM_DDR5`, shows what tiles of another shape would do to the memory: here 64
bytes and 16 rows. The core goes on with its own tiles of 256 bytes and 8 rows, and the simulator moves every address on its way to the
memory model. So the traffic stays the same, and only pages and banks change. Texture cache lines have 64 bytes, so tiles
of 64 bytes or more don't need other lines; which lines share a set of the cache would change a little. `VG_SIM_TILE=0x1` gives rows,
and is within 0.2 % of the clocks of real rows. Tiles narrower than a line can't be tried this way.
`VG_SIM_DDR5_MODEL=ddr4` (with `VG_SIM_DDR5=3200`) and `lpddr5` (6400, 16 bits) are two more memories in Ramulator. `rtl-tiles` runs
the twelve jobs of `ddr5.py` with all shapes and memories, prints the matrix and writes `build/rtl/cosim/tiles.csv` or `tiles_ramulator.csv`.

Every target takes other parameters, for example `make rtl-test TEST=I VG_PARAMS="-GTC_LINE=32"`.

`testbench/cosim` links any program that uses the C model with the simulated RTL instead; see the
top of `vg_sim.cpp` for memory latency, bus stalls, resets and bus errors during operations, statistics
and waveforms.

## Synthesis

`syn/` takes the core to a layout in a 45 nm library, see `syn/README.md`. It hasn't been tried on an FPGA.
