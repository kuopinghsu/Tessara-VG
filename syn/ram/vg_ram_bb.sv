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
// File    : vg_ram_bb.sv
// Project : Tessara-VG
// Purpose : Ports of the cells that synthesis takes from a library: SRAM macros of macros.txt,
//           clock gate and latch of the Nangate library
//
// Black boxes, only for synthesis: their function comes from the Liberty files.  The macros have
// one write port (clk0, csb0, addr0, din0) and one read port (clk1, csb1, addr1, dout1); csb is
// active low.
//==================================================================================================

module vg_ram_64x128 (
  input  logic         clk0, csb0,
  input  logic [5:0]   addr0,
  input  logic [127:0] din0,
  input  logic         clk1, csb1,
  input  logic [5:0]   addr1,
  output logic [127:0] dout1
);
endmodule

module vg_ram_256x32 (
  input  logic        clk0, csb0,
  input  logic [7:0]  addr0,
  input  logic [31:0] din0,
  input  logic        clk1, csb1,
  input  logic [7:0]  addr1,
  output logic [31:0] dout1
);
endmodule

module vg_ram_512x16 (
  input  logic        clk0, csb0,
  input  logic [8:0]  addr0,
  input  logic [15:0] din0,
  input  logic        clk1, csb1,
  input  logic [8:0]  addr1,
  output logic [15:0] dout1
);
endmodule

module vg_ram_512x32 (
  input  logic        clk0, csb0,
  input  logic [8:0]  addr0,
  input  logic [31:0] din0,
  input  logic        clk1, csb1,
  input  logic [8:0]  addr1,
  output logic [31:0] dout1
);
endmodule

module vg_ram_1024x32 (
  input  logic        clk0, csb0,
  input  logic [9:0]  addr0,
  input  logic [31:0] din0,
  input  logic        clk1, csb1,
  input  logic [9:0]  addr1,
  output logic [31:0] dout1
);
endmodule

module CLKGATE_X1 (
  input  logic CK, E,
  output logic GCK
);
endmodule

module DLH_X1 (
  input  logic G, D,
  output logic Q
);
endmodule
