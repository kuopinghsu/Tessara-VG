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
// File    : vg_assert.svh
// Project : Tessara-VG
// Purpose : Macros for the checks at the end of most modules (simulation only)
//
// The checks exist only if VG_ASSERT is defined, as all testbenches do.  Without it a module has no
// line more, so synthesis sees the same logic.  A check that fails prints its path, the
// message and the time, and stops the simulation.
//
// Names of the checks:  a_*  assertion   w_*  warning: legal, but probably not wanted
// Names of their logic: ck_*
//
// Kinds of checks:
//   protocol      a valid word stays until it is taken; AXI rules on both sides of the port
//   pipeline      words leave in the order in which they came, with their data; no stage loses one
//   completeness  what goes in comes out: a balance of edges, pixels, items, lines, operations
//   range         counters, pointers, states, colours, weights, coordinates, addresses
//   overflow      a sum, product or cast that drops bits has nothing in them; no counter wraps
//
// Use: include this file at the top of a source file and put the checks at the end of its module,
// both inside `ifdef VG_ASSERT.  The macros expect a clock clk and, but for VG_CHK_NR, a reset
// rst_n.
//
// In a generate loop, $past, $stable, $rose, $fell, |=> and VG_HOLD must not get signals that are
// declared in the loop: Verilator (5.047) then takes the past value of the first copy for all of
// them.  Signals of the module with the genvar as index are right.
//
// Macros
//   VG_CHK      condition in every clock outside of reset; error
//   VG_CHK_NR   the same for a module without reset
//   VG_WARN     the same as VG_CHK, but only a warning
//   VG_HOLD     valid/ready stream: a word that is not taken stays, unchanged
//   VG_BALANCE  what came in minus what went out: never negative, and 0 when all is quiet
//==================================================================================================
`ifndef VG_ASSERT_SVH
`define VG_ASSERT_SVH

// E holds in every clock outside of reset.
`define VG_CHK(N, E, M) \
  N: assert property (@(posedge clk) disable iff (!rst_n) E) else $error("%m: %s", M);

// The same for a module without reset.
`define VG_CHK_NR(N, E, M) \
  N: assert property (@(posedge clk) E) else $error("%m: %s", M);

`define VG_WARN(N, E, M) \
  N: assert property (@(posedge clk) disable iff (!rst_n) E) else $warning("%m: %s", M);

// Stream: a word that is not taken stays, unchanged.
`define VG_HOLD(N, V, R, D) \
  N``_v: assert property (@(posedge clk) disable iff (!rst_n) (V) && !(R) |=> (V)) \
      else $error("%m: valid falls before the word is taken"); \
  N``_d: assert property (@(posedge clk) disable iff (!rst_n) (V) && !(R) |=> $stable(D)) \
      else $error("%m: a waiting word changes");

// Balance S of what came in (I) and what went out (O): never below 0, and 0 when all is quiet (Q).
`define VG_BALANCE(N, S, I, O, Q) \
  logic signed [47:0] S; \
  always_ff @(posedge clk or negedge rst_n) \
    if (!rst_n) S <= '0; \
    else S <= S + 48'(I) - 48'(O); \
  N``_n: assert property (@(posedge clk) disable iff (!rst_n) S >= 0) \
      else $error("%m: more came out than went in (%0d)", S); \
  N``_z: assert property (@(posedge clk) disable iff (!rst_n) (Q) |-> S == 0) \
      else $error("%m: %0d are missing at the end", S);

`endif
