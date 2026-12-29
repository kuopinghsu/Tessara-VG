//==================================================================================================
// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Kuoping Hsu
//
// Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except
// in compliance with the License.  You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software distributed under the License
// is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express
// or implied.  See the License for the specific language governing permissions and limitations
// under the License.
//==================================================================================================
// File    : vg_area.sv
// Project : Tessara-VG
// Module  : vg_area
// Purpose : The part of the surface that an operation can draw to
// Used by : vg_core
// C model : area_setup() in sw/cmodel/vg_core.c
//
// The smallest rectangle around all scissor rectangles, cut to the surface; without a scissor the
// whole surface.  The tilers leave out everything outside, so a small operation on a large surface
// takes no longer than on a small one.  Pixels between the rectangles are left out by vg_raster.
//
// It takes the registers after start, eight rectangles per clock, while vg_ctl waits for the copies
// of the configuration: the area is there 9 clocks after start, before the first edge needs it.
//
//   g -> 1 eight rectangles -> 2 empty ones out -> 3 two boxes -> 4 one box, all groups -> 5 area
//
// Interface
//   start, t      find the area for tiler t; only while busy is 0
//   w .. rect     surface size and scissor, from the registers; constant while busy is 1
//   busy          1: the area will not be there in the next clock
//   ar[t]         result: x0 <= x < x1, y0 <= y < y1; some = 0: nothing can be drawn
//
// Up to 32 rectangles in four groups of eight.  Empty rectangles, and those from sc_n on, don't
// count.  Every tiler keeps its area until its next operation.  Only the control has a reset.
//==================================================================================================

`ifdef VG_ASSERT
`include "vg_assert.svh"
`endif

module vg_area
  import vg_pkg::*;
#(
  parameter  int NT = 2,                       // tilers
  localparam int TW = NT > 1 ? $clog2(NT) : 1
) (
  // clock and reset
  input  logic                        clk,
  input  logic                        rst_n,
  // control
  input  logic                        start,  // find the area for tiler t
  input  logic  [TW-1:0]              t,
  output logic                        busy,   // it will not be there in the next clock
  // registers, constant from start on
  input  logic  [XW-1:0]              w,      // surface size
  input  logic  [XW-1:0]              h,
  input  logic                        sc_en,  // scissor enabled
  input  logic  [   5:0]              sc_n,   // number of rectangles
  input  logic  [  31:0][3:0][XW-1:0] rect,   // x0 y0 x1 y1 in 0 1 2 3
  // area, one for each tiler: constant until its next operation
  output area_t [NT-1:0]              ar
);

  localparam int R = 8;  // rectangles per clock
  typedef logic [3:0][XW-1:0] box_t;  // x0 y0 x1 y1 in 0 1 2 3
  localparam box_t NONE = {{2{XW'(0)}}, {2{~XW'(0)}}};  // contains nothing

  // the smallest box around two
  function automatic box_t join2(input box_t a, input box_t b);
    for (int i = 0; i < 2; i++) begin
      join2[i]   = a[i] < b[i] ? a[i] : b[i];
      join2[i+2] = a[i+2] > b[i+2] ? a[i+2] : b[i+2];
    end
  endfunction

  // ---- control: the stages of the pipeline ------------------------------------------------------
  logic          run;  // a group is read
  logic [   1:0] g;  // its number
  logic [   4:1] v;  // the stage holds a group
  logic [   3:1] f;  // .. the first one
  logic [TW-1:0] tq;  // tiler
  assign busy = run || v[3:1] != 0;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      run <= 1'b0;
      g   <= '0;
      v   <= '0;
    end else begin
      if (start) run <= 1'b1;
      else if (g == 2'd3) run <= 1'b0;
      g <= run ? g + 1'b1 : '0;
      v <= {v[3:1], run};
    end

  always_ff @(posedge clk) begin
    f <= {f[2:1], g == 2'd0};
    if (start) tq <= t;
  end

  // ---- the box around the rectangles ------------------------------------------------------------
  box_t [R-1:0] p1, p2;  // rectangles; empty ones and those not in use are NONE
  logic [R-1:0] in1;  // the rectangle is in use
  box_t [  1:0] p3;
  box_t acc, a;  // box around all groups so far; box to use

  always_ff @(posedge clk) begin
    for (int k = 0; k < R; k++) begin
      p1[k]  <= rect[{g, 3'(k)}];
      in1[k] <= 6'({g, 3'(k)}) < sc_n;
      p2[k]  <= in1[k] && p1[k][0] < p1[k][2] && p1[k][1] < p1[k][3] ? p1[k] : NONE;
    end
    for (int k = 0; k < 2; k++) begin
      p3[k] <= join2(join2(p2[4*k], p2[4*k+1]), join2(p2[4*k+2], p2[4*k+3]));
    end
    if (v[3]) acc <= join2(f[3] ? NONE : acc, join2(p3[0], p3[1]));
  end

  // ---- cut to the surface -----------------------------------------------------------------------
  assign a = sc_en ? acc : ~NONE;

  always_ff @(posedge clk)
    if (v[4]) begin
      ar[tq].some <= a[0] < a[2] && a[0] < w && a[1] < a[3] && a[1] < h;
      ar[tq].x0   <= a[0];
      ar[tq].y0   <= a[1];
      ar[tq].x1   <= a[2] < w ? a[2] : w;
      ar[tq].y1   <= a[3] < h ? a[3] : h;
    end

`ifdef VG_ASSERT
  // ---- checks: see vg_assert.svh ----------------------------------------------------------------
  `VG_CHK(a_start, start |-> !busy, "the last area is still in work")
  `VG_CHK(a_number, sc_n <= 6'd32, "number of rectangles")
  `VG_CHK(a_stable, busy |-> $stable({w, h, sc_en, sc_n, rect}), "a register changes")
  for (genvar i = 0; i < NT; i++) begin : g_ck
    wire ck_in = ar[i].x1 <= XW'(MAX_DIM) && ar[i].y1 <= XW'(MAX_DIM);
    wire ck_size = ar[i].x0 < ar[i].x1 && ar[i].y0 < ar[i].y1;
    // only a new area: before the first operation it has any value
    `VG_CHK(a_area, $past(v[4] && tq == TW'(i)) && ar[i].some |-> ck_in && ck_size,
            "area is empty or too large")
    `VG_CHK(a_other, $past(v[4] && tq != TW'(i)) |-> $stable(ar[i]), "area of the other tiler")
  end
`endif
endmodule
