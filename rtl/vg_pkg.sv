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
// File    : vg_pkg.sv
// Project : Tessara-VG
// Module  : vg_pkg (package)
// Purpose : Types, sizes and functions shared by all modules of the core
// C model : sw/cmodel/vg_core.h, vg_core.c
//
// The RTL computes the same integers as sw/cmodel/vg_core.c.  Function names here match the C
// functions they implement; number formats come from vg_rom_pkg.
//
// Number formats are written Um.n (unsigned) and Sm.n (signed) with n fraction bits, or U.n / S.n
// when only the fraction matters.  VF, CF, .. are the fraction bits of vertices, colours, ..
//
// Names used in all modules:
//   clk, rst_n      rising clock edge; reset, active low, asynchronous assertion
//   *_v, *_r        valid and ready: a transfer happens in a clock in which both are 1
//   vi/ri, vo/ro    valid/ready of a module's input and output stream; ti, to: tag passed along
//   ce              clock enable of a pipeline that stops as a whole when its output is not taken
//   rq_*, rs_*      read request (line address) and response (line) of a memory client
//   wq_*            write request: line address, line, byte enables
//
// Contents
//   options     VG_* macros and their defaults, one set for the full and one for the small size; as
//               constants OPT_*
//   sizes       tile, samples, surface, edges, memory line, mip levels, ramp stops
//   streams     edge_t, chunk_t, pix_t, piece_t, op_t: what one unit hands to the next
//   colours     chan_t (U1.CF), col_t, cs_t (encoding), fmt_t (pixel format)
//   state       draw_t, area_t, tex_t, level_t; state_t: all registers of an operation, fe_cfg_t:
//               the part for vg_fe; ewa_t: shape of the elliptical filter
//   functions   float -> fixed point (f2x, f2m, m2x, satw, clamp1), pixel formats (fmt_decode,
//               pack, unpack, code2c, c2code), addresses in the tiled layout (tl_*)
//   latencies   of the blocks in vg_color.sv, conv_lat()
//   checks      fits, ufits, col_ok, pre_ok: for the assertions only
//
// An option can be set for the whole build, for example +define+VG_LANES=8.  +define+VG_SMALL
// chooses the small size.  Compile this file after vg_rom_pkg.sv and before all modules.
//==================================================================================================

package vg_pkg;
  import vg_rom_pkg::*;
  export vg_rom_pkg::*;

  // ---- options --------------------------------------------------------------------------------
  // Two sets of values: full size, the default, and small with +define+VG_SMALL.  The build of the
  // chip can also set each of them as a macro, for example +define+VG_LANES=8, on top of either
  // set.  Those up to RST_STAGES are also parameters of vg_top.  The pictures never depend on them.
  // The others trade LUTs for DSPs or for clocks; numbers of units are 1 or more.
`ifdef VG_SMALL
  `define VG_SET(FULL, SMALL) SMALL
`else
  `define VG_SET(FULL, SMALL) FULL
`endif
`ifndef VG_EAW
  `define VG_EAW `VG_SET(12, 10)
`endif
`ifndef VG_LANES
  `define VG_LANES `VG_SET(16, 8)
`endif
`ifndef VG_TILERS
  `define VG_TILERS `VG_SET(2, 1)
`endif
`ifndef VG_TC_SIZE
  `define VG_TC_SIZE `VG_SET(16384, 4096)
`endif
`ifndef VG_TC_WAYS
  `define VG_TC_WAYS `VG_SET(4, 2)
`endif
`ifndef VG_TC_LINE
  `define VG_TC_LINE `VG_SET(64, 32)
`endif
`ifndef VG_MC_SIZE
  `define VG_MC_SIZE `VG_SET(1024, 256)
`endif
`ifndef VG_MC_WAYS
  `define VG_MC_WAYS `VG_SET(2, 1)
`endif
`ifndef VG_MC_LINE
  `define VG_MC_LINE `VG_SET(64, 32)
`endif
`ifndef VG_TC_RD
  `define VG_TC_RD `VG_SET(0, 16)
`endif
`ifndef VG_DST_RD
  `define VG_DST_RD `VG_SET(16, 8)
`endif
`ifndef VG_RQD
  `define VG_RQD `VG_SET(4, 2)
`endif
`ifndef VG_WQD
  `define VG_WQD `VG_SET(16, 8)
`endif
`ifndef VG_RST_STAGES
  `define VG_RST_STAGES 2
`endif
`ifndef VG_COLOR_DSP
  `define VG_COLOR_DSP 0
`endif
`ifndef VG_AHEAD
  `define VG_AHEAD `VG_SET(128, 32)
`endif
`ifndef VG_PERSP_UNITS
  `define VG_PERSP_UNITS `VG_SET(12, 4)
`endif
`ifndef VG_SCALE_UNITS
  `define VG_SCALE_UNITS `VG_SET(4, 1)
`endif
`ifndef VG_FILTER_UNITS
  `define VG_FILTER_UNITS `VG_SET(4, 1)
`endif
`ifndef VG_EWA_ENGINES
  `define VG_EWA_ENGINES `VG_SET(2, 1)
`endif
`ifndef VG_EDGE_UNITS
  `define VG_EDGE_UNITS `VG_SET(8, 2)
`endif
`ifndef VG_ROOT_UNITS
  `define VG_ROOT_UNITS `VG_SET(10, 4)
`endif
  localparam int OPT_EAW = `VG_EAW;  // edge store: 2^EAW edges, 6 to 14
  localparam int OPT_LANES = `VG_LANES;  // samples tested per clock: 8, 16, 32
  localparam int OPT_TILERS = `VG_TILERS;  // 2: front end works one operation ahead; 1: it doesn't
  localparam int OPT_TC_SIZE = `VG_TC_SIZE;  // texture cache: bytes, a power of 2
  localparam int OPT_TC_WAYS = `VG_TC_WAYS;  // ways: 1, 2, 4, 8, 16
  localparam int OPT_TC_LINE = `VG_TC_LINE;  // bytes per line: 16, 32, 64, 128
  localparam int OPT_MC_SIZE = `VG_MC_SIZE;  // mask cache: the same
  localparam int OPT_MC_WAYS = `VG_MC_WAYS;
  localparam int OPT_MC_LINE = `VG_MC_LINE;
  localparam int OPT_TC_RD = `VG_TC_RD;  // texture lines in flight, 4 to 128; 0: 2048 / TC_LINE
  localparam int OPT_DST_RD = `VG_DST_RD;  // destination lines in flight, 2 to 128
  localparam int OPT_RQD = `VG_RQD;  // read requests
  localparam int OPT_WQD = `VG_WQD;  // lines to write, 2 to 128
  localparam int OPT_RST_STAGES = `VG_RST_STAGES;  // stages of the reset synchroniser, at least 2
  localparam bit OPT_COLOR_DSP = (`VG_COLOR_DSP) != 0;  // vg_unpremul with 0: dividers, 1: DSPs
  localparam int OPT_AHEAD = `VG_AHEAD;  // pixels that can wait for memory in each unit, 8 to 128
  localparam int OPT_PERSP_UNITS = `VG_PERSP_UNITS;  // vg_tex: divider for perspective
  localparam int OPT_SCALE_UNITS = `VG_SCALE_UNITS;  // vg_tex: dividers for mip levels
  localparam int OPT_FILTER_UNITS = `VG_FILTER_UNITS;  // vg_tex: divider behind the EWA filter
  localparam int OPT_EWA_ENGINES = `VG_EWA_ENGINES;  // vg_tex: set-up engines of that filter
  localparam int OPT_EDGE_UNITS = `VG_EDGE_UNITS;  // vg_tiler: divider for the slope of edges
  localparam int OPT_ROOT_UNITS = `VG_ROOT_UNITS;  // vg_grad: roots for radial gradients

  // ---- structure sizes --------------------------------------------------------------------------
  localparam int TILE_W = 64;  // pixels per tile row
  localparam int TILE_H = 8;  // rows per tile
  localparam int NSMP = 32;  // samples per pixel, maximum
  localparam int MAX_DIM = 16384;  // surface width / height
  localparam int XW = 15;  // pixel coordinate 0..MAX_DIM
  localparam int MAX_EDGES = 262144;  // edges per shape
  localparam int VW = VI + VF + 1;  // vertex coordinate, signed
  localparam int LINE_B = 64;  // bytes per memory line (all clients but the caches, see vg_core)
  localparam int LW = 512;  // bits per memory line
  localparam int LAW = 26;  // line address: 32-bit bus address / 64
  localparam int MAX_MIP = 15;  // mip levels per texture
  localparam int MAX_STOPS = 258;  // stops of a colour ramp
  // stop interval, see vg_ramp
  localparam int RAMP_W =
      2 * (GF + 1) + (2 * GF + 1) + 8 * (CF + 1) + 4 * (CF + 2) + 8 * (GF + CF + 1);

  // ---- colour -----------------------------------------------------------------------------------
  // One colour channel, a colour, and the encoding of a colour.
  typedef logic [CF:0] chan_t;  // U1.CF, 1.0 = 1 << CF
  localparam chan_t        ONE  = chan_t'(1) << CF;
  localparam logic  [WF:0] WONE = (WF + 1)'(1) << WF;
  typedef struct packed {chan_t r, g, b, a;} col_t;  // r in the upper bits
  // lum: luminance only; pre: premultiplied by alpha; srgb: gamma-encoded, not linear
  typedef struct packed {logic lum, pre, srgb;} cs_t;  // VG_PIX_* bits 26:24

  typedef struct packed {  // decoded pixel format
    cs_t        cs;                     // colour encoding
    logic [2:0] l2bpp;                  // log2 of the bits per pixel
    logic [3:0] lb,    ab, bb, gb, rb;  // bits per channel, 0: channel not present
    logic [4:0] as,    bs, gs, rs;      // position of the channel's lowest bit
  } fmt_t;

  // ---- edges ------------------------------------------------------------------------------------
  typedef struct packed {  // y0 < y1; up: +1 winding
    logic                 up;              // direction of the edge in the path
    logic signed [VW-1:0] x0, y0, x1, y1;
  } edge_t;

  localparam int EDGE_W = 4 * VW + 1;

  // ---- raster output: pixels of one tile row with the same coverage -----------------------------
  typedef struct packed {
    logic [7:0]        sh;   // number of the shape
    logic [XW-1:0]     x;    // tile origin; from vg_resolve: first pixel of the word
    logic [XW-1:0]     y;
    logic [TILE_W-1:0] px;   // pixels to draw
    logic [NSMP-1:0]   smp;  // covered samples
    logic [WF:0]       cov;  // U1.WF
  } chunk_t;

  // ---- pixel path -------------------------------------------------------------------------------
  typedef struct packed {  // one pixel on its way through mask and shading
    logic [7:0]      sh;      // shape number
    logic [XW-1:0]   x,   y;
    logic [WF:0]     cov;
    logic [NSMP-1:0] smp;
  } pix_t;

  typedef struct packed {  // up to 64 neighbouring items of a row with one colour
    logic [7:0]    sh;
    logic [XW-1:0] y;
    logic [XW+4:0] it;   // first item: pixel x samples (coverage word in sink mode)
    logic [63:0]   m;    // items to write
    logic [WF:0]   cov;
    col_t          s;    // premultiplied source; sink mode: the sample mask
    chan_t [2:0]   a;    // source alpha per channel: b g r in 0 1 2
  } piece_t;

  typedef struct packed {  // the part of a piece inside one memory line
    logic [LAW-1:0] la;
    logic [2:0]     grp;  // group of 64 items, for less than 8 bits per item
    logic           nf;   // result does not depend on the destination
    logic [7:0]     sh;
    logic [63:0]    m;
    logic [WF:0]    cov;
    col_t           s;
    chan_t [2:0]    a;
  } op_t;

  // ---- blend modes (vg_reg.h) -------------------------------------------------------------------
  // Same codes as in BLEND_MODE; BL_OTHER stands for all illegal codes.
  typedef enum logic [3:0] {
    BL_SRC,
    BL_SRC_OVER,
    BL_DST_OVER,
    BL_SRC_IN,
    BL_DST_IN,
    BL_MULTIPLY,
    BL_SCREEN,
    BL_DARKEN,
    BL_LIGHTEN,
    BL_ADDITIVE,
    BL_OTHER    = 4'd15
  } blend_e;
  // Paint of a draw (GRAD_TYPE) and the way an image is combined with it (IMAGE_MODE).
  typedef enum logic [1:0] {
    PT_SOLID,
    PT_LINEAR,
    PT_RADIAL,
    PT_PATTERN
  } paint_e;
  typedef enum logic [1:0] {
    IM_NORMAL,
    IM_MULTIPLY,
    IM_STENCIL
  } imode_e;

  // ---- per-draw state, decoded from the registers -----------------------------------------------
  typedef struct packed {
    logic [XW-1:0] w, h;  // surface size in pixels
    logic [31:0] surf_addr, surf_stride;  // first pixel; bytes from row to row
    logic surf_tl, cov_tl, mask_tl;  // stored in tiles: surface, coverage buffer, mask layer
    logic [XW+1:0] cov_stride;  // bytes from row to row of the coverage buffer
    fmt_t sfmt;  // pixel format of the surface
    logic [5:0] ns;  // colour samples per pixel: 1, 4, 32
    logic sink, even_odd;  // 1: into the coverage buffer; fill rule
    blend_e blend;  // blend mode
    logic sc_en;  // scissor enabled
    logic [5:0] sc_n;  // number of scissor rectangles
    logic [1:0] pat;  // sample pattern: 0 centre 1 faster/ms4 2 ms32 3 better
    logic [5:0] smp_n;  // coverage samples per pixel
    logic [VF:0] smp_r;  // vertical reach of the samples
    logic mask_en;  // mask layer in use
    logic [1:0] mask_l2;  // log2 of the bits per mask sample
    logic [31:0] mask_addr, mask_stride;  // mask layer
    logic [31:0] path_addr, cov_addr, ebuf_addr;  // path, coverage buffer, edge buffer
    logic [29:0] path_words;  // length of the path in 32-bit words
    logic xform_en, image_en;  // colour transform; an image is drawn
    imode_e image_mode;  // image alone, times paint, or stencil
    paint_e paint;  // solid, linear, radial, pattern
    logic [1:0] spread;  // ramp outside 0..1: 0 pad 1 repeat 2 reflect
    logic ramp_pre;  // ramp interpolates premultiplied colours
    logic [8:0] ramp_n;  // stops in use
  } draw_t;

  typedef struct packed {  // part of the surface that an operation can draw to, see vg_area
    logic          some;              // it is not empty
    logic [XW-1:0] x0,   y0, x1, y1;  // x0 <= x < x1, y0 <= y < y1
  } area_t;

  typedef struct packed {  // texture unit, integer registers
    fmt_t        fmt;              // texel format
    logic        tl;               // stored in tiles
    logic [2:0]  orgy;             // first row of the image in its storage
    logic [13:0] orgx;             // first texel of the image in its storage row
    logic [1:0]  tiling, quality;  // 0 fill 1 pad 2 repeat 3 reflect; 0 nearest 1 bilinear 2 EWA
    logic [3:0]  levels;           // mip levels present
    logic        proj;             // the matrix is not affine
  } tex_t;

  // One mip level: address, bytes per row, size in texels.
  typedef struct packed {
    logic [31:0]   addr, stride;
    logic [XW-1:0] w,    h;
  } level_t;

  // Everything the registers tell about an operation.
  typedef struct packed {
    draw_t                           cfg;
    logic [31:0][3:0][XW-1:0]        rect;             // scissor rectangles: x0 y0 x1 y1 in 0 1 2 3
    logic signed [5:0][MF+28:0]      gm;               // gradient matrix, S.MF
    logic signed [31:0]              g_rho;            // linear: filter width, S.GF
    logic signed [RF+1:0]            g_fx,      g_fy;  // radial: focus, S.RF
    logic signed [RF+10:0]           g_d;              // radial: 1 / (1 - fx^2 - fy^2), S.RF
    col_t                            solid_raw;        // solid paint, not premultiplied
    logic signed [3:0][23:0]         xf_s;             // colour transform: scale, S.16
    logic signed [3:0][CF+1:0]       xf_b;             // .. bias, S.CF
    tex_t [1:0]                      tcfg;             // texture units
    level_t [1:0][MAX_MIP-1:0]       tlvl;             // mip levels
    logic signed [1:0][8:0][MF+28:0] tm;               // surface -> texel matrices, S.MF
    col_t [1:0]                      tfill_raw;        // tile fill colours
    logic                            cache_en;         // texture cache on
    logic [5:0][31:0]                mtx;              // path matrix, IEEE single
    logic [31:0]                     p_scale;          // path scale, IEEE single
    logic [31:0]                     p_bias;           // path bias, IEEE single
  } state_t;

  typedef struct packed {  // the part of it that vg_fe needs
    logic [31:0]      path_addr;
    logic [29:0]      path_words;
    logic [XW-1:0]    w,          h;
    logic [5:0][31:0] mtx;
    logic [31:0]      scale,      bias;
  } fe_cfg_t;

  typedef struct packed {  // elliptical filter, see ewa_setup()
    logic               ok;      // shape is not degenerate
    logic [3:0]         lv;      // mip level
    logic [24:0]        us, vs;  // half size, U.EF texels
    logic signed [32:0] a;       // S.30
    logic signed [33:0] b;       // S.30
    logic signed [32:0] c;       // S.30
  } ewa_t;

  // ---- number conversion ------------------------------------------------------------------------
  // Saturate to a signed field of n bits, symmetric.
  function automatic logic signed [63:0] satw(input logic signed [127:0] v, input int n);
    logic signed [127:0] lim;
    lim = (128'sd1 <<< (n - 1)) - 128'sd1;
    return v > lim ? 64'(lim) : v < -lim ? 64'(-lim) : 64'(v);
  endfunction

  // IEEE-754 single -> S.frac, round to nearest, saturate.
  function automatic logic signed [63:0] f2x(input logic [31:0] u, input int frac);
    logic [63:0] m;
    int          sh;
    m  = {40'd0, 1'b1, u[22:0]};
    sh = int'(u[30:23]) - 150 + frac;
    if (u[30:23] == 0) m = '0;
    else if (u[30:23] == 8'hFF || sh > 38) m = (64'd1 << 62) - 64'd1;
    else if (sh >= 0) m = m << sh;
    else if (sh < -25) m = '0;
    else m = (m + (64'd1 << (-sh - 1))) >> (-sh);
    return u[31] ? -$signed(m) : $signed(m);
  endfunction

  // f2x() in two steps: magnitude; sign and saturation to n bits.
  typedef struct packed {
    logic        neg;
    logic [61:0] m;
  } mag_t;

  function automatic mag_t f2m(input logic [31:0] u, input int frac);
    mag_t r;
    r.neg = u[31];
    r.m   = 62'(f2x({1'b0, u[30:0]}, frac));
    return r;
  endfunction

  function automatic logic signed [63:0] m2x(input mag_t a, input int n);
    logic [63:0] m, lim;
    lim = (64'd1 << (n - 1)) - 64'd1;
    m   = 64'(a.m) > lim ? lim : 64'(a.m);
    return a.neg ? -$signed(m) : $signed(m);
  endfunction

  // ---- colour arithmetic ------------------------------------------------------------------------
  // Clamp to 0..1.0.
  function automatic chan_t clamp1(input logic signed [63:0] v);
    return v < 0 ? '0 : v > 64'(ONE) ? ONE : chan_t'(v);
  endfunction

  // n-bit code -> U1.CF: v / (2^n - 1) is the code repeated; the next bit rounds.
  function automatic chan_t code2c(input logic [31:0] v, input logic [3:0] n);
    logic [20:0] p;
    case (n)
      4'd1:    p = {21{v[0]}};
      4'd2:    p = {{10{v[1:0]}}, v[1]};
      4'd3:    p = {7{v[2:0]}};
      4'd4:    p = {{5{v[3:0]}}, v[3]};
      4'd5:    p = {{4{v[4:0]}}, v[4]};
      4'd6:    p = {{3{v[5:0]}}, v[5:3]};
      4'd7:    p = {3{v[6:0]}};
      default: p = {{2{v[7:0]}}, v[7:3]};
    endcase
    return {1'b0, p[20:1]} + chan_t'(p[0]);
  endfunction

  // Channel of a packed colour register.  Software sees v / 255 as a float; that rounds
  // twice (to 24, then to CF bits), which ends one step higher for 87, 97, .. F7.
  function automatic chan_t pack2c(input logic [7:0] v);
    return code2c(32'(v), 4'd8) + chan_t'(v[7] && v[3:0] == 4'd7);
  endfunction

  // U1.CF -> n-bit code (n <= 8), round half up with the small lift of the C core.
  function automatic logic [7:0] c2code(input chan_t c, input logic [3:0] n);
    logic [28:0] t;
    logic [8:0] q, m;
    t = (29'(c) << n) - 29'(c) + 29'(1 << (CF - 1)) + 29'(1 << (CF - 12));
    m = 9'((10'd1 << n) - 10'd1);
    q = 9'(t >> CF);
    return q > m ? m[7:0] : q[7:0];
  endfunction

  // Pixel or texel -> colour, still in the encoding of the format.  Channels that the
  // format doesn't have read as 1.0.
  function automatic col_t unpack(input logic [31:0] v, input fmt_t f);
    col_t c;
    if (f.lb != 0) begin
      c.r = code2c(v, f.lb);
      c.g = c.r;
      c.b = c.r;
      c.a = ONE;
    end else begin
      c.r = f.rb != 0 ? code2c(v >> f.rs, f.rb) : ONE;
      c.g = f.gb != 0 ? code2c(v >> f.gs, f.gb) : ONE;
      c.b = f.bb != 0 ? code2c(v >> f.bs, f.bb) : ONE;
      c.a = f.ab != 0 ? code2c(v >> f.as, f.ab) : ONE;
      if (f.cs.pre) begin
        if (c.r > c.a) c.r = c.a;
        if (c.g > c.a) c.g = c.a;
        if (c.b > c.a) c.b = c.a;
      end
    end
    return c;
  endfunction

  // Colour -> pixel; the inverse of unpack().
  function automatic logic [31:0] pack(input col_t c, input fmt_t f);
    if (f.lb != 0) return 32'(c2code(c.r, f.lb));
    return (f.rb != 0 ? 32'(c2code(
        c.r, f.rb
    )) << f.rs : '0) | (f.gb != 0 ? 32'(c2code(
        c.g, f.gb
    )) << f.gs : '0) | (f.bb != 0 ? 32'(c2code(
        c.b, f.bb
    )) << f.bs : '0) | (f.ab != 0 ? 32'(c2code(
        c.a, f.ab
    )) << f.as : '0);
  endfunction

  // Log2 of the bits per pixel: 0, 2, 3, 4, 5.  The other codes of the register count as 0.
  function automatic logic [2:0] l2_decode(input logic [2:0] v);
    return v == 3'd1 || v > 3'd5 ? 3'd0 : v;
  endfunction

  // Bits of a channel: 0 to 8.  More count as 8.
  function automatic logic [3:0] n_decode(input logic [3:0] v);
    return v[3] ? 4'd8 : v;
  endfunction

  // Pixel format registers (*_PIXBITS, *_PIXSHIFT) -> fields.
  function automatic fmt_t fmt_decode(input logic [31:0] b, input logic [31:0] s);
    fmt_t f;
    f.rb    = n_decode(b[3:0]);
    f.gb    = n_decode(b[7:4]);
    f.bb    = n_decode(b[11:8]);
    f.ab    = n_decode(b[15:12]);
    f.lb    = n_decode(b[19:16]);
    f.l2bpp = l2_decode(b[22:20]);
    f.cs    = b[26:24];
    f.rs    = s[4:0];
    f.gs    = s[12:8];
    f.bs    = s[20:16];
    f.as    = s[28:24];
    return f;
  endfunction

  // ---- tiled memory layout ----------------------------------------------------------------------
  // A tile has 256 bytes x 8 rows and lies in memory without a gap, so in the address of
  // byte xb of row y the row inside the tile stands between the column and the tile:
  //   linear  base + y * stride + xb
  //   tiled   base + (y & ~7) * stride + {xb >> 8, y[2:0], xb[7:0]}
  // base is a multiple of 2048 and stride one of 256.
  // y for the product with the stride
  function automatic logic [XW-1:0] tl_row(input logic tl, input logic [XW-1:0] y);
    return y & {{(XW - 3) {1'b1}}, {3{!tl}}};
  endfunction
  // Offset of bit b of the row from there.
  function automatic logic [34:0] tl_ofs(input logic tl, input logic [2:0] y, input logic [34:0] b);
    return tl ? {b[31:11], y, b[10:0]} : b;
  endfunction
  // Line address without the row inside the tile, for the set index of a cache.  The rows of a
  // tile would else share few sets.  n: log2 of the lines in 256 bytes, a constant.
  function automatic logic [31:0] tl_line(input logic tl, input logic [31:0] la, input int n);
    return tl ? ((la >> (n + 3)) << n) | (la & ((32'd1 << n) - 32'd1)) : la;
  endfunction

  // ---- pipeline latencies -----------------------------------------------------------------------
  localparam int DIV_BPS   = 2;                      // quotient bits per stage
  localparam int UNP_LAT   = CF / DIV_BPS + 1;       // vg_unpremul
  localparam int PRE_LAT   = 2;                      // vg_premul
  localparam int INV_LAT   = 3;                      // vg_gamma_inv
  localparam int FWD_LAT   = 4;                      // vg_gamma_fwd
  localparam int LUM_LAT   = 2;                      // vg_luma
  localparam int XFORM_LAT = UNP_LAT + 2 + PRE_LAT;  // vg_color_xform
  // vg_convert with the given stages
  function automatic int conv_lat(input bit inv, input bit lum, input bit fwd);
    return UNP_LAT + (inv ? INV_LAT : 0) + (lum ? LUM_LAT : 0) + (fwd ? FWD_LAT : 0) + PRE_LAT;
  endfunction

`ifdef VG_ASSERT
  // ---- checks: see vg_assert.svh ----------------------------------------------------------------
  // v has the same value as a signed, as an unsigned field of n bits
  function automatic logic fits(input logic signed [127:0] v, input int n);
    return v >= -(128'sd1 <<< (n - 1)) && v < (128'sd1 <<< (n - 1));
  endfunction
  function automatic logic ufits(input logic signed [127:0] v, input int n);
    return v >= 0 && v < (128'sd1 <<< n);
  endfunction
  // all channels are 0 .. 1.0; no channel is larger than alpha
  function automatic logic col_ok(input col_t c);
    return c.r <= ONE && c.g <= ONE && c.b <= ONE && c.a <= ONE;
  endfunction
  function automatic logic pre_ok(input col_t c);
    return c.r <= c.a && c.g <= c.a && c.b <= c.a && c.a <= ONE;
  endfunction
`endif
endpackage
