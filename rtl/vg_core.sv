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
// File    : vg_core.sv
// Project : Tessara-VG
// Module  : vg_core
// Purpose : OpenVG accelerator without its SRAMs
// Used by : vg_top
// C model : vgc_draw(), vgc_clear(), vgc_resolve() in sw/cmodel/vg_core.c
//
// AXI4-Lite registers, AXI4 master, one interrupt, and one group of ports for each kind of SRAM.
// This file connects the units and holds the set-up of a draw.  vg_ctl controls the order of the
// operations.
//
//   registers (vg_regs)
//       |  start
//   front end -> edge store -> rasteriser -+-> dispatch -> mask -> shade -> split -> blend
//   (vg_fe)      (vg_tiler)    (vg_raster) |   (vg_pixel.sv ........................)  (vg_rop)
//                     coverage buffer -----+
//                     (vg_resolve)
//       |            |             |                       |        |                  |
//       +------------+-------------+------ vg_axi ---------+--------+------------------+
//
// AXI error: the operation is stopped, open transactions are finished, all units except the
// registers are reset, and the operation ends with an error and an interrupt (see control).
//
// SRAM ports: we/wa/wd write, re/ra/rd read, data one clock after re and held until the next re
// (see vg_sram).  Memories that are read in the same clock (FIFOs, delay lines, list heads) stay
// inside.
//
// Clients of vg_axi; the number is the AXI ID
//   read    0 path   1 edge buffer   2 coverage buffer   3 mask   4 texture   5 destination
//           6 command list
//   write   0 edge buffer   1 coverage buffer   2 destination
//
// Parameters: sizes of the edge store, the caches and the FIFOs, and the number of tilers.
// Defaults come from vg_pkg; an illegal value stops the build with a message.  They change size and
// speed, never the picture.
//
// Limits: surface 16384 x 16384 pixels, 32 samples per pixel, 262144 edges per shape, 15 mip
// levels, 258 stops per ramp, 32 scissor rectangles.
//
// Clock and reset: one clock, rising edge.  rst_n is asserted at any time and must be released
// synchronously to clk; vg_top has a synchroniser for that.  After reset the core writes the
// register copy (2048 clocks) and clears the winding SRAMs (512 clocks); until then the slave
// accepts nothing.
//==================================================================================================

`ifdef VG_ASSERT
`include "vg_assert.svh"
`endif

module vg_core
  import vg_pkg::*, vg_rom_pkg::*;
#(
  parameter int EAW = OPT_EAW,  // edge store: 2^EAW edges
  parameter int LANES = OPT_LANES,  // samples tested per clock: 8, 16, 32
  parameter int TILERS = OPT_TILERS,  // 2: the front end works one operation ahead; 1: it doesn't
  // texture cache, 4 banks
  parameter int TC_SIZE = OPT_TC_SIZE,  // bytes, a power of 2
  parameter int TC_WAYS = OPT_TC_WAYS,  // ways: 1, 2, 4, 8, 16
  parameter int TC_LINE = OPT_TC_LINE,  // bytes per line: 16, 32, 64, 128
  // mask cache, 1 bank
  parameter int MC_SIZE = OPT_MC_SIZE,  // bytes, a power of 2
  parameter int MC_WAYS = OPT_MC_WAYS,  // ways
  parameter int MC_LINE = OPT_MC_LINE,  // bytes per line
  // FIFOs of the memory interface, powers of 2
  // texture lines in flight, 4 to 128
  parameter int TC_RD = OPT_TC_RD != 0 ? OPT_TC_RD : 2048 / TC_LINE,
  parameter int DST_RD = OPT_DST_RD,  // destination lines in flight, 2 to 128
  parameter int RQD = OPT_RQD,  // read requests
  parameter int WQD = OPT_WQD,  // lines to write, 2 to 128
  // derived: SRAM sizes
  localparam int TC_SW = $clog2(TC_SIZE / (4 * TC_WAYS * TC_LINE)),  // log2 of the sets per bank
  localparam int TC_AW = 32 - $clog2(TC_LINE),  // bits of a line address (tag)
  localparam int TC_RAW = TC_SW + $clog2(TC_WAYS),  // address bits of a line SRAM
  localparam int TC_DW = 8 * TC_LINE,  // bits per line
  localparam int MC_SW = $clog2(MC_SIZE / (MC_WAYS * MC_LINE)),  // the same for the mask cache
  localparam int MC_AW = 32 - $clog2(MC_LINE),
  localparam int MC_RAW = MC_SW + $clog2(MC_WAYS),
  localparam int MC_DW = 8 * MC_LINE,
  // link: valid, edge number, last tile column
  localparam int LKW = EAW + 1 + $clog2(MAX_DIM / TILE_W)
) (
  // clock and reset
  input  logic                                       clk,        // rising edge only
  // asynchronous assertion, synchronous release (vg_top)
  input  logic                                       rst_n,
  // AXI4-Lite slave: write address and data are taken in the same clock
  input  logic                                       s_awvalid,
  output logic                                       s_awready,
  input  logic [       14:0]                         s_awaddr,   // byte address, whole words only
  input  logic                                       s_wvalid,
  output logic                                       s_wready,
  input  logic [       31:0]                         s_wdata,
  input  logic [        3:0]                         s_wstrb,    // not used: whole words only
  output logic                                       s_bvalid,
  input  logic                                       s_bready,
  output logic [        1:0]                         s_bresp,    // always OKAY
  // AXI4-Lite slave: one read at a time
  input  logic                                       s_arvalid,
  output logic                                       s_arready,
  input  logic [       14:0]                         s_araddr,   // byte address
  output logic                                       s_rvalid,
  input  logic                                       s_rready,
  output logic [       31:0]                         s_rdata,
  output logic [        1:0]                         s_rresp,    // always OKAY
  // interrupt, level, high while an enabled bit of IRQ_STATUS is set
  output logic                                       irq,
  // AXI4 master, 128 bits, INCR bursts of 1 to 8 beats: read address
  output logic                                       m_arvalid,
  input  logic                                       m_arready,
  output logic [       31:0]                         m_araddr,
  output logic [        3:0]                         m_arid,     // client number, 0 to 6
  output logic [        7:0]                         m_arlen,    // beats - 1
  output logic [        2:0]                         m_arsize,   // always 16 bytes per beat
  output logic [        1:0]                         m_arburst,  // always INCR
  // AXI4 master: read data; data of different IDs may be interleaved
  input  logic                                       m_rvalid,
  output logic                                       m_rready,   // always 1
  input  logic [      127:0]                         m_rdata,
  input  logic [        3:0]                         m_rid,
  input  logic                                       m_rlast,
  input  logic [        1:0]                         m_rresp,    // bit 1: error
  // AXI4 master: write address, bursts of 1 to 4 beats
  output logic                                       m_awvalid,
  input  logic                                       m_awready,
  output logic [       31:0]                         m_awaddr,
  output logic [        3:0]                         m_awid,     // client number, 0 to 2
  output logic [        7:0]                         m_awlen,    // beats - 1
  output logic [        2:0]                         m_awsize,   // always 16 bytes per beat
  output logic [        1:0]                         m_awburst,  // always INCR
  // AXI4 master: write data
  output logic                                       m_wvalid,
  input  logic                                       m_wready,
  output logic [      127:0]                         m_wdata,
  output logic [       15:0]                         m_wstrb,
  output logic                                       m_wlast,
  // AXI4 master: write response
  input  logic                                       m_bvalid,
  output logic                                       m_bready,   // always 1
  input  logic [        3:0]                         m_bid,
  input  logic [        1:0]                         m_bresp,    // bit 1: error
  // SRAM: texture cache tags, 4 banks, 2^TC_SW words of TC_WAYS tags, write enable per way
  output logic [        3:0][TC_WAYS-1:0]            tct_we,
  output logic [        3:0][  TC_SW-1:0]            tct_wa,
  output logic [        3:0][  TC_AW-1:0]            tct_wd,
  output logic [        3:0]                         tct_re,
  output logic [        3:0][  TC_SW-1:0]            tct_ra,
  input  logic [        3:0][TC_WAYS-1:0][TC_AW-1:0] tct_rd,
  // SRAM: texture cache lines, 4 banks, one write data bus
  output logic [        3:0]                         tcd_we,
  output logic [        3:0][ TC_RAW-1:0]            tcd_wa,
  output logic [  TC_DW-1:0]                         tcd_wd,
  output logic [        3:0]                         tcd_re,
  output logic [        3:0][ TC_RAW-1:0]            tcd_ra,
  input  logic [        3:0][  TC_DW-1:0]            tcd_rd,
  // SRAM: mask cache tags, write enable per way
  output logic [MC_WAYS-1:0]                         mct_we,
  output logic [  MC_SW-1:0]                         mct_wa,
  output logic [  MC_AW-1:0]                         mct_wd,
  output logic                                       mct_re,
  output logic [  MC_SW-1:0]                         mct_ra,
  input  logic [MC_WAYS-1:0][  MC_AW-1:0]            mct_rd,
  // SRAM: mask cache lines
  output logic                                       mcd_we,
  output logic [ MC_RAW-1:0]                         mcd_wa,
  output logic [  MC_DW-1:0]                         mcd_wd,
  output logic                                       mcd_re,
  output logic [ MC_RAW-1:0]                         mcd_ra,
  input  logic [  MC_DW-1:0]                         mcd_rd,
  // SRAM: edges, 2^EAW words per tiler
  output logic [ TILERS-1:0]                         edg_we,
  output logic [ TILERS-1:0][    EAW-1:0]            edg_wa,
  output logic [ TILERS-1:0][ EDGE_W-1:0]            edg_wd,
  output logic [ TILERS-1:0]                         edg_re,
  output logic [ TILERS-1:0][    EAW-1:0]            edg_ra,
  input  logic [ TILERS-1:0][ EDGE_W-1:0]            edg_rd,
  // SRAM: links of the edge lists, 2^EAW words per tiler
  output logic [ TILERS-1:0]                         lnk_we,
  output logic [ TILERS-1:0][    EAW-1:0]            lnk_wa,
  output logic [ TILERS-1:0][    LKW-1:0]            lnk_wd,
  output logic [ TILERS-1:0]                         lnk_re,
  output logic [ TILERS-1:0][    EAW-1:0]            lnk_ra,
  input  logic [ TILERS-1:0][    LKW-1:0]            lnk_rd,
  // SRAM: winding deltas, 2 buffers x 32 samples, 512 words of 16 bits each
  output logic [        1:0][   NSMP-1:0]            wnd_we,
  output logic [        1:0][   NSMP-1:0][      8:0] wnd_wa,
  output logic [        1:0][   NSMP-1:0][     15:0] wnd_wd,
  output logic [        1:0][   NSMP-1:0]            wnd_re,
  output logic [        1:0][   NSMP-1:0][      8:0] wnd_ra,
  input  logic [        1:0][   NSMP-1:0][     15:0] wnd_rd,
  // SRAM: gradient stops as written, 8 words for each of 258 stops
  output logic                                       stp_we,
  output logic [       11:0]                         stp_wa,
  output logic [       32:0]                         stp_wd,
  output logic                                       stp_re,
  output logic [       11:0]                         stp_ra,
  input  logic [       32:0]                         stp_rd,
  // SRAM: gradient intervals, 258 words, two copies with one read port each
  output logic                                       rmp_we,
  output logic [        8:0]                         rmp_wa,
  output logic [ RAMP_W-1:0]                         rmp_wd,
  output logic                                       rmp_re,
  output logic [        1:0][        8:0]            rmp_ra,
  input  logic [        1:0][ RAMP_W-1:0]            rmp_rd,
  // SRAM: destination lines, 2 banks x 16 lines, write enable per bit (wm)
  output logic [        1:0]                         dst_we,
  output logic [        1:0][        3:0]            dst_wa,
  output logic [        1:0][     LW-1:0]            dst_wm,
  output logic [        1:0][     LW-1:0]            dst_wd,
  output logic                                       dst_re,
  output logic [        3:0]                         dst_ra,
  input  logic [        1:0][     LW-1:0]            dst_rd,
  // SRAM: copy of the registers for reading back, 2048 words
  output logic                                       reg_we,
  output logic [       10:0]                         reg_wa,
  output logic [       31:0]                         reg_wd,
  output logic                                       reg_re,
  output logic [       10:0]                         reg_ra,
  input  logic [       31:0]                         reg_rd
);

  // ==== parameters ===============================================================================
  // Illegal values stop elaboration.  p2: power of two.
  function automatic logic p2(input int n);
    return n > 0 && (n & (n - 1)) == 0;
  endfunction
  if (!p2(
          TC_LINE
      ) || TC_LINE < 16 || TC_LINE > 128 || !p2(
          MC_LINE
      ) || MC_LINE < 16 || MC_LINE > 128) begin : g_c0
    $error("cache line: 16, 32, 64 or 128 bytes");
  end
  if (!p2(TC_WAYS) || TC_WAYS > 16 || !p2(MC_WAYS) || MC_WAYS > 16) begin : g_c1
    $error("cache ways: 1, 2, 4, 8 or 16");
  end
  if (!p2(TC_SIZE) || TC_SIZE < 8 * TC_WAYS * TC_LINE || TC_SW > 14) begin : g_c2
    $error("TC_SIZE: a power of 2, 2 to 16384 sets in each of 4 banks");
  end
  if (!p2(MC_SIZE) || MC_SIZE < 2 * MC_WAYS * MC_LINE || MC_SW > 14) begin : g_c3
    $error("MC_SIZE: a power of 2, 2 to 16384 sets");
  end
  if (!p2(
          TC_RD
      ) || TC_RD < 4 || TC_RD > 128 || !p2(
          DST_RD
      ) || DST_RD < 2 || DST_RD > 128) begin : g_c4
    $error("TC_RD: 4 to 128, DST_RD: 2 to 128, powers of 2");
  end
  if (LANES != 8 && LANES != 16 && LANES != 32) begin : g_c8
    $error("LANES: 8, 16 or 32");
  end
  if (TILERS != 1 && TILERS != 2) begin : g_c6
    $error("TILERS: 1 or 2");
  end
  if (!p2(RQD) || RQD < 2 || !p2(WQD) || WQD < 2 || WQD > 128) begin : g_c5
    $error("RQD, WQD: a power of 2, 2 or more");
  end
  // not more: shapes in the blend unit are told apart by a number of 8 bits
  if (!p2(OPT_AHEAD) || OPT_AHEAD < 8 || OPT_AHEAD > 128) begin : g_c9
    $error("VG_AHEAD: 8 to 128, a power of 2");
  end
  if (EAW < 6 || EAW > 14) begin : g_c10
    $error("EAW: 6 to 14");
  end
  if (OPT_PERSP_UNITS < 1 || OPT_SCALE_UNITS < 1 || OPT_FILTER_UNITS < 1 || OPT_EWA_ENGINES < 1 ||
      OPT_EDGE_UNITS < 1 || OPT_ROOT_UNITS < 1) begin : g_c7
    $error("VG_*_UNITS, VG_EWA_ENGINES: 1 or more");
  end

  // between the AXI4-Lite slave and the registers
  logic wr_v, wr_r;  // write: address and data present; registers can take it
  logic [31:0] rd_d;  // read data, one clock after the address
  logic        rpend;  // a read was accepted in the last clock

  // ==== registers ================================================================================
  // r: as the registers stand; bk: copy for the back part of the core; both decoded by vg_regs
  localparam int TW = TILERS > 1 ? $clog2(TILERS) : 1;
  state_t r, bk;
  fe_cfg_t                                   fcfg;  // copy for the front end
  draw_t       [TILERS-1:0]                  tl_cfg;  // copies for the tilers
  draw_t                                     cfg;  // fields of bk
  logic        [      31:0][    3:0][XW-1:0] rect;  // scissor rectangles: x0 y0 x1 y1
  logic signed [       5:0][MF+28:0]         gm;  // gradient matrix
  logic signed [      31:0]                  g_rho;  // linear gradient: filter width
  logic signed [RF+1:0] g_fx, g_fy;  // radial gradient: focus
  logic signed [RF+10:0] g_d;  // radial gradient: 1 / (1 - fx^2 - fy^2)
  col_t solid_raw, solid;  // solid paint as written; premultiplied sRGB
  logic signed [3:0][       23:0]          xf_s;  // colour transform: scale
  logic signed [3:0][     CF+1:0]          xf_b;  // .. and bias
  tex_t        [1:0]                       tcfg;  // texture units: 0 image, 1 pattern
  level_t      [1:0][MAX_MIP-1:0]          tlvl;  // their mip levels
  logic signed [1:0][        8:0][MF+28:0] tm;  // surface -> texel matrices
  col_t [1:0] tfill_raw, tfill;  // tile fill colours as written; converted
  logic cache_en, rw_we, ramp_dirty, ramp_go, ramp_busy, ramp_done, init_done, wr_pend;
  logic go_path, go_clear, go_resolve, rel;  // commands; registers are free again
  logic busy, busy_f, busy_b, done, err;  // state, see vg_ctl
  logic list_go, list_busy, l_v, l_r;  // command list and its writes
  logic [31:0] list_addr, list_n, l_d;
  logic [14:0] l_a;
  logic        bus_err;  // the operation was stopped by an AXI error
  logic        resolving;  // the back part works on a resolve
  logic ld_f, ld_b, start_f, start, clear_f, run, attach, flush, ready;
  logic [TW-1:0] ft, bt;  // tiler of the front part, of the back part
  logic [ 8:0] rw_n;  // write to a gradient stop: number,
  logic [ 2:0] rw_k;  // component,
  logic [32:0] rw_d;  // and value
  logic [3:0] n_hit, n_miss;  // texture cache, this clock
  logic [TILERS-1:0][31:0] tl_edges;  // edges of the draw

  vg_regs u_regs (
    .clk,
    .rst_n,
    .sw_v     (wr_v),
    .sw_r     (wr_r),
    .sw_a     (s_awaddr),
    .sw_d     (s_wdata),
    .ls_v     (l_v),
    .ls_r     (l_r),
    .ls_a     (l_a),
    .ls_d     (l_d),
    .rd_v     (s_arvalid && s_arready),
    .rd_a     (s_araddr),
    .rd_d,
    .init_done,
    .wr_pend,
    .cfg      (r.cfg),
    .mtx      (r.mtx),
    .p_scale  (r.p_scale),
    .p_bias   (r.p_bias),
    .rect     (r.rect),
    .gm       (r.gm),
    .g_rho    (r.g_rho),
    .g_fx     (r.g_fx),
    .g_fy     (r.g_fy),
    .g_d      (r.g_d),
    .solid_raw(r.solid_raw),
    .xf_s     (r.xf_s),
    .xf_b     (r.xf_b),
    .tcfg     (r.tcfg),
    .tlvl     (r.tlvl),
    .tm       (r.tm),
    .tfill_raw(r.tfill_raw),
    .rw_we,
    .rw_n,
    .rw_k,
    .rw_d,
    .ramp_dirty,
    .ramp_done,
    .cache_en (r.cache_en),
    .go_path,
    .go_clear,
    .go_resolve,
    .rel,
    .list_go,
    .list_addr,
    .list_n,
    .list_busy,
    .busy,
    .busy_f,
    .busy_b,
    .done,
    .err,
    .bus_err,
    .n_edges  (resolving || bus_err ? 32'd0 : tl_edges[bt]),
    .n_hit,
    .n_miss,
    .irq,
    .reg_we,
    .reg_wa,
    .reg_wd,
    .reg_re,
    .reg_ra,
    .reg_rd
  );

  vg_ctx #(
    .NT(TILERS)
  ) u_ctx (
    .clk,
    .r,
    .ld_f,
    .ft,
    .ld_b,
    .f(fcfg),
    .t(tl_cfg),
    .b(bk)
  );

  assign cfg       = bk.cfg;
  assign rect      = bk.rect;
  assign gm        = bk.gm;
  assign g_rho     = bk.g_rho;
  assign g_fx      = bk.g_fx;
  assign g_fy      = bk.g_fy;
  assign g_d       = bk.g_d;
  assign solid_raw = bk.solid_raw;
  assign xf_s      = bk.xf_s;
  assign xf_b      = bk.xf_b;
  assign tcfg      = bk.tcfg;
  assign tlvl      = bk.tlvl;
  assign tm        = bk.tm;
  assign tfill_raw = bk.tfill_raw;
  assign cache_en  = bk.cache_en;

  // ==== AXI4-Lite slave ==========================================================================
  // A write needs address and data, and room for its response.
  assign wr_v      = s_awvalid && s_wvalid && (!s_bvalid || s_bready);
  assign s_awready = wr_v && wr_r;
  assign s_wready  = wr_v && wr_r;
  assign s_bresp   = 2'b00;
  assign s_rresp   = 2'b00;
  // A read waits until earlier writes have taken effect: STATUS shows a start at once.
  assign s_arready = init_done && !wr_pend && !rpend && !s_rvalid;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      s_bvalid <= 1'b0;
      s_rvalid <= 1'b0;
      rpend    <= 1'b0;
    end else begin
      if (wr_v && wr_r) s_bvalid <= 1'b1;
      else if (s_bready) s_bvalid <= 1'b0;
      rpend <= s_arvalid && s_arready;
      if (rpend) s_rvalid <= 1'b1;
      else if (s_rready) s_rvalid <= 1'b0;
    end

  always_ff @(posedge clk) if (rpend) s_rdata <= rd_d;

  // ==== memory clients ===========================================================================
  // Client numbers; they are also the AXI IDs.
  localparam int R_PATH = 0, R_EDGE = 1, R_COV = 2, R_MASK = 3, R_TEX = 4, R_DST = 5, R_LIST = 6;
  localparam int NR = 7;
  localparam int W_EDGE = 0, W_COV = 1, W_DST = 2, NW = 3;
  logic [NR-1:0] rq_v, rq_r, rs_v, rs_r;
  // MDW: longest line of all clients
  localparam int M1 = TC_DW > MC_DW ? TC_DW : MC_DW, MDW = M1 > LW ? M1 : LW;
  logic [NR-1:0][   27:0] rq_a;  // address / 16
  logic [NR-1:0][MDW-1:0] rs_d;
  logic [NR-1:0]          r_idle;
  logic [NW-1:0] wq_v, wq_r, w_done, w_idle;
  logic [NW-1:0][   LAW-1:0] wq_a;
  logic [NW-1:0][    LW-1:0] wq_d;
  logic [NW-1:0][LINE_B-1:0] wq_s;
  logic mem_busy, mem_err, mem_quiet, halt;
  logic unit_rst_n;  // reset of the units: a flip-flop, so it has no glitches

  vg_axi #(
    .NR(NR),
    .NW(NW),
    .DW(MDW),
    .RQD(RQD),
    .WQD(WQD),
    .RD({
      8'd4, 8'(DST_RD), 8'(TC_RD), 8'(256 / MC_LINE), 8'(DST_RD < 16 ? DST_RD : 16), 8'd16, 8'd4
    }),
    .RB({8'(LINE_B), 8'(LINE_B), 8'(TC_LINE), 8'(MC_LINE), 8'(LINE_B), 8'(LINE_B), 8'(LINE_B)})
  ) u_mem (
    .clk,
    .rst_n(unit_rst_n),
    .rq_v,
    .rq_r,
    .rq_a,
    .rs_v,
    .rs_r,
    .rs_d,
    .r_idle,
    .wq_v,
    .wq_r,
    .wq_a,
    .wq_d,
    .wq_s,
    .w_done,
    .w_idle,
    .busy (mem_busy),
    .halt,
    .err  (mem_err),
    .quiet(mem_quiet),
    .m_arvalid,
    .m_arready,
    .m_araddr,
    .m_arid,
    .m_arlen,
    .m_arsize,
    .m_arburst,
    .m_rvalid,
    .m_rready,
    .m_rdata,
    .m_rid,
    .m_rlast,
    .m_rresp,
    .m_awvalid,
    .m_awready,
    .m_awaddr,
    .m_awid,
    .m_awlen,
    .m_awsize,
    .m_awburst,
    .m_wvalid,
    .m_wready,
    .m_wdata,
    .m_wstrb,
    .m_wlast,
    .m_bvalid,
    .m_bready,
    .m_bid,
    .m_bresp
  );

  // Every client addresses its own lines; vg_axi takes byte addresses / 16.
  logic [LAW-1:0] pa_a, ed_a, co_a, ds_a, li_a;  // line addresses of the clients
  logic [MC_AW-1:0] ma_a;
  logic [TC_AW-1:0] tx_a;
  assign rq_a = {
    {li_a, 2'd0},
    {ds_a, 2'd0},
    28'(tx_a) << ($clog2(TC_LINE) - 4),
    28'(ma_a) << ($clog2(MC_LINE) - 4),
    {co_a, 2'd0},
    {ed_a, 2'd0},
    {pa_a, 2'd0}
  };

  // ==== command list =============================================================================
  vg_list u_list (
    .clk,
    .rst_n(unit_rst_n),
    .start(list_go),
    .addr (list_addr[31:6]),
    .n    (list_n),
    .halt,
    .busy (list_busy),
    .rq_v (rq_v[R_LIST]),
    .rq_r (rq_r[R_LIST]),
    .rq_a (li_a),
    .rs_v (rs_v[R_LIST]),
    .rs_r (rs_r[R_LIST]),
    .rs_d (rs_d[R_LIST][LW-1:0]),
    .w_v  (l_v),
    .w_r  (l_r),
    .w_a  (l_a),
    .w_d  (l_d)
  );

  // ==== control ==================================================================================
  logic fe_busy, bad, ras_busy, rv_busy, rop_idle;
  logic [TILERS-1:0] t_busy, t_done, t_err;
  logic j_v;  // edge or end of a tile at the rasteriser
  logic [21:0] pix_busy;  // pixels, one bit per section
  // memory traffic of the back part
  wire back_mem = !(r_idle[R_COV] && r_idle[R_MASK] && r_idle[R_TEX] && r_idle[R_DST] &&
      w_idle[W_COV] && w_idle[W_DST]);

  vg_ctl #(
    .NT(TILERS)
  ) u_ctl (
    .clk,
    .rst_n,
    .go_path,
    .go_clear,
    .go_resolve,
    .rel,
    .ld_f,
    .ft,
    .clear_f,
    .start_f,
    .fe_busy,
    .fe_bad   (bad),
    .t_busy,
    .t_done,
    .t_err,
    .ld_b,
    .start_b  (start),
    .run_b    (run),
    .resolving,
    .attach,
    .bt,
    .flush,
    .ready,
    .ras_busy (ras_busy || rv_busy || j_v),
    .pix_busy (pix_busy != 0),
    .rop_busy (!rop_idle),
    .memb_busy(back_mem),
    .mem_err,
    .mem_quiet,
    .mem_busy,
    .halt,
    .unit_rst_n,
    .busy,
    .busy_f,
    .busy_b,
    .done,
    .err,
    .bus_err
  );

  // Constant during an operation, from a register: valid one clock after start.
  logic sink;
  always_ff @(posedge clk) sink <= cfg.sink && !resolving;

  // ---- set-up: ramp table, fill colours, solid paint, constant source colour --------------------
  // Runs at the start of the back part of a draw, while the first edges arrive.  Conversions borrow
  // the colour pipeline of vg_shade; pixels wait until ready.
  // U_RAMP  build the ramp table, if a stop or the number of stops changed
  // U_FILL0, U_FILL1  tile fill colours of image and pattern
  // U_SOLID  solid paint
  // U_SRC  colour of a solid fill after all pixel stages, for the short cut in vg_dispatch
  // U_WAIT  until the ramp table is complete
  typedef enum logic [2:0] {
    U_IDLE,
    U_RAMP,
    U_FILL0,
    U_FILL1,
    U_SOLID,
    U_SRC,
    U_WAIT
  } ust_e;
  ust_e us;
  // conversion: active, start, result, started; start of U_SRC
  logic su, su_on, su_v, su_vq, su_vo, su_sent, cs_v;
  // conversion in, out; constant source colour; vg_shade output
  col_t su_d, su_dq, su_q, src, sh_s;
  cs_t su_to, su_tq;  // wanted encoding
  chan_t [2:0] srca, sh_a;  // alpha per channel of src, sh_s
  logic sh_v, sh_r, sh_pr;  // vg_shade output: valid, ready, valid pixel
  wire grad = cfg.paint == PT_LINEAR || cfg.paint == PT_RADIAL;  // paint is a gradient
  // all pixels have the same source colour
  wire src_const = !cfg.image_en && cfg.paint == PT_SOLID;
  // The conversion of this state is needed by the draw.
  wire need_su = us == U_FILL0 ? cfg.image_en : us == U_FILL1 ? cfg.paint == PT_PATTERN :
      us == U_SOLID && cfg.paint == PT_SOLID;
  assign su   = us == U_FILL0 || us == U_FILL1 || us == U_SOLID;
  assign su_v = su && need_su && !su_sent;
  assign su_d = us == U_FILL0 ? tfill_raw[0] : us == U_FILL1 ? tfill_raw[1] : solid_raw;

  always_comb begin
    su_to = us == U_FILL0 ? tcfg[0].fmt.cs : us == U_FILL1 ? tcfg[1].fmt.cs : '{
        lum: 1'b0,
        pre: 1'b1,
        srgb: 1'b1
    };
    su_to.pre = 1'b1;
  end

  // the pipeline of vg_shade gets the conversion from registers
  always_ff @(posedge clk or negedge unit_rst_n)
    if (!unit_rst_n) begin
      su_vq <= 1'b0;
      su_on <= 1'b0;
      ready <= 1'b0;
    end else begin
      su_vq <= su_v;
      su_on <= su;
      ready <= us == U_IDLE && run;
    end
  always_ff @(posedge clk) begin
    su_dq <= su_d;
    su_tq <= su_to;
  end

  assign ramp_go   = us == U_RAMP && grad && ramp_dirty && !su_sent;
  assign ramp_done = us == U_WAIT && !ramp_busy && grad;  // the table matches the registers
  assign cs_v      = us == U_SRC && !su_sent && src_const;

  always_ff @(posedge clk or negedge unit_rst_n)
    if (!unit_rst_n) begin
      us      <= U_IDLE;
      su_sent <= 1'b0;
    end else
      unique case (us)
        U_IDLE:
        if (start) begin
          us      <= U_RAMP;
          su_sent <= 1'b0;
        end
        U_RAMP:  us <= U_FILL0;
        U_FILL0:
        if (!need_su || su_vo) begin
          us      <= U_FILL1;
          su_sent <= 1'b0;
        end else su_sent <= 1'b1;
        U_FILL1:
        if (!need_su || su_vo) begin
          us      <= U_SOLID;
          su_sent <= 1'b0;
        end else su_sent <= 1'b1;
        U_SOLID:
        if (!need_su || su_vo) begin
          us      <= U_SRC;
          su_sent <= 1'b0;
        end else su_sent <= 1'b1;
        U_SRC:
        if (!src_const || sh_v) begin
          us      <= U_WAIT;
          su_sent <= 1'b0;
        end else su_sent <= 1'b1;
        default: if (!ramp_busy) us <= U_IDLE;
      endcase

  always_ff @(posedge clk) begin
    if (su_vo && us == U_FILL0) tfill[0] <= su_q;
    if (su_vo && us == U_FILL1) tfill[1] <= su_q;
    if (su_vo && us == U_SOLID) solid <= su_q;
    if (us == U_SRC && sh_v) begin
      src  <= sh_s;
      srca <= sh_a;
    end
  end

  // ==== geometry =================================================================================
  logic e_v, e_line, e_end, e_last;
  logic signed [VW-1:0] ex0, ey0, ex1, ey1;  // edge
  logic [TILERS-1:0] e_r;  // the tiler takes it

  vg_fe u_fe (
    .clk,
    .rst_n     (unit_rst_n),
    .start     (start_f),
    .clear     (clear_f),
    .path_addr (fcfg.path_addr),
    .path_words(fcfg.path_words),
    .w         (fcfg.w),
    .h         (fcfg.h),
    .mtx       (fcfg.mtx),
    .scale     (fcfg.scale),
    .bias      (fcfg.bias),
    .rq_v      (rq_v[R_PATH]),
    .rq_r      (rq_r[R_PATH]),
    .rq_a      (pa_a),
    .rs_v      (rs_v[R_PATH]),
    .rs_r      (rs_r[R_PATH]),
    .rs_d      (rs_d[R_PATH][LW-1:0]),
    .e_v,
    .e_r       (e_r[ft]),
    .e_x0      (ex0),
    .e_y0      (ey0),
    .e_x1      (ex1),
    .e_y1      (ey1),
    .e_line,
    .e_end,
    .e_last,
    .bad,
    .busy      (fe_busy)
  );

  // The part of the surface that the operation can draw to, for its tiler.
  area_t [TILERS-1:0] area;
  logic               area_busy;

  vg_area #(
    .NT(TILERS)
  ) u_area (
    .clk,
    .rst_n(unit_rst_n),
    .start(ld_f),
    .t    (ft),
    .busy (area_busy),
    .w    (r.cfg.w),
    .h    (r.cfg.h),
    .sc_en(r.cfg.sc_en),
    .sc_n (r.cfg.sc_n),
    .rect (r.rect),
    .ar   (area)
  );

  // Jobs for the rasteriser.
  typedef struct packed {
    logic          tile;       // end of a tile
    edge_t         e;          // edge
    logic [XW-1:0] y,     x;   // pixel row, left border of the tile
    logic [2:0]    g;          // sample group
    logic          first;      // first tile of the band
    logic [5:0]    c0,    c1;  // first and last pixel column of the shape in the tile
    logic          neu;        // first tile of a shape
  } job_t;
  job_t [TILERS-1:0] tj;  // at the output of the tilers
  logic [TILERS-1:0] tj_v, tj_r;
  logic [TILERS-1:0] bb_v;  // pulse: a shape is drawn,
  logic [TILERS-1:0][XW-1:0] xs, xe, ys, ye;  // .. its size
  logic [TILERS-1:0][3:0][XW-1:0] box;  // all shapes of the draw
  // The edge buffer in memory belongs to one tiler at a time (own).  The older draw goes first;
  // the younger one waits until the other needs the buffer no more.
  logic [TILERS-1:0] m_need, t_wv, t_rv, t_rr;
  logic [TILERS-1:0][LAW-1:0] t_wa, t_ra;
  logic [TILERS-1:0][    LW-1:0] t_wd;
  logic [TILERS-1:0][LINE_B-1:0] t_ws;
  logic [    TW-1:0]             own;
  wire  [    TW-1:0]             older = TILERS > 1 ? ~ft : '0;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) own <= '0;
    else own <= m_need[older] ? older : ft;
  assign wq_v[W_EDGE] = t_wv[own];
  assign wq_a[W_EDGE] = t_wa[own];
  assign wq_d[W_EDGE] = t_wd[own];
  assign wq_s[W_EDGE] = t_ws[own];
  assign rq_v[R_EDGE] = t_rv[own];
  assign ed_a         = t_ra[own];
  assign rs_r[R_EDGE] = t_rr[own];

  logic jc_r, j_r;  // the rasteriser takes a job, see u_jc; declared before their use in g_til
  for (genvar t = 0; t < TILERS; t++) begin : g_til
    vg_tiler #(
      .EAW  (EAW),
      .LANES(LANES)
    ) u_til (
      .clk,
      .rst_n  (unit_rst_n),
      .start  (start_f && ft == TW'(t)),
      .cfg    (tl_cfg[t]),
      .ar     (area[t]),
      .i_v    (e_v && ft == TW'(t)),
      .i_r    (e_r[t]),
      .i_x0   (ex0),
      .i_y0   (ey0),
      .i_x1   (ex1),
      .i_y1   (ey1),
      .i_line (e_line),
      .i_end  (e_end),
      .i_last (e_last),
      .m_need (m_need[t]),
      .m_ok   (own == TW'(t)),
      .wq_v   (t_wv[t]),
      .wq_r   (wq_r[W_EDGE] && own == TW'(t)),
      .wq_a   (t_wa[t]),
      .wq_d   (t_wd[t]),
      .wq_s   (t_ws[t]),
      .w_idle (w_idle[W_EDGE]),
      .rq_v   (t_rv[t]),
      .rq_r   (rq_r[R_EDGE] && own == TW'(t)),
      .rq_a   (t_ra[t]),
      .rs_v   (rs_v[R_EDGE] && own == TW'(t)),
      .rs_r   (t_rr[t]),
      .rs_d   (rs_d[R_EDGE][LW-1:0]),
      .j_v    (tj_v[t]),
      .j_r    (tj_r[t]),
      .j_tile (tj[t].tile),
      .j_e    (tj[t].e),
      .j_y    (tj[t].y),
      .j_g    (tj[t].g),
      .j_x    (tj[t].x),
      .j_first(tj[t].first),
      .j_c0   (tj[t].c0),
      .j_c1   (tj[t].c1),
      .j_new  (tj[t].neu),
      .xs     (xs[t]),
      .xe     (xe[t]),
      .ys     (ys[t]),
      .ye     (ye[t]),
      .bb_v   (bb_v[t]),
      .done   (t_done[t]),
      .err    (t_err[t]),
      .n_edges(tl_edges[t]),
      .busy   (t_busy[t]),
      .edg_we (edg_we[t]),
      .edg_wa (edg_wa[t]),
      .edg_wd (edg_wd[t]),
      .edg_re (edg_re[t]),
      .edg_ra (edg_ra[t]),
      .edg_rd (edg_rd[t]),
      .lnk_we (lnk_we[t]),
      .lnk_wa (lnk_wa[t]),
      .lnk_wd (lnk_wd[t]),
      .lnk_re (lnk_re[t]),
      .lnk_ra (lnk_ra[t]),
      .lnk_rd (lnk_rd[t])
    );

    // Bounding box of the draw: x0 y0 x1 y1 in 0 1 2 3.
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) box[t] <= {{2{XW'(0)}}, {2{~XW'(0)}}};
      else if (start_f && ft == TW'(t)) box[t] <= {{2{XW'(0)}}, {2{~XW'(0)}}};
      else if (bb_v[t]) begin
        if (xs[t] < box[t][0]) box[t][0] <= xs[t];
        if (ys[t] < box[t][1]) box[t][1] <= ys[t];
        if (xe[t] > box[t][2]) box[t][2] <= xe[t];
        if (ye[t] > box[t][3]) box[t][3] <= ye[t];
      end

    assign tj_r[t] = attach && jc_r && bt == TW'(t);

`ifdef VG_ASSERT
    // Edges from memory: each one gets the free entry that it takes.  The check is here because the
    // words are anything after a bus error, and the tiler doesn't know halt.
    `VG_CHK(a_load, !halt && u_til.load && u_til.l_go |-> u_til.e_we,
            "a free entry is used without an edge")
`endif
  end

  // The rasteriser takes the jobs of the operation in the back part, from a register.
  job_t j;
  vg_cut #(
    .W($bits(job_t))
  ) u_jc (
    .clk,
    .rst_n(unit_rst_n),
    .vi   (attach && tj_v[bt]),
    .ri   (jc_r),
    .d    (tj[bt]),
    .vo   (j_v),
    .ro   (j_r),
    .q    (j)
  );

  // Output of the rasteriser (rc), output of vg_resolve (vc), one of them (c).
  logic rc_v, rc_r, vc_v, vc_r, c_v, c_r;
  chunk_t rc, vc, c;

  vg_raster #(
    .LANES(LANES)
  ) u_ras (
    .clk,
    .rst_n  (unit_rst_n),
    .cfg,
    .rect,
    .j_v,
    .j_r,
    .j_tile (j.tile),
    .j_e    (j.e),
    .j_y    (j.y),
    .j_g    (j.g),
    .j_x    (j.x),
    .j_first(j.first),
    .j_c0   (j.c0),
    .j_c1   (j.c1),
    .j_new  (j.neu),
    .o_v    (rc_v),
    .o_r    (rc_r),
    .o_c    (rc),
    .busy   (ras_busy),
    .wnd_we,
    .wnd_wa,
    .wnd_wd,
    .wnd_re,
    .wnd_ra,
    .wnd_rd
  );

  // area of the coverage buffer that may be non-zero
  logic [XW-1:0] cx0, cy0, cx1, cy1;
  logic [XW-1:0] rx1, ry1;  // .. of this surface

  // Bounding box of all shapes drawn into the coverage buffer since the last resolve.  A draw adds
  // its box at its end, because a resolve in front of it may still be running before.  After a bus
  // error it is empty: software clears the buffer, and the next surface may be a smaller one.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      cx0 <= '1;
      cy0 <= '1;
      cx1 <= '0;
      cy1 <= '0;
    end else if (done && (resolving || bus_err)) begin
      cx0 <= '1;
      cy0 <= '1;
      cx1 <= '0;
      cy1 <= '0;
    end else if (done && sink) begin
      if (box[bt][0] < cx0) cx0 <= box[bt][0];
      if (box[bt][1] < cy0) cy0 <= box[bt][1];
      if (box[bt][2] > cx1) cx1 <= box[bt][2];
      if (box[bt][3] > cy1) cy1 <= box[bt][3];
    end
  // The shapes may be from a larger surface that was never resolved, for example when software draws
  // everything again after a bus error.  A resolve must stay inside of the buffer of this surface.
  // The copy cfg may take until start to settle (LAT in vg_ctl), so the limits are right one clock
  // later; the resolve unit starts then.
  logic rstart;
  always_ff @(posedge clk) begin
    rx1 <= cx1 < cfg.w ? cx1 : cfg.w;
    ry1 <= cy1 < cfg.h ? cy1 : cfg.h;
  end
  always_ff @(posedge clk or negedge unit_rst_n)
    if (!unit_rst_n) rstart <= 1'b0;
    else rstart <= start && resolving;

  vg_resolve u_res (
    .clk,
    .rst_n (unit_rst_n),
    .start (rstart),
    .cfg,
    .cx0,
    .cy0,
    .cx1   (rx1),
    .cy1   (ry1),
    .rq_v  (rq_v[R_COV]),
    .rq_r  (rq_r[R_COV]),
    .rq_a  (co_a),
    .rs_v  (rs_v[R_COV]),
    .rs_r  (rs_r[R_COV]),
    .rs_d  (rs_d[R_COV][LW-1:0]),
    .wq_v  (wq_v[W_COV]),
    .wq_r  (wq_r[W_COV]),
    .wq_a  (wq_a[W_COV]),
    .wq_d  (wq_d[W_COV]),
    .wq_s  (wq_s[W_COV]),
    .w_idle(w_idle[W_COV]),
    .o_v   (vc_v),
    .o_r   (vc_r),
    .o_c   (vc),
    .busy  (rv_busy)
  );

  // Coverage comes from the rasteriser or, for a resolve, from the coverage buffer.
  assign c_v  = resolving ? vc_v : rc_v;
  assign c    = resolving ? vc : rc;
  assign vc_r = resolving && c_r;
  assign rc_r = !resolving && c_r;

  // ==== pixels ===================================================================================
  logic dp_v, dp_r, dx_v, dx_r, mx_v, mx_r, sp_v, sp_r, op_v, op_r;
  logic d_b, m_b, k_b;  // busy: vg_dispatch, vg_mask, vg_split
  logic [15:0] s_b;  // .. vg_shade, one bit per section
  piece_t dp, sp;  // piece from vg_dispatch; piece for vg_split
  // pixel before the mask, after it, in front of vg_shade, after shading
  pix_t dx, mx, my, sh_o;
  logic my_v, my_r;
  op_t  op;  // operation on one memory line
  logic fast;  // short cut: whole spans, no pixel stages; constant during an operation
  always_ff @(posedge clk) fast <= (cfg.sink && !resolving) || (src_const && !cfg.mask_en);

  vg_dispatch u_dsp (
    .clk,
    .rst_n(unit_rst_n),
    .cfg,
    .sink,
    .fast,
    .ready,
    .src,
    .srca,
    .c_v,
    .c_r,
    .c,
    .p_v  (dp_v),
    .p_r  (dp_r),
    .p    (dp),
    .x_v  (dx_v),
    .x_r  (dx_r),
    .x    (dx),
    .busy (d_b)
  );

  vg_mask #(
    .CSW  (MC_SW),
    .CWAYS(MC_WAYS),
    .CLINE(MC_LINE)
  ) u_msk (
    .clk,
    .rst_n(unit_rst_n),
    .go   (start),
    .cfg,
    .i_v  (dx_v),
    .i_r  (dx_r),
    .i    (dx),
    .rq_v (rq_v[R_MASK]),
    .rq_r (rq_r[R_MASK]),
    .rq_a (ma_a),
    .rs_v (rs_v[R_MASK]),
    .rs_r (rs_r[R_MASK]),
    .rs_d (rs_d[R_MASK][MC_DW-1:0]),
    .o_v  (mx_v),
    .o_r  (mx_r),
    .o    (mx),
    .busy (m_b),
    .ct_we(mct_we),
    .ct_wa(mct_wa),
    .ct_wd(mct_wd),
    .ct_re(mct_re),
    .ct_ra(mct_ra),
    .ct_rd(mct_rd),
    .cd_we(mcd_we),
    .cd_wa(mcd_wa),
    .cd_wd(mcd_wd),
    .cd_re(mcd_re),
    .cd_ra(mcd_ra),
    .cd_rd(mcd_rd)
  );

  vg_cut #(
    .W($bits(pix_t))
  ) u_my (
    .clk,
    .rst_n(unit_rst_n),
    .vi   (mx_v),
    .ri   (mx_r),
    .d    (mx),
    .vo   (my_v),
    .ro   (my_r),
    .q    (my)
  );

  vg_shade #(
    .CSW  (TC_SW),
    .CWAYS(TC_WAYS),
    .CLINE(TC_LINE)
  ) u_shd (
    .clk,
    .rst_n  (unit_rst_n),
    .go     (start),
    .cache_en,
    .cfg,
    .gm,
    .g_rho,
    .g_fx,
    .g_fy,
    .g_d,
    .rw_we,
    .rw_n,
    .rw_k,
    .rw_d,
    .ramp_go,
    .ramp_busy,
    .tcfg,
    .tlvl,
    .tm,
    .tfill,
    .solid,
    .xf_s,
    .xf_b,
    .su     (su_on),
    .su_v   (su_vq),
    .su_d   (su_dq),
    .su_from('{lum: 1'b0, pre: 1'b0, srgb: 1'b1}),
    .su_to  (su_tq),
    .su_q,
    .su_vo,
    .cs_v,
    .i_v    (my_v),
    .i_r    (my_r),
    .i      (my),
    .rq_v   (rq_v[R_TEX]),
    .rq_r   (rq_r[R_TEX]),
    .rq_a   (tx_a),
    .rs_v   (rs_v[R_TEX]),
    .rs_r   (rs_r[R_TEX]),
    .rs_d   (rs_d[R_TEX][TC_DW-1:0]),
    .o_v    (sh_v),
    .o_r    (sh_r),
    .o      (sh_o),
    .o_s    (sh_s),
    .o_a    (sh_a),
    .busy   (s_b),
    .n_hit,
    .n_miss,
    .ct_we  (tct_we),
    .ct_wa  (tct_wa),
    .ct_wd  (tct_wd),
    .ct_re  (tct_re),
    .ct_ra  (tct_ra),
    .ct_rd  (tct_rd),
    .cd_we  (tcd_we),
    .cd_wa  (tcd_wa),
    .cd_wd  (tcd_wd),
    .cd_re  (tcd_re),
    .cd_ra  (tcd_ra),
    .cd_rd  (tcd_rd),
    .stp_we,
    .stp_wa,
    .stp_wd,
    .stp_re,
    .stp_ra,
    .stp_rd,
    .rmp_we,
    .rmp_wa,
    .rmp_wd,
    .rmp_re,
    .rmp_ra,
    .rmp_rd
  );

  assign sh_r  = us == U_SRC || (!fast && sp_r);
  assign sh_pr = sh_v && us != U_SRC;

  // A shaded pixel becomes a piece of one pixel with all its samples.
  always_comb begin
    if (fast) sp = dp;
    else begin
      sp.sh = sh_o.sh;
      sp.y = sh_o.y;
      sp.cov = sh_o.cov;
      sp.s = sh_s;
      sp.a = sh_a;
      sp.it = cfg.ns == 1 ? (XW + 5)'(sh_o.x) : cfg.ns == 4 ? {3'd0, sh_o.x, 2'd0} : {sh_o.x, 5'd0};
      sp.m = cfg.ns == 1 ? 64'd1 : cfg.ns == 4 ? 64'(sh_o.smp[3:0]) : 64'(sh_o.smp);
    end
  end

  assign sp_v = fast ? dp_v : sh_pr;
  assign dp_r = fast && sp_r;

  // The cut keeps the splitter's ready, which depends on the piece, out of the pixel pipeline.
  logic sq_v, sq_r;
  piece_t sq;

  vg_cut #(
    .W($bits(piece_t))
  ) u_sq (
    .clk,
    .rst_n(unit_rst_n),
    .vi   (sp_v),
    .ri   (sp_r),
    .d    (sp),
    .vo   (sq_v),
    .ro   (sq_r),
    .q    (sq)
  );

  vg_split u_spl (
    .clk,
    .rst_n(unit_rst_n),
    .cfg,
    .sink,
    .p_v  (sq_v),
    .p_r  (sq_r),
    .p    (sq),
    .o_v  (op_v),
    .o_r  (op_r),
    .o    (op),
    .busy (k_b)
  );

  assign pix_busy = {c_v, d_b, m_b, my_v, sq_v, k_b, s_b};


  vg_rop u_rop (
    .clk,
    .rst_n (unit_rst_n),
    .cfg,
    .c_sink(sink),
    .i_v   (op_v),
    .i_r   (op_r),
    .i     (op),
    .flush,
    .idle  (rop_idle),
    .rq_v  (rq_v[R_DST]),
    .rq_r  (rq_r[R_DST]),
    .rq_a  (ds_a),
    .rs_v  (rs_v[R_DST]),
    .rs_r  (rs_r[R_DST]),
    .rs_d  (rs_d[R_DST][LW-1:0]),
    .wq_v  (wq_v[W_DST]),
    .wq_r  (wq_r[W_DST]),
    .wq_a  (wq_a[W_DST]),
    .wq_d  (wq_d[W_DST]),
    .wq_s  (wq_s[W_DST]),
    .w_done(w_done[W_DST]),
    .dst_we,
    .dst_wa,
    .dst_wm,
    .dst_wd,
    .dst_re,
    .dst_ra,
    .dst_rd
  );

  wire unused = &{1'b0, s_wstrb, w_done[1:0], w_idle[2]};

`ifdef VG_ASSERT
  // ---- checks: see vg_assert.svh ----------------------------------------------------------------
  // ---- AXI4-Lite, this side ---------------------------------------------------------------------
  `VG_HOLD(a_b, s_bvalid, s_bready, s_bresp)
  `VG_HOLD(a_r, s_rvalid, s_rready, ({s_rdata, s_rresp}))
  `VG_BALANCE(a_writes, ck_wr, s_awvalid && s_awready, s_bvalid && s_bready, !s_bvalid)
  `VG_BALANCE(a_reads, ck_rd, s_arvalid && s_arready, s_rvalid && s_rready, !rpend && !s_rvalid)
  `VG_CHK(a_pair, (s_awvalid && s_awready) == (s_wvalid && s_wready), "address without data")
  // ---- AXI4-Lite, the processor -----------------------------------------------------------------
  `VG_HOLD(a_aw, s_awvalid, s_awready, s_awaddr)
  `VG_HOLD(a_w, s_wvalid, s_wready, ({s_wdata, s_wstrb}))
  `VG_HOLD(a_ar, s_arvalid, s_arready, s_araddr)
  `VG_CHK(a_word, (s_awvalid |-> s_awaddr[1:0] == 0) and(s_arvalid |-> s_araddr[1:0] == 0),
          "processor: address inside a word")
  `VG_CHK(a_strb, s_wvalid |-> &s_wstrb, "processor: write of a part of a word")
  // ---- units ------------------------------------------------------------------------------------
  `VG_CHK(a_area, unit_rst_n && e_v |-> !area_busy, "an edge comes before the area")
  `VG_CHK(a_own, unit_rst_n && !$stable(own) |-> r_idle[R_EDGE] && w_idle[W_EDGE],
          "the edge buffer changes hands with an open transaction")
  `VG_CHK(a_us, us inside {U_IDLE, U_RAMP, U_FILL0, U_FILL1, U_SOLID, U_SRC, U_WAIT},
          "illegal state of the set-up")
  `VG_CHK(a_us_start, start |-> us == U_IDLE, "set-up is still busy")
  `VG_CHK(a_ready, unit_rst_n && ready |-> !ramp_busy && (us == U_IDLE || start),
          "pixels before the end of the set-up")
  `VG_CHK(a_ready_end, unit_rst_n && $fell(ready) |-> $past(halt) || $past(halt, 2)
                       || pix_busy == 0, "the pixels are stopped although there is no bus error")
  `VG_CHK(a_chunks, unit_rst_n && ready |-> !(rc_v && resolving) && !(vc_v && !resolving),
          "chunks from the wrong unit")
  `VG_CHK(a_src, ready && fast && !sink |-> col_ok(src), "constant colour larger than 1.0")
  `VG_CHK(a_piece, unit_rst_n && dp_v |-> fast, "a piece in a draw with pixels")
  // words from memory; after a bus error they are anything
  `VG_CHK(a_cover, vc_v && !halt |-> 6'($countones(vc.smp)) <= cfg.smp_n && vc.cov <= WONE,
          "more samples than a pixel has: AA_SAMPLES has changed, or the buffer wasn't cleared")
  // software may switch the texture cache at any time: one bit, so the draw gets the old value or the new one
  state_t ck_regs;
  always_comb begin
    ck_regs          = r;
    ck_regs.cache_en = 1'b0;
  end
  `VG_CHK(a_copy, ld_f || ld_b |=> $stable(ck_regs), "the registers change while they are copied")
  `VG_CHK(a_start_f, start_f |-> !fe_busy && !t_busy[ft], "a front part starts in a busy unit")
  `VG_CHK(a_start_b, start |-> {ras_busy, rv_busy, j_v, pix_busy} == 0,
          "a back part starts in a busy unit")
  wire ck_used = {ras_busy, rv_busy, j_v, pix_busy} != 0 || (!resolving && t_busy[bt]);
  `VG_CHK(a_end, flush || (done && !bus_err) |-> !ck_used,
          "a unit is busy after the end of the operation")
  `VG_CHK(a_reset, $fell(unit_rst_n) |-> $past(mem_quiet), "units are reset with open transactions")
  // Progress: something moves between two units, or on the bus, unless the memory takes that long.
  // The longest pause that is right: a tiler divides for every edge of a full store.
  localparam int CK_WAIT = 200000 + (18 << EAW) / OPT_EDGE_UNITS;
  logic [19:0] ck_still;  // clocks without that
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) ck_still <= '0;
    else if (!busy || (e_v && e_r[ft]) || (j_v && j_r) || (c_v && c_r) || (op_v && op_r) ||
        (m_arvalid && m_arready) || (m_awvalid && m_awready) || (m_wvalid && m_wready) ||
        m_rvalid || m_bvalid)
      ck_still <= '0;
    else ck_still <= ck_still + 1'b1;
  `VG_CHK(a_progress, int'(ck_still) < CK_WAIT, "the core hangs")
  `VG_CHK(a_dead, !busy && unit_rst_n |-> !mem_busy || list_busy,
          "memory traffic of a core at rest")
`endif
endmodule
