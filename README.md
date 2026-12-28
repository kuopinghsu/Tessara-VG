# Tessara-VG

Tessara-VG is a dedicated 2D vector graphics hardware accelerator designed around the [OpenVG 1.1](docs/openvg_1_1_spec.md)
specification. It combines tile-based rendering, fixed-point graphics processing, and an efficient memory architecture for
FPGA and ASIC integration.

Developed in SystemVerilog with a bit-exact C reference model, Tessara-VG provides a hardware foundation for embedded
graphics, human-machine interfaces (HMI), and heterogeneous computing platforms.

The name Tessara combines *tessellation* and *architecture*.

The core draws paths, gradients, images and text with anti-aliasing. A driver, a FreeType adapter, test benches and a flow
to a 45 nm layout come with it.

![Block diagram](docs/images/block_diagram.svg)

## Features

- Paths with lines, quadratic and cubic curves and arcs; non-zero and even-odd fill rule
- 1, 8 or 32 samples per pixel for anti-aliasing; surfaces with 1, 4 or 32 colour samples per pixel
- Solid colours, linear and radial gradients, patterns and images with affine or perspective transformation
- Nearest, bilinear and elliptical filters with mip levels; mask, colour transformation, 10 blend modes, 32 scissor rectangles
- Surfaces up to 16384 x 16384 pixels, 1 to 32 bits per pixel, sRGB or linear
- Front end and back end work on different operations at the same time; command lists in memory
- Configurable texture and mask caches; optional tiled memory layout for fewer DRAM page misses
- One 128-bit AXI4 master, one AXI4-Lite slave for the registers, one interrupt, one clock
- Integer arithmetic only: registers and paths hold IEEE 754 numbers, which the core converts on entry

An opaque solid fill takes 0.27 clocks per pixel, a linear gradient or a bilinear image 1.09. The
[datasheet](docs/datasheet.pdf) has more figures.

The core comes in two sizes that draw the same pictures: the full one, and a small one (`+define+VG_SMALL`) with about 60 % of the area
that takes 1.0 to 3.6 times as many clocks, twice as many for the Khronos tiger 512 pixels wide. See the
[comparison](rtl/README.md#full-and-small-size).

## Status

- The C model passes the Khronos [conformance tests](https://github.com/KhronosGroup/OpenVG-CTS) in all 48 configurations, scored with
  the limits of the suite against pictures of the reference implementation. See [below](#conformance-tests) for the pictures that
  Khronos publishes.
- The RTL gives the same bytes as the C model in all of these tests, and in random tests with resets and bus errors.
- The RTL has been verified in simulation with Verilator only, neither on an FPGA nor in silicon.
- The layout in `syn/` aims at 500 MHz in a 45 nm library for teaching, so it is a guide only.

This project isn't a product certified by Khronos. OpenVG is a trademark of the Khronos Group Inc.

## Folders

| Folder | Contents |
|---|---|
| [`rtl/`](rtl/README.md) | the core; `vg_top.sv` is the block to integrate |
| `sw/cmodel/` | C model: `vg_core.c` is the reference for the RTL, `vg_openvg.c` the OpenVG, VGU and EGL functions on top of it |
| `sw/driver/` | driver, register definitions (`vg_reg.h`), FreeType adapter (`vg_ft.h`) and renderer module (`vg_ft_render.h`) |
| `sw/examples/` | example programs |
| `sw/ri/` | reference implementation by Khronos |
| `sw/OpenVG-CTS/` | conformance tests by Khronos: a link (git submodule) to [KhronosGroup/OpenVG-CTS](https://github.com/KhronosGroup/OpenVG-CTS); the folder `1.1_CTS` is used, unchanged |
| `sw/scripts/` | our build of these tests and the scripts that compare and score their answers |
| `testbench/` | unit tests, and the simulation of the core next to the C model |
| [`syn/`](syn/README.md) | synthesis, place and route, design rule check with open-source tools |
| `docs/` | datasheet, OpenVG specification |

## Getting started

The C model needs a C and C++ compiler, `make` and Python 3 with NumPy; the RTL simulation needs
[Verilator](https://verilator.org) as well. Docker is only needed for the layout and to build the datasheet. Everything
has been tested on macOS with Verilator 5.047; the simulation links with `libc++`.

```bash
make help                     # all targets
make -C sw run                # examples on the reference implementation and on the C model
make tiger                    # one picture on the reference, the C model and the RTL, in build/tiger
make rtl-check                # lint, unit tests, examples and random tests of the RTL
```

`make freetype` draws text from a font file; it needs the FreeType library.

### Conformance tests

The tests come from the repository of Khronos. Get them once, about 30 MB:

```bash
make cts-setup                # into sw/OpenVG-CTS, only the folders that are needed
make rtl-test TEST=A10101     # one test on the C model and the RTL
```

The whole suite takes much longer:

```bash
make cts                      # C model against the reference implementation
make rtl-cts                  # RTL against the C model, byte for byte; some hours
```

`make cmodel-compare OFFICIAL=1` scores the same answers against the pictures that Khronos publishes with the suite. Without
anti-aliasing all 57,152 answers pass there as well. With anti-aliasing 4,476 of 114,304 don't, and the reference
implementation misses the limits in the same tests: the published pictures for these configurations were made without
anti-aliasing, each is the same file as the one for the configuration without it.

## Using the core

Read the [datasheet](docs/datasheet.pdf) first: signals, clock and reset, registers, operation, memory layout and a
checklist for integration. `sw/examples/freetype/main.c` shows the driver at work, from the first register to a page of
text in one command list.

The core only fills paths: the OpenVG layer in `sw/cmodel` turns strokes into polygons, and FreeType loads the outlines
of text.

If you change the core, change `sw/cmodel/vg_core.c` and `rtl/` together: they must give the same bytes.

## Licence

Copyright (C) 2026 Kuoping Hsu

Tessara-VG is licensed under the [Apache License, Version 2.0](LICENSE). You may use, change and pass it on, also in
products and as hardware, if you keep the notices and say what you have changed. The licence contains a grant of patent
rights by the contributors. The software and the hardware description are distributed on an "AS IS" basis, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the licence for details.

These parts are the work of others. The licence above doesn't apply to them; they keep their own terms:

| Part | Terms |
|---|---|
| `sw/ri/` | Khronos Group, [permissive licence](sw/ri/license.txt); the path data of the tiger is under the GNU GPL, version 2 |
| `sw/examples/07_tiger/`: `main.c`, `tiger.c`, `tiger.h` | the same as `sw/ri/` |
| `sw/OpenVG-CTS/` | Khronos Group, [Apache License 2.0](https://github.com/KhronosGroup/OpenVG-CTS/blob/main/LICENSE); the notice at the top of the source files is older |
| `docs/openvg_1_1_spec.*` | Khronos Group; the header files printed in it have a permissive licence |
| `syn/lib/` | made by [OpenRAM](https://github.com/VLSIDA/OpenRAM) (BSD 3-Clause) from its FreePDK45 kit (Apache 2.0) |

The path data of the tiger can't be licensed together with this project: the Free Software Foundation regards the
Apache License 2.0 and the GNU GPL, version 2, as incompatible. `make tiger` is fine for your own use, but don't pass on
the programs that it builds.
