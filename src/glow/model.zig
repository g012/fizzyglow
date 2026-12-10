//! The fizzyglow document model: a palette-based sprite where every cell is a *splat* (a vector
//! shape with a glow profile) rather than a square, with eased frame-to-frame interpolation and
//! palette cycling. Std-only: usable from a game, a tool, or the editor plugin alike.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// Number of samples of a shape's polar outline. Every shape is reduced to `r(theta)` at this
/// many angles, which is what makes any shape morph into any other: lerp the two tables.
pub const radii_n = 128;

pub const Color = extern struct {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
    a: u8 = 255,

    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

    pub fn rgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = 255 };
    }

    /// `#rgb`, `#rrggbb` or `#rrggbbaa` (the `#` is optional).
    pub fn parse(text: []const u8) !Color {
        const hex = if (text.len > 0 and text[0] == '#') text[1..] else text;
        switch (hex.len) {
            3 => {
                const r = try std.fmt.parseInt(u8, hex[0..1], 16);
                const g = try std.fmt.parseInt(u8, hex[1..2], 16);
                const b = try std.fmt.parseInt(u8, hex[2..3], 16);
                return .{ .r = r * 17, .g = g * 17, .b = b * 17, .a = 255 };
            },
            6, 8 => {
                var c: Color = .{};
                c.r = try std.fmt.parseInt(u8, hex[0..2], 16);
                c.g = try std.fmt.parseInt(u8, hex[2..4], 16);
                c.b = try std.fmt.parseInt(u8, hex[4..6], 16);
                if (hex.len == 8) c.a = try std.fmt.parseInt(u8, hex[6..8], 16);
                return c;
            },
            else => return error.InvalidColor,
        }
    }

    pub fn eql(a: Color, b: Color) bool {
        return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a;
    }

    pub fn toLinear(c: Color) Lin {
        return .{
            srgb_to_linear[c.r],
            srgb_to_linear[c.g],
            srgb_to_linear[c.b],
            @as(f32, @floatFromInt(c.a)) / 255.0,
        };
    }
};

/// Linear-light RGB plus straight alpha.
pub const Lin = [4]f32;

pub fn lerpLin(a: Lin, b: Lin, t: f32) Lin {
    return .{
        a[0] + (b[0] - a[0]) * t,
        a[1] + (b[1] - a[1]) * t,
        a[2] + (b[2] - a[2]) * t,
        a[3] + (b[3] - a[3]) * t,
    };
}

const srgb_to_linear: [256]f32 = blk: {
    @setEvalBranchQuota(100_000);
    var table: [256]f32 = undefined;
    for (&table, 0..) |*v, i| {
        const s = @as(f64, @floatFromInt(i)) / 255.0;
        v.* = @floatCast(if (s <= 0.04045) s / 12.92 else std.math.pow(f64, (s + 0.055) / 1.055, 2.4));
    }
    break :blk table;
};

pub fn linearToSrgb8(v: f32) u8 {
    const x = std.math.clamp(v, 0.0, 1.0);
    const s = if (x <= 0.0031308) x * 12.92 else 1.055 * std.math.pow(f32, x, 1.0 / 2.4) - 0.055;
    return @intFromFloat(@round(std.math.clamp(s, 0.0, 1.0) * 255.0));
}

pub const Point = struct { x: f32 = 0, y: f32 = 0 };

/// A vector outline around the origin, y down, in "unit" space: a point at distance 1 sits on
/// the splat's nominal radius. A shape must be star-convex about the origin (every ray from the
/// centre crosses the outline once) — that is the price of morphing anything into anything.
pub const Shape = struct {
    name: []const u8,
    kind: Kind = .poly,
    /// Polygon vertices (`kind == .poly`); empty for a disc.
    points: []const Point = &.{},
    /// 0..1: how much the outline's corners are rounded off.
    smooth: f32 = 0,
    /// Derived: outline radius per angle, and the largest of them.
    radii: [radii_n]f32 = @splat(1.0),
    rmax: f32 = 1,

    pub const Kind = enum { disc, poly };

    pub fn init(gpa: Allocator, name: []const u8, kind: Kind, points: []const Point, smooth: f32) !Shape {
        const name_copy = try gpa.dupe(u8, name);
        errdefer gpa.free(name_copy);
        var shape: Shape = .{
            .name = name_copy,
            .kind = kind,
            .points = try gpa.dupe(Point, points),
            .smooth = smooth,
        };
        shape.rebuild();
        return shape;
    }

    pub fn deinit(self: *Shape, gpa: Allocator) void {
        gpa.free(self.name);
        gpa.free(self.points);
        self.* = undefined;
    }

    pub fn clone(self: *const Shape, gpa: Allocator) !Shape {
        var copy = self.*;
        copy.name = try gpa.dupe(u8, self.name);
        errdefer gpa.free(copy.name);
        copy.points = try gpa.dupe(Point, self.points);
        return copy;
    }

    pub fn setName(self: *Shape, gpa: Allocator, name: []const u8) !void {
        const copy = try gpa.dupe(u8, name);
        gpa.free(self.name);
        self.name = copy;
    }

    /// Replace the polygon. The shape becomes a `.poly`.
    pub fn setPoints(self: *Shape, gpa: Allocator, points: []const Point) !void {
        const copy = try gpa.dupe(Point, points);
        gpa.free(self.points);
        self.points = copy;
        self.kind = .poly;
        self.rebuild();
    }

    /// Recompute `radii` from the outline: one ray per angle, cast from the origin.
    pub fn rebuild(self: *Shape) void {
        if (self.kind == .disc or self.points.len < 3) {
            self.radii = @splat(1.0);
            self.rmax = 1;
            return;
        }
        for (&self.radii, 0..) |*out, i| {
            const a = angleOf(i);
            const dx = @cos(a);
            const dy = @sin(a);
            var best: f32 = 0;
            for (self.points, 0..) |p, k| {
                const q = self.points[(k + 1) % self.points.len];
                const ex = q.x - p.x;
                const ey = q.y - p.y;
                const denom = dx * ey - dy * ex;
                if (@abs(denom) < 1e-9) continue;
                const t = (p.x * ey - p.y * ex) / denom;
                const s = (p.x * dy - p.y * dx) / denom;
                if (t > 0 and s >= -1e-4 and s <= 1.0001 and t > best) best = t;
            }
            out.* = best;
        }
        // A ray that slipped between two edges (a numerically degenerate corner): borrow a neighbour.
        for (&self.radii, 0..) |*r, i| {
            if (r.* > 0) continue;
            r.* = @max(self.radii[(i + radii_n - 1) % radii_n], self.radii[(i + 1) % radii_n]);
            if (r.* <= 0) r.* = 0.001;
        }
        const s = std.math.clamp(self.smooth, 0, 1);
        if (s > 0) {
            // Two box blurs around the circle: corners round off, flat runs stay put.
            const half: usize = @max(1, @as(usize, @intFromFloat(@round(s * radii_n / 10.0))));
            var tmp: [radii_n]f32 = undefined;
            for (0..2) |_| {
                for (&tmp, 0..) |*t, i| {
                    var sum: f32 = 0;
                    var k: usize = 0;
                    while (k <= 2 * half) : (k += 1) {
                        sum += self.radii[(i + radii_n + k - half) % radii_n];
                    }
                    t.* = sum / @as(f32, @floatFromInt(2 * half + 1));
                }
                self.radii = tmp;
            }
        }
        var m: f32 = 0;
        for (self.radii) |r| m = @max(m, r);
        self.rmax = m;
    }

    pub fn angleOf(i: usize) f32 {
        return @as(f32, @floatFromInt(i)) * (2.0 * std.math.pi / @as(f32, radii_n));
    }
};

/// How a cell is drawn: which outline, how big, and how the light falls off inside it. Every
/// number here interpolates between two frames, and so does the outline (through `Shape.radii`).
pub const Splat = struct {
    name: []const u8,
    shape: u16 = 0,
    /// Radius of the outline, in cells. 0.5 with a square is exactly one hard pixel.
    size: f32 = 1.0,
    /// Height over width. 2 makes a disc a tall ellipse, a diamond a tall shard.
    stretch: f32 = 1.0,
    /// Degrees, clockwise (y is down).
    rotation: f32 = 0,
    /// 0..1: the part of the radius that stays at full intensity before the falloff starts.
    core: f32 = 0.1,
    /// Falloff exponent from the core to the outline. 1 is a cone, 2+ a soft glow, <1 a plateau.
    power: f32 = 2.0,
    /// 0..1: hollows the centre out, up to this fraction of the radius — rings and outlines.
    hole: f32 = 0,
    /// Additive light. This is the CRT phosphor part.
    glow: f32 = 1.0,
    /// Opaque coverage. This is what lets a dark sprite hide what is behind it.
    body: f32 = 0,
    /// How much this splat counts where opaque splats overlap. They do not cover one another:
    /// their colours average, each counting for its coverage times this. At 1 two splats meet
    /// half and half; at 10 this one keeps nine tenths of its colour over a neighbour at 1. It
    /// changes whose colour it is, never how much is covered.
    weight: f32 = 1.0,
    /// Offset of the centre, in cells.
    dx: f32 = 0,
    dy: f32 = 0,

    pub fn init(gpa: Allocator, name: []const u8) !Splat {
        return .{ .name = try gpa.dupe(u8, name) };
    }

    pub fn deinit(self: *Splat, gpa: Allocator) void {
        gpa.free(self.name);
        self.* = undefined;
    }

    pub fn clone(self: *const Splat, gpa: Allocator) !Splat {
        var copy = self.*;
        copy.name = try gpa.dupe(u8, self.name);
        return copy;
    }

    pub fn setName(self: *Splat, gpa: Allocator, name: []const u8) !void {
        const copy = try gpa.dupe(u8, name);
        gpa.free(self.name);
        self.name = copy;
    }
};

/// The speed curve of a transition: maps elapsed fraction to blend amount.
pub const Ease = struct {
    kind: Kind = .linear,
    /// Control points of a CSS-style cubic bezier, used when `kind == .bezier`.
    p: [4]f32 = .{ 0.25, 0.1, 0.25, 1.0 },

    pub const Kind = enum { linear, step, in, out, inout, bezier };

    pub const linear: Ease = .{};

    pub fn controls(self: Ease) [4]f32 {
        return switch (self.kind) {
            .linear, .step => .{ 0, 0, 1, 1 },
            .in => .{ 0.42, 0, 1, 1 },
            .out => .{ 0, 0, 0.58, 1 },
            .inout => .{ 0.42, 0, 0.58, 1 },
            .bezier => self.p,
        };
    }

    pub fn eval(self: Ease, u: f32) f32 {
        const x = std.math.clamp(u, 0, 1);
        switch (self.kind) {
            .linear => return x,
            .step => return if (x >= 1) 1 else 0,
            else => {},
        }
        const c = self.controls();
        const x1 = std.math.clamp(c[0], 0, 1);
        const x2 = std.math.clamp(c[2], 0, 1);
        // Solve bezier_x(s) = x by bisection (x is monotonic for x1,x2 in 0..1), then read y.
        var lo: f32 = 0;
        var hi: f32 = 1;
        var s: f32 = x;
        for (0..24) |_| {
            const bx = bez(s, x1, x2);
            if (@abs(bx - x) < 1e-5) break;
            if (bx < x) lo = s else hi = s;
            s = (lo + hi) * 0.5;
        }
        return bez(s, c[1], c[3]);
    }

    fn bez(s: f32, a: f32, b: f32) f32 {
        const inv = 1 - s;
        return 3 * inv * inv * s * a + 3 * inv * s * s * b + s * s * s;
    }
};

/// Palette animation: the colours of a run of palette entries rotate through each other.
pub const Cycle = struct {
    /// First and last palette index of the run (inclusive).
    from: u8 = 1,
    to: u8 = 1,
    /// Time for the colours to move by one entry.
    ms: f32 = 100,
    mode: Mode = .forward,
    /// Blend between neighbouring entries instead of snapping.
    smooth: bool = true,

    /// `forward`: colours travel toward higher indices. `reverse`: toward lower. `pingpong`: the
    /// first index sweeps through the run and back — a pulse, when the run is a ramp.
    pub const Mode = enum { forward, reverse, pingpong };
};

pub const Frame = struct {
    /// Time the frame is shown untouched before its transition starts.
    hold: u32 = 0,
    /// Duration of the transition to the next frame.
    ms: u32 = 120,
    ease: Ease = .{},
    /// Palette index per cell, row-major; 0 is empty.
    color: []u8,
    /// Splat index per cell, row-major.
    splat: []u8,

    pub fn init(gpa: Allocator, cells: usize) !Frame {
        const color = try gpa.alloc(u8, cells);
        errdefer gpa.free(color);
        const splat = try gpa.alloc(u8, cells);
        @memset(color, 0);
        @memset(splat, 0);
        return .{ .color = color, .splat = splat };
    }

    pub fn deinit(self: *Frame, gpa: Allocator) void {
        gpa.free(self.color);
        gpa.free(self.splat);
        self.* = undefined;
    }

    pub fn clone(self: *const Frame, gpa: Allocator) !Frame {
        var copy = self.*;
        copy.color = try gpa.dupe(u8, self.color);
        errdefer gpa.free(copy.color);
        copy.splat = try gpa.dupe(u8, self.splat);
        return copy;
    }
};

pub const Loop = enum { loop, pingpong, once };

/// Which two frames are on screen at a given time, and how far the blend between them is.
pub const Sample = struct {
    a: usize = 0,
    b: usize = 0,
    /// Already eased, so it may leave 0..1 when a bezier overshoots.
    t: f32 = 0,
};

pub const max_dim = 256;
pub const max_palette = 256;
pub const max_splats = 256;

pub const Document = struct {
    gpa: Allocator,
    width: u32,
    height: u32,
    /// Suggested output pixels per cell.
    cell: u32 = 16,
    /// Empty cells kept around the sprite in a render, so glow at the edge is not cut off.
    margin: u32 = 2,
    background: Color = Color.rgb(6, 6, 12),
    /// Gain on all additive light.
    exposure: f32 = 1.0,
    /// How much light past full brightness spills into the other channels (a hot core goes white).
    bloom: f32 = 0.6,
    /// 0..1: darkening between cell rows, CRT style.
    scanlines: f32 = 0,
    loop: Loop = .loop,
    palette: std.ArrayList(Color) = .empty,
    cycles: std.ArrayList(Cycle) = .empty,
    shapes: std.ArrayList(Shape) = .empty,
    splats: std.ArrayList(Splat) = .empty,
    frames: std.ArrayList(Frame) = .empty,

    /// An empty document: no palette, shapes, splats or frames. `load` fills one of these.
    pub fn initEmpty(gpa: Allocator, width: u32, height: u32) Document {
        return .{ .gpa = gpa, .width = width, .height = height };
    }

    /// A new document with the stock palette, shapes and splats, and one empty frame.
    pub fn init(gpa: Allocator, width: u32, height: u32) !Document {
        var doc = initEmpty(gpa, std.math.clamp(width, 1, max_dim), std.math.clamp(height, 1, max_dim));
        errdefer doc.deinit();
        try doc.palette.appendSlice(gpa, &default_palette);
        try doc.addDefaultShapes();
        try doc.addDefaultSplats();
        try doc.frames.append(gpa, try Frame.init(gpa, doc.cellCount()));
        return doc;
    }

    pub fn deinit(self: *Document) void {
        const gpa = self.gpa;
        for (self.shapes.items) |*s| s.deinit(gpa);
        for (self.splats.items) |*s| s.deinit(gpa);
        for (self.frames.items) |*f| f.deinit(gpa);
        self.palette.deinit(gpa);
        self.cycles.deinit(gpa);
        self.shapes.deinit(gpa);
        self.splats.deinit(gpa);
        self.frames.deinit(gpa);
        self.* = undefined;
    }

    pub fn clone(self: *const Document, gpa: Allocator) !Document {
        var copy = self.*;
        copy.gpa = gpa;
        copy.palette = .empty;
        copy.cycles = .empty;
        copy.shapes = .empty;
        copy.splats = .empty;
        copy.frames = .empty;
        errdefer copy.deinit();
        try copy.palette.appendSlice(gpa, self.palette.items);
        try copy.cycles.appendSlice(gpa, self.cycles.items);
        try copy.shapes.ensureTotalCapacity(gpa, self.shapes.items.len);
        for (self.shapes.items) |*s| copy.shapes.appendAssumeCapacity(try s.clone(gpa));
        try copy.splats.ensureTotalCapacity(gpa, self.splats.items.len);
        for (self.splats.items) |*s| copy.splats.appendAssumeCapacity(try s.clone(gpa));
        try copy.frames.ensureTotalCapacity(gpa, self.frames.items.len);
        for (self.frames.items) |*f| copy.frames.appendAssumeCapacity(try f.clone(gpa));
        return copy;
    }

    pub fn cellCount(self: *const Document) usize {
        return @as(usize, self.width) * self.height;
    }

    pub fn index(self: *const Document, x: u32, y: u32) usize {
        return @as(usize, y) * self.width + x;
    }

    // ---- stock content -------------------------------------------------------------------

    pub fn addShape(self: *Document, name: []const u8, kind: Shape.Kind, points: []const Point, smooth: f32) !usize {
        var shape = try Shape.init(self.gpa, name, kind, points, smooth);
        errdefer shape.deinit(self.gpa);
        try self.shapes.append(self.gpa, shape);
        return self.shapes.items.len - 1;
    }

    pub fn addSplat(self: *Document, splat: Splat) !usize {
        var copy = try splat.clone(self.gpa);
        errdefer copy.deinit(self.gpa);
        try self.splats.append(self.gpa, copy);
        return self.splats.items.len - 1;
    }

    pub fn addDefaultShapes(self: *Document) !void {
        for (stock_shapes) |s| _ = try self.addShape(s.name, s.kind, s.points, s.smooth);
    }

    pub fn addDefaultSplats(self: *Document) !void {
        for (stock_splats) |s| {
            var splat = s.splat;
            splat.name = s.name;
            _ = try self.addSplat(splat);
        }
    }

    // ---- frames ---------------------------------------------------------------------------

    /// Insert a frame after `after` (or first when there are none): a copy of it, or empty.
    pub fn insertFrame(self: *Document, after: usize, duplicate: bool) !usize {
        const gpa = self.gpa;
        if (self.frames.items.len == 0) {
            try self.frames.append(gpa, try Frame.init(gpa, self.cellCount()));
            return 0;
        }
        const src = @min(after, self.frames.items.len - 1);
        var frame = if (duplicate)
            try self.frames.items[src].clone(gpa)
        else blk: {
            var f = try Frame.init(gpa, self.cellCount());
            f.hold = self.frames.items[src].hold;
            f.ms = self.frames.items[src].ms;
            f.ease = self.frames.items[src].ease;
            break :blk f;
        };
        errdefer frame.deinit(gpa);
        try self.frames.insert(gpa, src + 1, frame);
        return src + 1;
    }

    pub fn removeFrame(self: *Document, at: usize) void {
        if (self.frames.items.len <= 1 or at >= self.frames.items.len) return;
        var frame = self.frames.orderedRemove(at);
        frame.deinit(self.gpa);
    }

    pub fn moveFrame(self: *Document, from: usize, to: usize) void {
        const n = self.frames.items.len;
        if (from >= n or to >= n or from == to) return;
        const frame = self.frames.orderedRemove(from);
        self.frames.insertAssumeCapacity(to, frame);
    }

    /// Change the canvas size, keeping what fits, anchored at the top left plus (`ox`, `oy`).
    pub fn resize(self: *Document, width: u32, height: u32, ox: i32, oy: i32) !void {
        const gpa = self.gpa;
        const w = std.math.clamp(width, 1, max_dim);
        const h = std.math.clamp(height, 1, max_dim);
        const cells = @as(usize, w) * h;
        for (self.frames.items) |*frame| {
            const color = try gpa.alloc(u8, cells);
            errdefer gpa.free(color);
            const splat = try gpa.alloc(u8, cells);
            @memset(color, 0);
            @memset(splat, 0);
            var y: u32 = 0;
            while (y < h) : (y += 1) {
                var x: u32 = 0;
                while (x < w) : (x += 1) {
                    const sx = @as(i64, x) - ox;
                    const sy = @as(i64, y) - oy;
                    if (sx < 0 or sy < 0 or sx >= self.width or sy >= self.height) continue;
                    const src = @as(usize, @intCast(sy)) * self.width + @as(usize, @intCast(sx));
                    const dst = @as(usize, y) * w + x;
                    color[dst] = frame.color[src];
                    splat[dst] = frame.splat[src];
                }
            }
            gpa.free(frame.color);
            gpa.free(frame.splat);
            frame.color = color;
            frame.splat = splat;
        }
        self.width = w;
        self.height = h;
    }

    // ---- time -----------------------------------------------------------------------------

    /// Length of one pass of the animation, in milliseconds (a pingpong counts there and back).
    pub fn duration(self: *const Document) f64 {
        const frames = self.frames.items;
        if (frames.len <= 1) return 0;
        var total: f64 = 0;
        switch (self.loop) {
            .loop => for (frames) |f| {
                total += @floatFromInt(f.hold + f.ms);
            },
            .once, .pingpong => {
                total = oneWay(frames);
                if (self.loop == .pingpong) total *= 2;
            },
        }
        return total;
    }

    fn oneWay(frames: []const Frame) f64 {
        var total: f64 = 0;
        for (frames, 0..) |f, i| {
            total += @floatFromInt(f.hold);
            if (i + 1 < frames.len) total += @floatFromInt(f.ms);
        }
        return total;
    }

    /// The start time of frame `at` on the forward pass.
    pub fn frameStart(self: *const Document, at: usize) f64 {
        var total: f64 = 0;
        for (self.frames.items, 0..) |f, i| {
            if (i >= at) break;
            total += @floatFromInt(f.hold + f.ms);
        }
        return total;
    }

    pub fn sample(self: *const Document, time_ms: f64) Sample {
        const frames = self.frames.items;
        const n = frames.len;
        if (n <= 1) return .{};
        var t = @max(time_ms, 0);
        switch (self.loop) {
            .loop => {
                const total = self.duration();
                if (total <= 0) return .{};
                t = @mod(t, total);
            },
            .once => {},
            .pingpong => {
                const one = oneWay(frames);
                if (one <= 0) return .{};
                t = @mod(t, one * 2);
                if (t > one) t = one * 2 - t;
            },
        }
        for (frames, 0..) |f, i| {
            const hold: f64 = @floatFromInt(f.hold);
            const ms: f64 = @floatFromInt(f.ms);
            if (t < hold) return .{ .a = i, .b = i, .t = 0 };
            t -= hold;
            const last = i + 1 == n;
            if (last and self.loop != .loop) break;
            if (t < ms) {
                const next = if (last) 0 else i + 1;
                return .{ .a = i, .b = next, .t = f.ease.eval(@floatCast(t / ms)) };
            }
            t -= ms;
        }
        return .{ .a = n - 1, .b = n - 1, .t = 0 };
    }

    /// The palette as it stands at `time_ms`, cycles applied, in linear light.
    pub fn paletteAt(self: *const Document, time_ms: f64, out: *[max_palette]Lin) void {
        const pal = self.palette.items;
        var base: [max_palette]Lin = undefined;
        for (0..max_palette) |i| {
            base[i] = if (i < pal.len) pal[i].toLinear() else .{ 0, 0, 0, 0 };
        }
        base[0] = .{ 0, 0, 0, 0 };
        out.* = base;
        for (self.cycles.items) |c| {
            if (c.to <= c.from or c.ms <= 0) continue;
            const n: usize = @as(usize, c.to) - c.from + 1;
            const nf: f64 = @floatFromInt(n);
            const phase = @max(time_ms, 0) / c.ms;
            const shift: f64 = switch (c.mode) {
                .forward => -@mod(phase, nf),
                .reverse => @mod(phase, nf),
                .pingpong => blk: {
                    const span = nf - 1;
                    const p = @mod(phase, span * 2);
                    break :blk if (p <= span) p else span * 2 - p;
                },
            };
            for (0..n) |k| {
                const src = @mod(@as(f64, @floatFromInt(k)) + shift, nf);
                const lo_f = @floor(src);
                var lo: usize = @intFromFloat(lo_f);
                if (lo >= n) lo = 0;
                const hi = (lo + 1) % n;
                const frac: f32 = @floatCast(src - lo_f);
                // A pingpong never wraps for its first index, but the last one would blend
                // across the seam of the run: hold it instead.
                const blend = c.smooth and !(c.mode == .pingpong and hi == 0);
                out[c.from + k] = if (blend)
                    lerpLin(base[c.from + lo], base[c.from + hi], frac)
                else
                    base[c.from + lo];
            }
        }
    }
};

// ---- stock palette, shapes and splats -----------------------------------------------------

pub const default_palette = [_]Color{
    Color.transparent,
    Color.rgb(0xf4, 0xf4, 0xf0), // 1 white
    Color.rgb(0xff, 0x2e, 0x63), // 2 hot pink
    Color.rgb(0xff, 0x8a, 0x3d), // 3 orange
    Color.rgb(0xff, 0xd9, 0x3d), // 4 yellow
    Color.rgb(0x6b, 0xf1, 0x78), // 5 green
    Color.rgb(0x2e, 0xe6, 0xd6), // 6 cyan
    Color.rgb(0x3d, 0x8b, 0xff), // 7 blue
    Color.rgb(0xa0, 0x5c, 0xff), // 8 violet
    Color.rgb(0x8a, 0x8f, 0xa3), // 9 grey
    Color.rgb(0x2a, 0x2d, 0x3a), // 10 dark
    Color.rgb(0x10, 0x11, 0x18), // 11 near black
};

const StockShape = struct { name: []const u8, kind: Shape.Kind = .poly, points: []const Point = &.{}, smooth: f32 = 0 };

fn star(comptime tips: usize, comptime inner: f32) [tips * 2]Point {
    var pts: [tips * 2]Point = undefined;
    for (0..tips * 2) |i| {
        const a = -std.math.pi / 2.0 + @as(f32, @floatFromInt(i)) * std.math.pi / @as(f32, @floatFromInt(tips));
        const r: f32 = if (i % 2 == 0) 1.0 else inner;
        pts[i] = .{ .x = r * @cos(a), .y = r * @sin(a) };
    }
    return pts;
}

fn ngon(comptime sides: usize, comptime start: f32) [sides]Point {
    var pts: [sides]Point = undefined;
    for (0..sides) |i| {
        const a = start + @as(f32, @floatFromInt(i)) * 2.0 * std.math.pi / @as(f32, @floatFromInt(sides));
        pts[i] = .{ .x = @cos(a), .y = @sin(a) };
    }
    return pts;
}

const tri_points = ngon(3, -std.math.pi / 2.0);
const hex_points = ngon(6, 0);
const star4_points = star(4, 0.32);
const star5_points = star(5, 0.45);

/// The shapes a new document starts with. Indices are stable: files refer to shapes by index.
pub const stock_shapes = [_]StockShape{
    .{ .name = "disc", .kind = .disc },
    .{ .name = "square", .points = &.{ .{ .x = -1, .y = -1 }, .{ .x = 1, .y = -1 }, .{ .x = 1, .y = 1 }, .{ .x = -1, .y = 1 } } },
    .{ .name = "diamond", .points = &.{ .{ .x = 0, .y = -1 }, .{ .x = 1, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = -1, .y = 0 } } },
    .{ .name = "triangle", .points = &tri_points },
    .{ .name = "hexagon", .points = &hex_points },
    .{ .name = "sparkle", .points = &star4_points },
    .{ .name = "star", .points = &star5_points },
    .{ .name = "plus", .points = &.{
        .{ .x = -0.33, .y = -1 }, .{ .x = 0.33, .y = -1 },   .{ .x = 0.33, .y = -0.33 }, .{ .x = 1, .y = -0.33 },
        .{ .x = 1, .y = 0.33 },   .{ .x = 0.33, .y = 0.33 }, .{ .x = 0.33, .y = 1 },     .{ .x = -0.33, .y = 1 },
        .{ .x = -0.33, .y = 0.33 }, .{ .x = -1, .y = 0.33 }, .{ .x = -1, .y = -0.33 },   .{ .x = -0.33, .y = -0.33 },
    } },
    .{ .name = "heart", .smooth = 0.25, .points = &.{
        .{ .x = 0, .y = -0.45 },   .{ .x = 0.3, .y = -0.9 },  .{ .x = 0.75, .y = -0.9 }, .{ .x = 1, .y = -0.5 },
        .{ .x = 0.95, .y = 0 },    .{ .x = 0.5, .y = 0.55 },  .{ .x = 0, .y = 1 },       .{ .x = -0.5, .y = 0.55 },
        .{ .x = -0.95, .y = 0 },   .{ .x = -1, .y = -0.5 },   .{ .x = -0.75, .y = -0.9 }, .{ .x = -0.3, .y = -0.9 },
    } },
    .{ .name = "squircle", .smooth = 0.6, .points = &.{ .{ .x = -1, .y = -1 }, .{ .x = 1, .y = -1 }, .{ .x = 1, .y = 1 }, .{ .x = -1, .y = 1 } } },
};

pub const shape_disc = 0;
pub const shape_square = 1;
pub const shape_diamond = 2;
pub const shape_sparkle = 5;

const StockSplat = struct { name: []const u8, splat: Splat };

/// The splats a new document starts with.
pub const stock_splats = [_]StockSplat{
    .{ .name = "phosphor", .splat = .{ .name = "", .shape = shape_disc, .size = 1.05, .core = 0.12, .power = 2.2, .glow = 1.0 } },
    .{ .name = "pixel", .splat = .{ .name = "", .shape = shape_square, .size = 0.5, .core = 1.0, .power = 1.0, .glow = 0, .body = 1.0 } },
    .{ .name = "soft block", .splat = .{ .name = "", .shape = shape_square, .size = 0.62, .core = 0.72, .power = 1.6, .glow = 0.85, .body = 0.35 } },
    .{ .name = "shadow", .splat = .{ .name = "", .shape = shape_square, .size = 0.6, .core = 0.8, .power = 1.5, .glow = 0.05, .body = 1.0 } },
    .{ .name = "shard", .splat = .{ .name = "", .shape = shape_diamond, .size = 0.7, .stretch = 2.2, .core = 0.05, .power = 1.8, .glow = 1.6 } },
    .{ .name = "sparkle", .splat = .{ .name = "", .shape = shape_sparkle, .size = 1.6, .core = 0.0, .power = 1.4, .glow = 1.3 } },
    .{ .name = "ring", .splat = .{ .name = "", .shape = shape_disc, .size = 0.9, .core = 0.75, .power = 1.5, .hole = 0.7, .glow = 1.1 } },
    .{ .name = "bloom", .splat = .{ .name = "", .shape = shape_disc, .size = 2.2, .core = 0.0, .power = 3.0, .glow = 0.55 } },
};

test "ease endpoints" {
    const kinds = [_]Ease.Kind{ .linear, .in, .out, .inout, .bezier };
    for (kinds) |k| {
        const e: Ease = .{ .kind = k };
        try std.testing.expectApproxEqAbs(@as(f32, 0), e.eval(0), 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 1), e.eval(1), 1e-3);
    }
    const step: Ease = .{ .kind = .step };
    try std.testing.expectEqual(@as(f32, 0), step.eval(0.99));
}

test "square outline radii" {
    var doc = try Document.init(std.testing.allocator, 4, 4);
    defer doc.deinit();
    const sq = doc.shapes.items[shape_square];
    try std.testing.expectApproxEqAbs(@as(f32, 1), sq.radii[0], 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, std.math.sqrt2), sq.radii[radii_n / 8], 1e-2);
    const di = doc.shapes.items[shape_diamond];
    try std.testing.expectApproxEqAbs(@as(f32, 1), di.radii[radii_n / 4], 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.7071), di.radii[radii_n / 8], 1e-2);
}

test "sampling a loop" {
    var doc = try Document.init(std.testing.allocator, 2, 2);
    defer doc.deinit();
    _ = try doc.insertFrame(0, true);
    doc.frames.items[0].ms = 100;
    doc.frames.items[1].ms = 100;
    const s = doc.sample(50);
    try std.testing.expectEqual(@as(usize, 0), s.a);
    try std.testing.expectEqual(@as(usize, 1), s.b);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s.t, 1e-4);
    const s2 = doc.sample(150);
    try std.testing.expectEqual(@as(usize, 1), s2.a);
    try std.testing.expectEqual(@as(usize, 0), s2.b);
    doc.loop = .pingpong;
    const s3 = doc.sample(150);
    try std.testing.expectEqual(@as(usize, 0), s3.a);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s3.t, 1e-4);
}
