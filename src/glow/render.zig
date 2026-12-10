//! Software renderer: every cell stamps its splat into a float buffer, in linear light.
//!
//! Two layers are accumulated in one pass and resolved at the end, so the result does not depend
//! on the order cells are visited in:
//!   - *body*: a weighted average of colours with a coverage, which hides what is behind it;
//!   - *light*: purely additive, which is the glow.
//! A stamp (one splat's intensity image at one scale) is built once and reused by every cell
//! that shares its geometry, so a frame costs a multiply-add per covered pixel.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const Document = model.Document;
const Lin = model.Lin;
const radii_n = model.radii_n;

pub const Mode = enum {
    /// Composited over the document's background; alpha is 255 everywhere.
    solid,
    /// Premultiplied RGBA where glow has no alpha: drawn with premultiplied blending, the body
    /// covers and the glow adds. This is the one a game wants.
    premultiplied,
    /// Straight RGBA, for image files: glow becomes ordinary translucency.
    straight,
};

/// What to draw: a blend of two frames, and the time the palette cycles are read at.
pub const State = struct {
    a: usize = 0,
    b: usize = 0,
    t: f32 = 0,
    palette_ms: f64 = 0,

    pub fn at(doc: *const Document, time_ms: f64) State {
        const s = doc.sample(time_ms);
        return .{ .a = s.a, .b = s.b, .t = s.t, .palette_ms = time_ms };
    }

    pub fn still(frame: usize, palette_ms: f64) State {
        return .{ .a = frame, .b = frame, .t = 0, .palette_ms = palette_ms };
    }
};

pub const Size = struct { w: u32, h: u32 };

/// Pixel size of a render of `doc` at `scale` pixels per cell, margin included.
pub fn size(doc: *const Document, scale: u32) Size {
    return .{
        .w = (doc.width + 2 * doc.margin) * scale,
        .h = (doc.height + 2 * doc.margin) * scale,
    };
}

const Px = @Vector(8, f32);

const Stamp = struct {
    /// Top-left of the stamp relative to its cell's top-left pixel.
    x0: i32,
    y0: i32,
    w: u32,
    h: u32,
    data: []f32,
};

const Geom = struct {
    shape_a: u16,
    shape_b: u16,
    morph: f32,
    size: f32,
    stretch: f32,
    rotation: f32,
    core: f32,
    power: f32,
    hole: f32,
    dx: f32,
    dy: f32,
};

const StampKey = struct {
    shape_a: u16,
    shape_b: u16,
    morph: i32,
    size: i32,
    stretch: i32,
    rotation: i32,
    core: i32,
    power: i32,
    hole: i32,
    dx: i32,
    dy: i32,
    scale: u32,
    /// Shapes are edited in place, so the outline itself is part of the identity.
    outline: u64,
};

const Pair = struct { stamp: u32, glow: f32, body: f32, weight: f32 };

pub const Renderer = struct {
    gpa: Allocator,
    buf: []Px = &.{},
    stamps: std.AutoHashMapUnmanaged(StampKey, u32) = .empty,
    stamp_list: std.ArrayList(Stamp) = .empty,
    pairs: std.AutoHashMapUnmanaged(u32, Pair) = .empty,
    srgb_lut: [lut_n + 1]u8 = undefined,

    const lut_n = 4095;
    const max_cached_stamps = 384;

    pub fn init(gpa: Allocator) Renderer {
        var self: Renderer = .{ .gpa = gpa };
        for (&self.srgb_lut, 0..) |*v, i| {
            v.* = model.linearToSrgb8(@as(f32, @floatFromInt(i)) / lut_n);
        }
        return self;
    }

    pub fn deinit(self: *Renderer) void {
        self.clearStamps();
        self.stamps.deinit(self.gpa);
        self.stamp_list.deinit(self.gpa);
        self.pairs.deinit(self.gpa);
        self.gpa.free(self.buf);
        self.* = undefined;
    }

    fn clearStamps(self: *Renderer) void {
        for (self.stamp_list.items) |s| self.gpa.free(s.data);
        self.stamp_list.clearRetainingCapacity();
        self.stamps.clearRetainingCapacity();
    }

    /// Draw `state` of `doc` into `out`, which holds `size(doc, scale)` RGBA pixels.
    pub fn render(self: *Renderer, doc: *const Document, state: State, scale: u32, mode: Mode, out: []u8) !void {
        const dims = size(doc, scale);
        const count = @as(usize, dims.w) * dims.h;
        std.debug.assert(out.len == count * 4);
        if (count == 0) return;
        if (self.buf.len != count) {
            self.gpa.free(self.buf);
            self.buf = &.{};
            self.buf = try self.gpa.alloc(Px, count);
        }
        @memset(self.buf, @splat(0));

        const frames = doc.frames.items;
        if (frames.len > 0 and doc.splats.items.len > 0 and doc.shapes.items.len > 0) {
            try self.accumulate(doc, state, scale, dims);
        }
        self.resolve(doc, scale, dims, mode, out);
    }

    fn accumulate(self: *Renderer, doc: *const Document, state: State, scale: u32, dims: Size) !void {
        self.pairs.clearRetainingCapacity();
        if (self.stamp_list.items.len > max_cached_stamps) self.clearStamps();

        var cells: Cells = undefined;
        cells.init(doc, state);
        while (cells.next()) |c| {
            const pair = try self.pairFor(doc, c.sa, c.sb, c.t, scale);
            const wb = pair.body * c.alpha;
            const wg = pair.glow * c.alpha * doc.exposure;
            if (wb <= 0 and wg <= 0) continue;
            const stamp = self.stamp_list.items[pair.stamp];
            const col = c.col;
            // Colour counts for coverage times weight; coverage itself is kept apart, unweighted.
            const wk = wb * pair.weight;
            const gain: Px = .{ col[0] * wk, col[1] * wk, col[2] * wk, wk, col[0] * wg, col[1] * wg, col[2] * wg, wb };

            const ox = @as(i32, @intCast((doc.margin + c.x) * scale)) + stamp.x0;
            const oy = @as(i32, @intCast((doc.margin + c.y) * scale)) + stamp.y0;
            const x_lo: i32 = @max(ox, 0);
            const y_lo: i32 = @max(oy, 0);
            const x_hi: i32 = @min(ox + @as(i32, @intCast(stamp.w)), @as(i32, @intCast(dims.w)));
            const y_hi: i32 = @min(oy + @as(i32, @intCast(stamp.h)), @as(i32, @intCast(dims.h)));
            if (x_lo >= x_hi or y_lo >= y_hi) continue;
            const span: usize = @intCast(x_hi - x_lo);
            var py = y_lo;
            while (py < y_hi) : (py += 1) {
                const src_row = @as(usize, @intCast(py - oy)) * stamp.w + @as(usize, @intCast(x_lo - ox));
                const dst_row = @as(usize, @intCast(py)) * dims.w + @as(usize, @intCast(x_lo));
                const src = stamp.data[src_row..][0..span];
                const dst = self.buf[dst_row..][0..span];
                for (src, dst) |v, *d| {
                    if (v == 0) continue;
                    d.* += gain * @as(Px, @splat(v));
                }
            }
        }
    }

    fn resolve(self: *Renderer, doc: *const Document, scale: u32, dims: Size, mode: Mode, out: []u8) void {
        const bg = doc.background.toLinear();
        const bloom = @max(doc.bloom, 0);
        const scan = std.math.clamp(doc.scanlines, 0, 1);
        const sf: f32 = @floatFromInt(scale);
        var py: u32 = 0;
        while (py < dims.h) : (py += 1) {
            var line: f32 = 1;
            if (scan > 0) {
                const phase = (@as(f32, @floatFromInt(py % scale)) + 0.5) / sf;
                line = 1 - scan * (0.5 + 0.5 * @cos(2 * std.math.pi * phase));
            }
            const row = @as(usize, py) * dims.w;
            for (0..dims.w) |px| {
                const p = self.buf[row + px];
                const weight = p[3];
                const cov = @min(p[7], 1);
                var c: [3]f32 = .{ p[4], p[5], p[6] };
                if (weight > 1e-6) {
                    const k = cov / weight;
                    c[0] += p[0] * k;
                    c[1] += p[1] * k;
                    c[2] += p[2] * k;
                }
                if (mode == .solid) {
                    const rest = 1 - cov;
                    c[0] += bg[0] * rest;
                    c[1] += bg[1] * rest;
                    c[2] += bg[2] * rest;
                }
                // Light past full brightness spills into the other channels: a hot core goes white.
                const over = @max(c[0] - 1, 0) + @max(c[1] - 1, 0) + @max(c[2] - 1, 0);
                if (over > 0) {
                    const spill = over * bloom;
                    c[0] = @min(c[0], 1) + spill;
                    c[1] = @min(c[1], 1) + spill;
                    c[2] = @min(c[2], 1) + spill;
                }
                c[0] = @min(c[0] * line, 1);
                c[1] = @min(c[1] * line, 1);
                c[2] = @min(c[2] * line, 1);

                const o = out[(row + px) * 4 ..][0..4];
                switch (mode) {
                    .solid => {
                        o[0] = self.encode(c[0]);
                        o[1] = self.encode(c[1]);
                        o[2] = self.encode(c[2]);
                        o[3] = 255;
                    },
                    .premultiplied => {
                        o[0] = self.encode(c[0]);
                        o[1] = self.encode(c[1]);
                        o[2] = self.encode(c[2]);
                        o[3] = @intFromFloat(@round(cov * 255));
                        // Premultiplied colour may not exceed alpha only where there is no light;
                        // where there is, the excess is exactly the additive part.
                    },
                    .straight => {
                        const peak = @max(c[0], @max(c[1], c[2]));
                        // Perceptual alpha for the light, so a faint glow is a faint veil.
                        const light_a = @as(f32, @floatFromInt(self.encode(peak))) / 255.0;
                        const a = @max(cov, light_a);
                        if (a <= 0) {
                            o.* = .{ 0, 0, 0, 0 };
                        } else {
                            const s0 = @as(f32, @floatFromInt(self.encode(c[0]))) / a;
                            const s1 = @as(f32, @floatFromInt(self.encode(c[1]))) / a;
                            const s2 = @as(f32, @floatFromInt(self.encode(c[2]))) / a;
                            o[0] = @intFromFloat(@min(@round(s0), 255));
                            o[1] = @intFromFloat(@min(@round(s1), 255));
                            o[2] = @intFromFloat(@min(@round(s2), 255));
                            o[3] = @intFromFloat(@round(a * 255));
                        }
                    },
                }
            }
        }
    }

    inline fn encode(self: *const Renderer, v: f32) u8 {
        const i: usize = @intFromFloat(std.math.clamp(v, 0, 1) * lut_n + 0.5);
        return self.srgb_lut[i];
    }

    fn pairFor(self: *Renderer, doc: *const Document, sa: u32, sb: u32, t: f32, scale: u32) !Pair {
        const pair_key = (sa << 16) | sb;
        if (self.pairs.get(pair_key)) |p| return p;

        const look = lookFor(doc, sa, sb, t);
        const pair: Pair = .{
            .stamp = try self.stampFor(doc, look.geom, scale),
            .glow = look.glow,
            .body = look.body,
            .weight = look.weight,
        };
        try self.pairs.put(self.gpa, pair_key, pair);
        return pair;
    }

    fn stampFor(self: *Renderer, doc: *const Document, g: Geom, scale: u32) !u32 {
        var radii: [radii_n]f32 = undefined;
        const ra = &doc.shapes.items[g.shape_a].radii;
        const rb = &doc.shapes.items[g.shape_b].radii;
        var rmax: f32 = 0;
        for (&radii, ra, rb) |*r, va, vb| {
            r.* = @max(mix(va, vb, g.morph), 0.02);
            rmax = @max(rmax, r.*);
        }

        const key: StampKey = .{
            .shape_a = g.shape_a,
            .shape_b = g.shape_b,
            .morph = quant(g.morph, 1024),
            .size = quant(g.size, 512),
            .stretch = quant(g.stretch, 512),
            .rotation = quant(g.rotation, 8),
            .core = quant(g.core, 512),
            .power = quant(g.power, 128),
            .hole = quant(g.hole, 512),
            .dx = quant(g.dx, 256),
            .dy = quant(g.dy, 256),
            .scale = scale,
            .outline = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(&radii)),
        };
        if (self.stamps.get(key)) |idx| return idx;

        const sf: f32 = @floatFromInt(scale);
        const rx = g.size * sf;
        const ry = g.size * g.stretch * sf;
        const r_min = @min(rx, ry);
        const ext = @max(rx, ry) * rmax + 1.5;
        const cx = (0.5 + g.dx) * sf;
        const cy = (0.5 + g.dy) * sf;
        const x0: i32 = @intFromFloat(@floor(cx - ext));
        const y0: i32 = @intFromFloat(@floor(cy - ext));
        const x1: i32 = @intFromFloat(@ceil(cx + ext));
        const y1: i32 = @intFromFloat(@ceil(cy + ext));
        const w: u32 = @intCast(x1 - x0);
        const h: u32 = @intCast(y1 - y0);
        const data = try self.gpa.alloc(f32, @as(usize, w) * h);
        errdefer self.gpa.free(data);

        const rot = g.rotation * (std.math.pi / 180.0);
        const cos_r = @cos(rot);
        const sin_r = @sin(rot);
        const to_index = @as(f32, radii_n) / (2.0 * std.math.pi);

        var py: u32 = 0;
        while (py < h) : (py += 1) {
            const ly = @as(f32, @floatFromInt(y0 + @as(i32, @intCast(py)))) + 0.5 - cy;
            var px: u32 = 0;
            while (px < w) : (px += 1) {
                const lx = @as(f32, @floatFromInt(x0 + @as(i32, @intCast(px)))) + 0.5 - cx;
                const u = (lx * cos_r + ly * sin_r) / rx;
                const v = (-lx * sin_r + ly * cos_r) / ry;
                const len = @sqrt(u * u + v * v);
                var d: f32 = 0;
                var rad: f32 = radii[0];
                if (len > 1e-6) {
                    var ang = std.math.atan2(v, u);
                    if (ang < 0) ang += 2.0 * std.math.pi;
                    const fi = ang * to_index;
                    const base = @floor(fi);
                    const lo: usize = @as(usize, @intFromFloat(base)) % radii_n;
                    const hi = (lo + 1) % radii_n;
                    rad = mix(radii[lo], radii[hi], fi - base);
                    d = len / rad;
                }
                // One output pixel, measured in units of the outline radius: the narrowest edge
                // the profile is allowed, so a hard splat is antialiased rather than jagged.
                const px_d = 1.0 / @max(rad * r_min, 0.5);
                data[@as(usize, py) * w + px] = profile(d, g, px_d);
            }
        }

        const idx: u32 = @intCast(self.stamp_list.items.len);
        try self.stamp_list.append(self.gpa, .{ .x0 = x0, .y0 = y0, .w = w, .h = h, .data = data });
        errdefer _ = self.stamp_list.pop();
        try self.stamps.put(self.gpa, key, idx);
        return idx;
    }
};

/// One cell with something to draw, between the two frames of a state.
const Cell = struct {
    x: u32,
    y: u32,
    /// The splats it goes from and to, and how far along (0 when they are the same one).
    sa: u32,
    sb: u32,
    t: f32,
    col: Lin,
    /// The colour's own alpha times the fade of a cell that is appearing or leaving.
    alpha: f32,
};

/// Walks the cells of a state that draw anything. Both renderers read the sprite through this,
/// so what a frame *is* has one definition and only how it is rasterised has two.
const Cells = struct {
    doc: *const Document,
    fa: *const model.Frame,
    fb: *const model.Frame,
    pal: [model.max_palette]Lin,
    blending: bool,
    t: f32,
    tc: f32,
    i: usize,

    /// The document must have at least one frame and one splat.
    fn init(self: *Cells, doc: *const Document, state: State) void {
        const frames = doc.frames.items;
        const fa = &frames[@min(state.a, frames.len - 1)];
        const fb = &frames[@min(state.b, frames.len - 1)];
        self.doc = doc;
        self.fa = fa;
        self.fb = fb;
        self.blending = fa != fb and state.t != 0;
        self.t = state.t;
        self.tc = std.math.clamp(state.t, 0, 1);
        self.i = 0;
        doc.paletteAt(state.palette_ms, &self.pal);
    }

    fn next(self: *Cells) ?Cell {
        const doc = self.doc;
        const count = doc.cellCount();
        const splat_count = doc.splats.items.len;
        while (self.i < count) {
            const i = self.i;
            self.i += 1;
            const ca = self.fa.color[i];
            const cb = if (self.blending) self.fb.color[i] else ca;
            if (ca == 0 and cb == 0) continue;
            var sa: u32 = self.fa.splat[i];
            var sb: u32 = if (self.blending) self.fb.splat[i] else sa;
            if (sa >= splat_count) sa = 0;
            if (sb >= splat_count) sb = 0;

            var fade: f32 = 1;
            var col: Lin = undefined;
            if (ca == 0) {
                // Appearing: the incoming splat, fading up.
                sa = sb;
                fade = self.tc;
                col = self.pal[cb];
            } else if (cb == 0) {
                sb = sa;
                fade = 1 - self.tc;
                col = self.pal[ca];
            } else if (ca == cb) {
                col = self.pal[ca];
            } else {
                col = model.lerpLin(self.pal[ca], self.pal[cb], self.tc);
            }
            const alpha = col[3] * fade;
            if (alpha <= 0) continue;
            return .{
                .x = @intCast(i % doc.width),
                .y = @intCast(i / doc.width),
                .sa = sa,
                .sb = sb,
                .t = if (sa == sb) 0 else self.t,
                .col = col,
                .alpha = alpha,
            };
        }
        return null;
    }
};

const Look = struct { geom: Geom, glow: f32, body: f32, weight: f32 };

/// The splat a cell draws with, `t` of the way from splat `sa` to splat `sb`.
fn lookFor(doc: *const Document, sa: u32, sb: u32, t: f32) Look {
    const a = &doc.splats.items[sa];
    const b = &doc.splats.items[sb];
    const last_shape: u16 = @intCast(doc.shapes.items.len - 1);
    var g: Geom = .{
        .shape_a = @min(a.shape, last_shape),
        .shape_b = @min(b.shape, last_shape),
        .morph = t,
        .size = mix(a.size, b.size, t),
        .stretch = mix(a.stretch, b.stretch, t),
        .rotation = mix(a.rotation, b.rotation, t),
        .core = mix(a.core, b.core, t),
        .power = mix(a.power, b.power, t),
        .hole = mix(a.hole, b.hole, t),
        .dx = mix(a.dx, b.dx, t),
        .dy = mix(a.dy, b.dy, t),
    };
    if (g.shape_a == g.shape_b or t == 0) {
        g.shape_b = g.shape_a;
        g.morph = 0;
    }
    g.size = std.math.clamp(g.size, 0.02, 16);
    g.stretch = std.math.clamp(g.stretch, 0.05, 20);
    g.core = std.math.clamp(g.core, 0, 1);
    g.power = std.math.clamp(g.power, 0.05, 16);
    g.hole = std.math.clamp(g.hole, 0, 0.98);
    g.dx = std.math.clamp(g.dx, -8, 8);
    g.dy = std.math.clamp(g.dy, -8, 8);
    return .{
        .geom = g,
        .glow = @max(mix(a.glow, b.glow, t), 0),
        .body = std.math.clamp(mix(a.body, b.body, t), 0, 1),
        .weight = std.math.clamp(mix(a.weight, b.weight, t), 0.01, 100),
    };
}

/// One cell as a GPU draws it: a quad, and everything its fragment shader needs to compute what
/// `stampFor` and `accumulate` compute here. Twenty-four floats, laid out as six `vec4`
/// attributes; `web/glow.js` holds the shaders that read them.
pub const Instance = extern struct {
    /// The cell, in cells from the top-left of the render (margin included).
    cell_x: f32,
    cell_y: f32,
    /// Rows of the radii table to morph between (see `shapeRadii`).
    shape_a: f32,
    shape_b: f32,
    /// What a pixel fully inside the splat adds to the body layer: colour times its count in the
    /// average (coverage times the splat's weight), and that count.
    body: [4]f32,
    /// What it adds to the light layer, exposure included.
    light: [3]f32,
    morph: f32,
    size: f32,
    stretch: f32,
    /// Degrees, clockwise.
    rotation: f32,
    core: f32,
    power: f32,
    hole: f32,
    dx: f32,
    dy: f32,
    /// How far the splat can reach from its centre, in cells: the half-size of its quad, before
    /// the pixel and a half of margin its antialiased edge needs.
    reach: f32,
    /// What it adds to coverage: kept beside the light layer, since it is not weighted.
    cover: f32,
    _pad: [2]f32 = .{ 0, 0 },
};

/// The cells of `state` as instances, in `out`. Returns how many: at most one per cell.
pub fn instances(doc: *const Document, state: State, out: []Instance) usize {
    if (doc.frames.items.len == 0 or doc.splats.items.len == 0 or doc.shapes.items.len == 0) return 0;
    var cells: Cells = undefined;
    cells.init(doc, state);
    var n: usize = 0;
    while (cells.next()) |c| {
        if (n == out.len) break;
        const look = lookFor(doc, c.sa, c.sb, c.t);
        const wb = look.body * c.alpha;
        const wg = look.glow * c.alpha * doc.exposure;
        if (wb <= 0 and wg <= 0) continue;
        const g = look.geom;
        const shapes = doc.shapes.items;
        // A morphed outline lies between the two it is made of, so the larger bounds it.
        const rmax = @max(@max(shapes[g.shape_a].rmax, shapes[g.shape_b].rmax), 0.02);
        out[n] = .{
            .cell_x = @floatFromInt(doc.margin + c.x),
            .cell_y = @floatFromInt(doc.margin + c.y),
            .shape_a = @floatFromInt(g.shape_a),
            .shape_b = @floatFromInt(g.shape_b),
            .body = .{ c.col[0] * wb * look.weight, c.col[1] * wb * look.weight, c.col[2] * wb * look.weight, wb * look.weight },
            .light = .{ c.col[0] * wg, c.col[1] * wg, c.col[2] * wg },
            .morph = g.morph,
            .size = g.size,
            .stretch = g.stretch,
            .rotation = g.rotation,
            .core = g.core,
            .power = g.power,
            .hole = g.hole,
            .dx = g.dx,
            .dy = g.dy,
            .reach = g.size * @max(g.stretch, 1) * rmax,
            .cover = wb,
        };
        n += 1;
    }
    return n;
}

/// What the resolve pass needs beside the two layers: the background in linear light, then
/// bloom and scanlines as `resolve` clamps them.
pub fn finish(doc: *const Document) [5]f32 {
    const bg = doc.background.toLinear();
    return .{ bg[0], bg[1], bg[2], @max(doc.bloom, 0), std.math.clamp(doc.scanlines, 0, 1) };
}

/// Intensity at normalised distance `d` from the centre (1 = on the outline).
fn profile(d: f32, g: Geom, px_d: f32) f32 {
    const half = @min(px_d, 1.0) * 0.5;
    const edge = 1 + half;
    if (d >= edge) return 0;
    const core = @min(g.core, 1 - half);
    var v: f32 = 1;
    if (d > core) {
        const t = (d - core) / (edge - core);
        v = std.math.pow(f32, 1 - t, g.power);
    }
    if (g.hole > 0 and d < g.hole) {
        v *= std.math.pow(f32, d / g.hole, 2 * g.power);
    }
    return v;
}

inline fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn quant(v: f32, steps: f32) i32 {
    return @intFromFloat(@round(std.math.clamp(v, -1.0e6, 1.0e6) * steps));
}

test "a hard pixel fills exactly its cell" {
    const gpa = std.testing.allocator;
    var doc = try Document.init(gpa, 3, 3);
    defer doc.deinit();
    doc.margin = 1;
    doc.background = model.Color.rgb(0, 0, 0);
    // Centre cell, white, the stock "pixel" splat.
    doc.frames.items[0].color[4] = 1;
    doc.frames.items[0].splat[4] = 1;

    var r = Renderer.init(gpa);
    defer r.deinit();
    const scale = 8;
    const dims = size(&doc, scale);
    const out = try gpa.alloc(u8, @as(usize, dims.w) * dims.h * 4);
    defer gpa.free(out);
    try r.render(&doc, .{}, scale, .solid, out);

    const centre = ((2 * scale + 4) * dims.w + (2 * scale + 4)) * 4;
    try std.testing.expect(out[centre] > 230);
    const outside = ((2 * scale + 4) * dims.w + (1 * scale + 2)) * 4;
    try std.testing.expectEqual(@as(u8, 0), out[outside]);
}

test "instances describe the cells the software renderer draws" {
    const gpa = std.testing.allocator;
    var doc = try Document.init(gpa, 3, 3);
    defer doc.deinit();
    doc.margin = 2;
    // Two cells: the stock phosphor (pure light) and the stock pixel (pure body).
    doc.frames.items[0].color[0] = 1;
    doc.frames.items[0].splat[0] = 0;
    doc.frames.items[0].color[5] = 2;
    doc.frames.items[0].splat[5] = 1;

    var out: [9]Instance = undefined;
    const n = instances(&doc, .{}, &out);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(@as(f32, 2), out[0].cell_x);
    try std.testing.expectEqual(@as(f32, 2), out[0].cell_y);
    try std.testing.expectEqual(@as(f32, 4), out[1].cell_x);
    try std.testing.expectEqual(@as(f32, 3), out[1].cell_y);
    // Light only, then body only.
    try std.testing.expectEqual(@as(f32, 0), out[0].body[3]);
    try std.testing.expect(out[0].light[0] > 0);
    try std.testing.expectEqual(@as(f32, 1), out[1].body[3]);
    // No more than there is room for.
    try std.testing.expectEqual(@as(usize, 1), instances(&doc, .{}, out[0..1]));
}

test "a heavier splat keeps its colour where it overlaps a lighter one, and covers no more" {
    const gpa = std.testing.allocator;
    var doc = try Document.init(gpa, 2, 1);
    defer doc.deinit();
    doc.margin = 0;
    doc.background = model.Color.rgb(0, 0, 0);
    // Two opaque discs wide enough to overlap fully: red on the left cell, blue on the right.
    const red: u8 = @intCast(doc.palette.items.len);
    try doc.palette.append(gpa, model.Color.rgb(255, 0, 0));
    try doc.palette.append(gpa, model.Color.rgb(0, 0, 255));
    const plain = try doc.addSplat(.{ .name = "plain", .size = 3, .core = 1, .glow = 0, .body = 1 });
    const heavy = try doc.addSplat(.{ .name = "heavy", .size = 3, .core = 1, .glow = 0, .body = 1, .weight = 9 });
    const f = &doc.frames.items[0];
    f.color[0] = red;
    f.color[1] = red + 1;
    f.splat[1] = @intCast(plain);

    var renderer = Renderer.init(gpa);
    defer renderer.deinit();
    var px: [2 * 8 * 8 * 4]u8 = undefined;

    f.splat[0] = @intCast(plain);
    try renderer.render(&doc, .{}, 8, .premultiplied, &px);
    const even = px[0..4].*;
    f.splat[0] = @intCast(heavy);
    try renderer.render(&doc, .{}, 8, .premultiplied, &px);
    const led = px[0..4].*;

    // Half and half, then nine parts red to one of blue.
    try std.testing.expect(even[0] == even[2]);
    try std.testing.expect(led[0] > even[0] and led[2] < even[2]);
    try std.testing.expect(led[0] > 230);
    // Coverage is what it was.
    try std.testing.expectEqual(even[3], led[3]);
}

