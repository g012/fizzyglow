//! Generates the backdrops in `samples/backdrops/` (`zig build backdrops`): full scenes in the
//! manner of a point-and-click adventure's backgrounds, 160 cells by 100.
//!
//! They are not pixel art with a filter on it. A cell here is not a square: it is a splat of
//! whatever shape its material calls for, usually larger than its cell, and where splats overlap
//! their colours mix. So a wall is laid in bricks, one splat to a brick, two cells wide and offset
//! from row to row; a pavement in hexagons; a roof in scallops; foliage in leaves turned every
//! way; wet ground in flat dashes; a neon tube in dabs of light. A brick here is one splat on a
//! lattice whose other cells are left to the mortar.
//!
//! The first half of the file is the painter: ramps, materials, lattices, lights. The scenes
//! follow, each a list of shapes from back to front.
const std = @import("std");
const glow = @import("glow");
const Document = glow.Document;
const Color = glow.Color;
const Splat = glow.Splat;
const Point = glow.Point;

pub const W = 160;
pub const H = 100;

// Stock shape indices (see `model.stock_shapes`).
pub const disc = 0;
pub const square = 1;
pub const diamond = 2;
pub const triangle = 3;
pub const hexagon = 4;
pub const sparkle = 5;
pub const star = 6;
pub const plus = 7;
pub const heart = 8;
pub const squircle = 9;

// ---- noise ----------------------------------------------------------------------------------

/// A number in 0..1 that depends only on its arguments.
pub fn hash(x: i32, y: i32, salt: u32) f32 {
    var h: u32 = @bitCast(x *% 374761393 +% y *% 668265263);
    h +%= salt *% 2246822519;
    h = (h ^ (h >> 13)) *% 1274126177;
    h ^= h >> 16;
    return @as(f32, @floatFromInt(h & 0xffffff)) / 16777216.0;
}

/// Smooth noise in 0..1, with features about `scale` cells across.
pub fn noise(x: f32, y: f32, scale: f32, salt: u32) f32 {
    const fx = x / scale;
    const fy = y / scale;
    const x0 = @floor(fx);
    const y0 = @floor(fy);
    const ix: i32 = @intFromFloat(x0);
    const iy: i32 = @intFromFloat(y0);
    var tx = fx - x0;
    var ty = fy - y0;
    tx = tx * tx * (3 - 2 * tx);
    ty = ty * ty * (3 - 2 * ty);
    const a = hash(ix, iy, salt);
    const b = hash(ix + 1, iy, salt);
    const c = hash(ix, iy + 1, salt);
    const d = hash(ix + 1, iy + 1, salt);
    return (a + (b - a) * tx) + ((c + (d - c) * tx) - (a + (b - a) * tx)) * ty;
}

pub const bayer4 = [16]f32{ 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };

// ---- the painter ----------------------------------------------------------------------------

/// A run of palette entries, dark to light. A tone of 0..1 picks along it, dithered.
pub const Ramp = struct {
    first: u8,
    len: u8,

    pub fn at(self: Ramp, i: usize) u8 {
        return self.first + @as(u8, @intCast(@min(i, self.len - 1)));
    }
};

/// A few splats to choose among, so that no two neighbours need be the same.
pub const Set = struct {
    ids: [8]u8 = @splat(0),
    n: u8 = 0,

    pub fn one(id: u8) Set {
        var s: Set = .{ .n = 1 };
        s.ids[0] = id;
        return s;
    }

    pub fn pick(self: Set, h: f32) u8 {
        return self.ids[@min(@as(usize, @intFromFloat(h * @as(f32, @floatFromInt(self.n)))), self.n - 1)];
    }
};

pub const Dither = enum { bayer, noise, none };
pub const Fill = enum { none, joints, all };

/// What a surface is made of: its colours, the splats it is laid in, and the lattice they sit on.
/// With a lattice of one cell, every cell is a splat. With a larger one, each block of `bw` by
/// `bh` cells is ONE splat, placed on the block's middle cell and sized to fill the block; rows of
/// blocks shift by `stagger` cells. The other cells of a block are empty, or hold `filler`.
pub const Mat = struct {
    ramp: Ramp,
    set: Set,
    bw: u8 = 1,
    bh: u8 = 1,
    stagger: u8 = 0,
    /// What the other cells of a block hold: nothing (the background shows in the joints), a
    /// `filler` splat on the cells along the joints, or a filler on all of them (a ground colour
    /// under a motif). The filler is painted `filler_tone` away from the block's tone.
    fill: Fill = .none,
    filler: u8 = 0,
    filler_tone: f32 = -0.35,
    /// A mark left on the cells painted, for a later pass to tell surfaces apart.
    tag: u8 = 0,
    /// Tone that varies from block to block, and from cell to cell.
    jitter: f32 = 0,
    grain: f32 = 0,
    /// Tone that drifts in patches `cloud_scale` cells across.
    cloud: f32 = 0,
    cloud_scale: f32 = 8,
    /// How much of the scene's lights this surface takes.
    lit: f32 = 1,
    dither: Dither = .bayer,
    salt: u32 = 0,
    /// Relief: the cells along the edge of a shape that faces the painter's `sun` are painted this
    /// much lighter, those along the edge that faces away this much darker (less a fifth).
    bevel: f32 = 0,
    /// How far in from the edge that goes, in cells.
    bevel_width: f32 = 1,
};

/// A tone that changes across a shape.
pub const Tone = union(enum) {
    flat: f32,
    /// ax, ay, tone at a, bx, by, tone at b.
    lin: [6]f32,
    /// cx, cy, radius, tone at the centre, tone at the edge.
    rad: [5]f32,

    pub fn at(self: Tone, x: f32, y: f32) f32 {
        return switch (self) {
            .flat => |t| t,
            .lin => |l| blk: {
                const dx = l[3] - l[0];
                const dy = l[4] - l[1];
                const k = std.math.clamp(((x - l[0]) * dx + (y - l[1]) * dy) / (dx * dx + dy * dy), 0, 1);
                break :blk l[2] + (l[5] - l[2]) * k;
            },
            .rad => |r| blk: {
                const d = @min(@sqrt((x - r[0]) * (x - r[0]) + (y - r[1]) * (y - r[1])) / r[2], 1);
                break :blk r[3] + (r[4] - r[3]) * d;
            },
        };
    }
};

pub const Light = struct { x: f32, y: f32, r: f32, gain: f32 };

/// What the painter fills.
pub const Shape = union(enum) {
    /// x0, y0, x1, y1.
    rect: [4]f32,
    blob: struct { cx: f32, cy: f32, rx: f32, ry: f32, ragged: f32 = 0, salt: u32 = 0 },
    poly: []const [2]f32,
    /// x0, y0, x1, y1, width.
    line: [5]f32,

    pub fn has(s: Shape, fx: f32, fy: f32) bool {
        switch (s) {
            .rect => |r| return fx >= r[0] and fx < r[2] and fy >= r[1] and fy < r[3],
            .blob => |b| {
                const dx = (fx - b.cx) / b.rx;
                const dy = (fy - b.cy) / b.ry;
                const edge = if (b.ragged == 0) 1 else 1 + b.ragged * (noise(fx, fy, 3.5, b.salt + 31) * 2 - 1);
                return dx * dx + dy * dy <= edge * edge;
            },
            .poly => |pts| {
                var in = false;
                var j = pts.len - 1;
                for (pts, 0..) |a, k| {
                    const b = pts[j];
                    if ((a[1] > fy) != (b[1] > fy) and fx < (b[0] - a[0]) * (fy - a[1]) / (b[1] - a[1]) + a[0]) in = !in;
                    j = k;
                }
                return in;
            },
            .line => |l| {
                const dx = l[2] - l[0];
                const dy = l[3] - l[1];
                const len2 = dx * dx + dy * dy;
                const k = if (len2 == 0) 0 else std.math.clamp(((fx - l[0]) * dx + (fy - l[1]) * dy) / len2, 0, 1);
                const px = l[0] + dx * k - fx;
                const py = l[1] + dy * k - fy;
                return px * px + py * py <= l[4] * l[4] / 4;
            },
        }
    }

    /// x0, y0, x1, y1 of the cells it may touch.
    pub fn box(s: Shape) [4]f32 {
        switch (s) {
            .rect => |r| return r,
            .blob => |b| return .{ b.cx - b.rx * (1 + b.ragged), b.cy - b.ry * (1 + b.ragged), b.cx + b.rx * (1 + b.ragged) + 1, b.cy + b.ry * (1 + b.ragged) + 1 },
            .poly => |pts| {
                var r: [4]f32 = .{ pts[0][0], pts[0][1], pts[0][0], pts[0][1] };
                for (pts) |pt| r = .{ @min(r[0], pt[0]), @min(r[1], pt[1]), @max(r[2], pt[0]), @max(r[3], pt[1]) };
                return .{ r[0], r[1], r[2] + 1, r[3] + 1 };
            },
            .line => |l| return .{ @min(l[0], l[2]) - l[4] / 2, @min(l[1], l[3]) - l[4] / 2, @max(l[0], l[2]) + l[4] / 2 + 1, @max(l[1], l[3]) + l[4] / 2 + 1 },
        }
    }
};

/// One character of a `Painter.sprite`, and the cell it stands for.
pub const Key = struct { ch: u8, color: u8, splat: u8 };

const max_cells = 256 * 256;
var tag_store: [max_cells]u8 = undefined;
var tone_store: [max_cells]f32 = undefined;
var gain_store: [max_cells]f32 = undefined;
var lit_store: [max_cells]f32 = undefined;
var threshold_store: [max_cells]f32 = undefined;
var ramp_store: [max_cells]Ramp = undefined;

pub const Painter = struct {
    doc: *Document,
    w: i32,
    h: i32,
    color: []u8,
    splat: []u8,
    tag: []u8,
    // What each cell was painted with, kept so that light and shadow laid over the scene
    // afterwards (`gain*`, then `finish`) can pick its colour again along the same ramp.
    tone: []f32,
    gain: []f32,
    lit: []f32,
    threshold: []f32,
    ramps: []Ramp,
    lights: [24]Light = undefined,
    light_count: usize = 0,
    /// Where the light comes from, as a step of one cell towards it: what `Mat.bevel` goes by.
    sun: [2]f32 = .{ -0.6, -0.8 },

    pub fn init(doc: *Document) Painter {
        const f = &doc.frames.items[0];
        const n = doc.cellCount();
        @memset(tag_store[0..n], 0);
        @memset(gain_store[0..n], 0);
        @memset(ramp_store[0..n], .{ .first = 0, .len = 0 });
        return .{
            .doc = doc,
            .w = @intCast(doc.width),
            .h = @intCast(doc.height),
            .color = f.color,
            .splat = f.splat,
            .tag = tag_store[0..n],
            .tone = tone_store[0..n],
            .gain = gain_store[0..n],
            .lit = lit_store[0..n],
            .threshold = threshold_store[0..n],
            .ramps = ramp_store[0..n],
        };
    }

    pub fn ramp(self: *Painter, hexes: []const []const u8) !Ramp {
        const first = self.doc.palette.items.len;
        for (hexes) |h| try self.doc.palette.append(self.doc.gpa, try Color.parse(h));
        return .{ .first = @intCast(first), .len = @intCast(hexes.len) };
    }

    pub fn add(self: *Painter, s: Splat) !u8 {
        return @intCast(try self.doc.addSplat(s));
    }

    /// The same splat turned `n` ways between `from` and `to` degrees.
    pub fn turned(self: *Painter, base: Splat, n: u8, from: f32, to: f32) !Set {
        var set: Set = .{ .n = n };
        for (0..n) |i| {
            var s = base;
            s.rotation = from + (to - from) * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(@max(n, 2) - 1));
            set.ids[i] = try self.add(s);
        }
        return set;
    }

    pub fn shape(self: *Painter, name: []const u8, points: []const Point, smooth: f32) !u16 {
        return @intCast(try self.doc.addShape(name, .poly, points, smooth));
    }

    /// A light the surfaces painted afterwards will take, falling off to nothing at `r` cells.
    pub fn light(self: *Painter, x: f32, y: f32, r: f32, gain: f32) void {
        self.lights[self.light_count] = .{ .x = x, .y = y, .r = r, .gain = gain };
        self.light_count += 1;
    }

    fn lightAt(self: *const Painter, x: f32, y: f32) f32 {
        var sum: f32 = 0;
        for (self.lights[0..self.light_count]) |l| {
            const d = @sqrt((x - l.x) * (x - l.x) + (y - l.y) * (y - l.y)) / l.r;
            if (d < 1) sum += l.gain * (1 - d) * (1 - d);
        }
        return sum;
    }

    pub fn inside(self: *const Painter, x: i32, y: i32) bool {
        return x >= 0 and y >= 0 and x < self.w and y < self.h;
    }

    fn at(self: *const Painter, x: i32, y: i32) usize {
        return @as(usize, @intCast(y)) * @as(usize, @intCast(self.w)) + @as(usize, @intCast(x));
    }

    /// One cell, as it is: a palette index and a splat.
    pub fn put(self: *Painter, x: i32, y: i32, color: u8, splat: u8) void {
        if (!self.inside(x, y)) return;
        const i = self.at(x, y);
        self.color[i] = color;
        self.splat[i] = splat;
        self.tag[i] = 0;
        self.ramps[i].len = 0;
    }

    pub fn tagAt(self: *const Painter, x: i32, y: i32) u8 {
        if (!self.inside(x, y)) return 0;
        return self.tag[self.at(x, y)];
    }

    /// Empty an ellipse of cells, for one large splat to stand there alone.
    pub fn hole(self: *Painter, cx: f32, cy: f32, rx: f32, ry: f32) void {
        var y: i32 = @intFromFloat(@floor(cy - ry));
        while (y <= @as(i32, @intFromFloat(@ceil(cy + ry)))) : (y += 1) {
            var x: i32 = @intFromFloat(@floor(cx - rx));
            while (x <= @as(i32, @intFromFloat(@ceil(cx + rx)))) : (x += 1) {
                const dx = (@as(f32, @floatFromInt(x)) + 0.5 - cx) / rx;
                const dy = (@as(f32, @floatFromInt(y)) + 0.5 - cy) / ry;
                if (dx * dx + dy * dy <= 1) self.put(x, y, 0, 0);
            }
        }
    }

    /// The outline of a polygon, one cell thick.
    pub fn stroke(self: *Painter, pts: []const [2]f32, m: *const Mat, tone: f32) void {
        for (pts, 0..) |a, i| {
            const b = pts[(i + 1) % pts.len];
            self.line(a[0], a[1], b[0], b[1], 1.0, m, .{ .flat = tone });
        }
    }

    /// Wet ground or water from `mirror` down to `y_end`: what stands above the line, upside down,
    /// squeezed and broken into every other cell. Cells tagged `skip` are not reflected.
    pub fn reflect(self: *Painter, x0: i32, x1: i32, mirror: i32, y_end: i32, squeeze: f32, splat: u8, skip: u8) void {
        var y = mirror;
        while (y < y_end) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                if (@mod(x + y, 2) != 0) continue;
                const depth: f32 = @floatFromInt(y - mirror);
                const wobble: i32 = @intFromFloat(@sin(@as(f32, @floatFromInt(y)) * 1.9) * 1.6);
                const sx = x + wobble;
                const sy = mirror - 1 - @as(i32, @intFromFloat(depth * squeeze + hash(x, y, 77) * 2));
                const src = self.colorAt(sx, sy);
                if (src == 0 or self.tagAt(sx, sy) == skip or hash(x, y, 78) < 0.18) continue;
                self.put(x, y, src, splat);
            }
        }
    }

    /// A splat of light, on the nearest empty cell if there is one within two: a lattice leaves
    /// most of its cells empty, and taking the one that holds a block would take the block.
    pub fn spark(self: *Painter, x: i32, y: i32, color: u8, splat: u8) void {
        const near = [_][2]i32{ .{ 0, 0 }, .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 }, .{ 1, 1 }, .{ -1, 1 }, .{ 1, -1 }, .{ -1, -1 }, .{ 2, 0 }, .{ -2, 0 }, .{ 0, 2 }, .{ 0, -2 } };
        for (near) |d| {
            if (self.inside(x + d[0], y + d[1]) and self.colorAt(x + d[0], y + d[1]) == 0) return self.put(x + d[0], y + d[1], color, splat);
        }
        self.put(x, y, color, splat);
    }

    pub fn colorAt(self: *const Painter, x: i32, y: i32) u8 {
        if (!self.inside(x, y)) return 0;
        return self.color[self.at(x, y)];
    }

    fn thresholdAt(m: *const Mat, x: i32, y: i32) f32 {
        return switch (m.dither) {
            .bayer => (bayer4[@as(usize, @intCast(@mod(y, 4))) * 4 + @as(usize, @intCast(@mod(x, 4)))] + 0.5) / 16.0,
            .noise => hash(x, y, 99),
            .none => 0.5,
        };
    }

    fn pick(r: Ramp, t: f32, threshold: f32) u8 {
        const s = std.math.clamp(t, 0, 1) * @as(f32, @floatFromInt(r.len - 1));
        const lo = @floor(s);
        var i: usize = @intFromFloat(lo);
        if (s - lo > threshold) i += 1;
        return r.at(i);
    }

    /// One cell of a surface: the middle of its block gets the block's splat, the rest the filler.
    pub fn cell(self: *Painter, x: i32, y: i32, m: *const Mat, tone: f32) void {
        if (!self.inside(x, y)) return;
        const bw: i32 = m.bw;
        const bh: i32 = m.bh;
        const by = @divFloor(y, bh);
        const shifted = x + @as(i32, m.stagger) * by;
        const bx = @divFloor(shifted, bw);
        const middle = @mod(shifted, bw) == @divFloor(bw - 1, 2) and @mod(y, bh) == @divFloor(bh - 1, 2);
        const fx = @as(f32, @floatFromInt(x)) + 0.5;
        const fy = @as(f32, @floatFromInt(y)) + 0.5;
        var t = tone + m.lit * self.lightAt(fx, fy);
        if (m.jitter != 0) t += m.jitter * (hash(bx, by, m.salt) - 0.5);
        if (m.grain != 0) t += m.grain * (hash(x, y, m.salt + 7) - 0.5);
        if (m.cloud != 0) t += m.cloud * (noise(fx, fy, m.cloud_scale, m.salt + 3) - 0.5);
        const joint = (bw > 1 and @mod(shifted, bw) == bw - 1) or (bh > 1 and @mod(y, bh) == bh - 1);
        var threshold: f32 = 0;
        if (middle) {
            threshold = thresholdAt(m, bx, by);
            self.put(x, y, pick(m.ramp, t, threshold), m.set.pick(hash(bx, by, m.salt + 11)));
        } else if (m.fill == .all or (m.fill == .joints and joint)) {
            t += m.filler_tone;
            threshold = thresholdAt(m, x, y);
            self.put(x, y, pick(m.ramp, t, threshold), m.filler);
        } else {
            return self.put(x, y, 0, 0);
        }
        const i = self.at(x, y);
        self.tag[i] = m.tag;
        self.tone[i] = t;
        self.lit[i] = m.lit;
        self.threshold[i] = threshold;
        self.ramps[i] = m.ramp;
    }

    /// Cells x0..x1 and y0..y1, the upper bounds left out.
    pub fn rect(self: *Painter, x0: i32, y0: i32, x1: i32, y1: i32, m: *const Mat, tone: Tone) void {
        var y = y0;
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                const fx = @as(f32, @floatFromInt(x)) + 0.5;
                const fy = @as(f32, @floatFromInt(y)) + 0.5;
                const area: Shape = .{ .rect = .{ @floatFromInt(x0), @floatFromInt(y0), @floatFromInt(x1), @floatFromInt(y1) } };
                self.cell(x, y, m, tone.at(fx, fy) + self.relief(area, fx, fy, m));
            }
        }
    }

    /// What `Mat.bevel` adds to the tone of a cell of `area`.
    fn relief(self: *const Painter, area: Shape, fx: f32, fy: f32, m: *const Mat) f32 {
        if (m.bevel == 0) return 0;
        const sx = self.sun[0] * m.bevel_width;
        const sy = self.sun[1] * m.bevel_width;
        var d: f32 = 0;
        if (!area.has(fx + sx, fy + sy)) d += m.bevel;
        if (!area.has(fx - sx, fy - sy)) d -= m.bevel * 0.8;
        return d;
    }

    /// Any area, with its relief.
    pub fn fill(self: *Painter, area: Shape, m: *const Mat, tone: Tone) void {
        const b = area.box();
        var y: i32 = @max(@as(i32, @intFromFloat(@floor(b[1]))), 0);
        const y1: i32 = @min(@as(i32, @intFromFloat(@ceil(b[3]))), self.h);
        const x0: i32 = @max(@as(i32, @intFromFloat(@floor(b[0]))), 0);
        const x1: i32 = @min(@as(i32, @intFromFloat(@ceil(b[2]))), self.w);
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                const fx = @as(f32, @floatFromInt(x)) + 0.5;
                const fy = @as(f32, @floatFromInt(y)) + 0.5;
                if (area.has(fx, fy)) self.cell(x, y, m, tone.at(fx, fy) + self.relief(area, fx, fy, m));
            }
        }
    }

    /// Light (or shadow, with a negative amount) laid evenly over a area: see `finish`.
    pub fn gainShape(self: *Painter, area: Shape, amount: f32) void {
        const b = area.box();
        var y: i32 = @max(@as(i32, @intFromFloat(@floor(b[1]))), 0);
        const y1: i32 = @min(@as(i32, @intFromFloat(@ceil(b[3]))), self.h);
        const x0: i32 = @max(@as(i32, @intFromFloat(@floor(b[0]))), 0);
        const x1: i32 = @min(@as(i32, @intFromFloat(@ceil(b[2]))), self.w);
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                if (area.has(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5)) self.gain[self.at(x, y)] += amount;
            }
        }
    }

    /// Small things drawn cell by cell: each row a string, each character looked up in `keys`;
    /// a space or a dot leaves the cell as it is.
    pub fn sprite(self: *Painter, x0: i32, y0: i32, rows: []const []const u8, keys: []const Key) void {
        for (rows, 0..) |row, j| {
            for (row, 0..) |ch, i| {
                if (ch == ' ' or ch == '.') continue;
                for (keys) |key| {
                    if (key.ch == ch) self.put(x0 + @as(i32, @intCast(i)), y0 + @as(i32, @intCast(j)), key.color, key.splat);
                }
            }
        }
    }

    /// One cell of a surface, at a tone, whatever its lattice: the cell gets the first splat of
    /// the material's set. For patterns worked out cell by cell.
    pub fn dab(self: *Painter, x: i32, y: i32, m: *const Mat, tone: f32) void {
        if (!self.inside(x, y)) return;
        const fx = @as(f32, @floatFromInt(x)) + 0.5;
        const fy = @as(f32, @floatFromInt(y)) + 0.5;
        var t = tone + m.lit * self.lightAt(fx, fy);
        if (m.grain != 0) t += m.grain * (hash(x, y, m.salt + 7) - 0.5);
        if (m.cloud != 0) t += m.cloud * (noise(fx, fy, m.cloud_scale, m.salt + 3) - 0.5);
        const threshold = thresholdAt(m, x, y);
        self.put(x, y, pick(m.ramp, t, threshold), m.set.pick(hash(x, y, m.salt + 11)));
        const i = self.at(x, y);
        self.tag[i] = m.tag;
        self.tone[i] = t;
        self.lit[i] = m.lit;
        self.threshold[i] = threshold;
        self.ramps[i] = m.ramp;
    }

    /// An ellipse. With `ragged`, its edge wanders by that fraction of the radius: a crown of
    /// leaves, a cloud, a puff of steam.
    pub fn blob(self: *Painter, cx: f32, cy: f32, rx: f32, ry: f32, ragged: f32, m: *const Mat, tone: Tone) void {
        const reach = 1 + ragged;
        var y: i32 = @intFromFloat(@floor(cy - ry * reach));
        const y1: i32 = @intFromFloat(@ceil(cy + ry * reach));
        while (y <= y1) : (y += 1) {
            var x: i32 = @intFromFloat(@floor(cx - rx * reach));
            const x1: i32 = @intFromFloat(@ceil(cx + rx * reach));
            while (x <= x1) : (x += 1) {
                const fx = @as(f32, @floatFromInt(x)) + 0.5;
                const fy = @as(f32, @floatFromInt(y)) + 0.5;
                const dx = (fx - cx) / rx;
                const dy = (fy - cy) / ry;
                const edge = 1 + ragged * (noise(fx, fy, 3.5, m.salt + 31) * 2 - 1);
                if (dx * dx + dy * dy <= edge * edge) {
                    const area: Shape = .{ .blob = .{ .cx = cx, .cy = cy, .rx = rx, .ry = ry, .ragged = ragged, .salt = m.salt } };
                    self.cell(x, y, m, tone.at(fx, fy) + self.relief(area, fx, fy, m));
                }
            }
        }
    }

    pub fn ellipse(self: *Painter, cx: f32, cy: f32, rx: f32, ry: f32, m: *const Mat, tone: Tone) void {
        self.blob(cx, cy, rx, ry, 0, m, tone);
    }

    fn within(pts: []const [2]f32, fx: f32, fy: f32) bool {
        var in = false;
        var j = pts.len - 1;
        for (pts, 0..) |a, k| {
            const b = pts[j];
            if ((a[1] > fy) != (b[1] > fy) and fx < (b[0] - a[0]) * (fy - a[1]) / (b[1] - a[1]) + a[0]) in = !in;
            j = k;
        }
        return in;
    }

    const Box = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

    fn bounds(self: *const Painter, pts: []const [2]f32) Box {
        var lo: [2]f32 = pts[0];
        var hi: [2]f32 = pts[0];
        for (pts) |pt| {
            lo = .{ @min(lo[0], pt[0]), @min(lo[1], pt[1]) };
            hi = .{ @max(hi[0], pt[0]), @max(hi[1], pt[1]) };
        }
        return .{
            .x0 = @max(@as(i32, @intFromFloat(@floor(lo[0]))), 0),
            .y0 = @max(@as(i32, @intFromFloat(@floor(lo[1]))), 0),
            .x1 = @min(@as(i32, @intFromFloat(@ceil(hi[0]))), self.w - 1),
            .y1 = @min(@as(i32, @intFromFloat(@ceil(hi[1]))), self.h - 1),
        };
    }

    /// A polygon, by its corners.
    pub fn poly(self: *Painter, pts: []const [2]f32, m: *const Mat, tone: Tone) void {
        const box = self.bounds(pts);
        var y = box.y0;
        while (y <= box.y1) : (y += 1) {
            var x = box.x0;
            while (x <= box.x1) : (x += 1) {
                const fx = @as(f32, @floatFromInt(x)) + 0.5;
                const fy = @as(f32, @floatFromInt(y)) + 0.5;
                if (within(pts, fx, fy)) self.cell(x, y, m, tone.at(fx, fy) + self.relief(.{ .poly = pts }, fx, fy, m));
            }
        }
    }

    /// A stroke `width` cells thick.
    pub fn line(self: *Painter, x0: f32, y0: f32, x1: f32, y1: f32, width: f32, m: *const Mat, tone: Tone) void {
        const half = width / 2;
        var y: i32 = @intFromFloat(@floor(@min(y0, y1) - half));
        while (y <= @as(i32, @intFromFloat(@ceil(@max(y0, y1) + half)))) : (y += 1) {
            var x: i32 = @intFromFloat(@floor(@min(x0, x1) - half));
            while (x <= @as(i32, @intFromFloat(@ceil(@max(x0, x1) + half)))) : (x += 1) {
                const fx = @as(f32, @floatFromInt(x)) + 0.5;
                const fy = @as(f32, @floatFromInt(y)) + 0.5;
                const dx = x1 - x0;
                const dy = y1 - y0;
                const len2 = dx * dx + dy * dy;
                const k = if (len2 == 0) 0 else std.math.clamp(((fx - x0) * dx + (fy - y0) * dy) / len2, 0, 1);
                const px = x0 + dx * k - fx;
                const py = y0 + dy * k - fy;
                if (px * px + py * py <= half * half) self.cell(x, y, m, tone.at(fx, fy) + self.relief(.{ .line = .{ x0, y0, x1, y1, width } }, fx, fy, m));
            }
        }
    }

    // -- light and shadow laid over what is painted, taken up by `finish` --

    /// A pool of light (or of shadow, with a negative amount), strongest in the middle.
    pub fn gainBlob(self: *Painter, cx: f32, cy: f32, rx: f32, ry: f32, amount: f32) void {
        var y: i32 = @max(@as(i32, @intFromFloat(@floor(cy - ry))), 0);
        while (y <= @min(@as(i32, @intFromFloat(@ceil(cy + ry))), self.h - 1)) : (y += 1) {
            var x: i32 = @max(@as(i32, @intFromFloat(@floor(cx - rx))), 0);
            while (x <= @min(@as(i32, @intFromFloat(@ceil(cx + rx))), self.w - 1)) : (x += 1) {
                const dx = (@as(f32, @floatFromInt(x)) + 0.5 - cx) / rx;
                const dy = (@as(f32, @floatFromInt(y)) + 0.5 - cy) / ry;
                const d = @sqrt(dx * dx + dy * dy);
                if (d < 1) self.gain[self.at(x, y)] += amount * (1 - d) * (1 - d);
            }
        }
    }

    /// The same over a polygon, evenly: a shaft of light, a cast shadow.
    pub fn gainPoly(self: *Painter, pts: []const [2]f32, amount: f32) void {
        const box = self.bounds(pts);
        var y = box.y0;
        while (y <= box.y1) : (y += 1) {
            var x = box.x0;
            while (x <= box.x1) : (x += 1) {
                if (within(pts, @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5)) self.gain[self.at(x, y)] += amount;
            }
        }
    }

    /// Pick again the colour of every cell that light or shadow has been laid on. Whatever is
    /// painted afterwards starts clean, and may be finished in its turn.
    pub fn finish(self: *Painter) void {
        for (self.gain, 0..) |g, i| {
            if (g == 0) continue;
            self.gain[i] = 0;
            const r = self.ramps[i];
            if (r.len == 0 or self.lit[i] == 0) continue;
            self.tone[i] += self.lit[i] * g;
            self.color[i] = pick(r, self.tone[i], self.threshold[i]);
        }
    }
};

// ---- the brushes every scene shares -----------------------------------------------------------

/// The splats a scene is laid in. Each is a kind of pixel: `brick` fills two cells, `slab` twelve,
/// `leaf` is turned eight ways, `dash` lies flat and wide.
pub const Kit = struct {
    /// A hard square: frames, mullions, anything that must stay a line.
    pix: u8,
    /// A rounded square a little larger than its cell: flat surfaces that should not look gridded.
    tile: u8,
    /// A wide soft disc: skies, haze, anything that is a gradient.
    soft: u8,
    /// A flat stroke two cells wide.
    stroke: u8,
    brick: u8,
    mortar: u8,
    /// A panel four cells by three.
    slab: u8,
    /// A block of stone four cells by two.
    block: u8,
    cobble: Set,
    plank: u8,
    shingle: u8,
    leaf: Set,
    blade: Set,
    /// Flat and wide, with a little light of its own: water, wet ground, reflections.
    dash: u8,
    /// A lit pane.
    pane: u8,
    /// A dab of neon.
    neon: u8,
    /// Light and nothing else, in three sizes.
    halo: u8,
    glow_small: u8,
    glare: u8,
    rain: u8,
    twinkle: u8,
    scallop_shape: u16,
    leaf_shape: u16,

    /// With `weighted`, what is drawn rather than laid (lines, panes, tubes) counts for more than
    /// the surface it crosses, and so stays crisp on it instead of mixing into it.
    pub fn init(p: *Painter, weighted: bool) !Kit {
        const line_weight: f32 = if (weighted) 8 else 1;
        const pane_weight: f32 = if (weighted) 4 else 1;
        const leaf_shape = try p.shape("leaf", &.{ .{ .x = 0, .y = -1 }, .{ .x = 0.5, .y = -0.35 }, .{ .x = 0.48, .y = 0.35 }, .{ .x = 0, .y = 1 }, .{ .x = -0.48, .y = 0.35 }, .{ .x = -0.5, .y = -0.35 } }, 0.5);
        const blade_shape = try p.shape("blade", &.{ .{ .x = 0, .y = -1 }, .{ .x = 0.3, .y = 0.1 }, .{ .x = 0.22, .y = 1 }, .{ .x = -0.22, .y = 1 }, .{ .x = -0.3, .y = 0.1 } }, 0.2);
        const scallop_shape = try p.shape("scallop", &.{ .{ .x = -1, .y = -0.7 }, .{ .x = 1, .y = -0.7 }, .{ .x = 1, .y = 0.1 }, .{ .x = 0.62, .y = 0.78 }, .{ .x = 0, .y = 1 }, .{ .x = -0.62, .y = 0.78 }, .{ .x = -1, .y = 0.1 } }, 0.3);
        return .{
            .scallop_shape = scallop_shape,
            .leaf_shape = leaf_shape,
            .pix = try p.add(.{ .name = "pix", .shape = square, .size = 0.52, .core = 0.92, .power = 1.0, .glow = 0, .body = 1, .weight = line_weight }),
            .tile = try p.add(.{ .name = "tile", .shape = squircle, .size = 0.88, .core = 0.3, .power = 1.4, .glow = 0, .body = 1 }),
            .soft = try p.add(.{ .name = "soft", .shape = disc, .size = 1.3, .core = 0.4, .power = 1.6, .glow = 0, .body = 1 }),
            .stroke = try p.add(.{ .name = "stroke", .shape = disc, .size = 1.7, .stretch = 0.5, .core = 0.35, .power = 1.5, .glow = 0, .body = 1, .dx = 0.5 }),
            .brick = try p.add(.{ .name = "brick", .shape = squircle, .size = 1.02, .stretch = 0.5, .core = 0.78, .power = 1.2, .glow = 0, .body = 1, .dx = 0.5 }),
            .mortar = try p.add(.{ .name = "mortar", .shape = disc, .size = 0.4, .stretch = 1.2, .core = 0.2, .power = 1.5, .glow = 0, .body = 0.9, .dx = 0.5 }),
            .slab = try p.add(.{ .name = "slab", .shape = squircle, .size = 2.02, .stretch = 0.75, .core = 0.86, .power = 1.2, .glow = 0, .body = 1, .dx = 0.5 }),
            .block = try p.add(.{ .name = "block", .shape = squircle, .size = 2.02, .stretch = 0.5, .core = 0.82, .power = 1.2, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 }),
            .cobble = try p.turned(.{ .name = "cobble", .shape = hexagon, .size = 1.1, .core = 0.62, .power = 1.3, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 }, 4, 0, 45),
            .plank = try p.add(.{ .name = "plank", .shape = square, .size = 1.0, .stretch = 3.0, .core = 0.84, .power = 1.2, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 }),
            .shingle = try p.add(.{ .name = "shingle", .shape = scallop_shape, .size = 1.2, .stretch = 1.0, .core = 0.7, .power = 1.3, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 }),
            .leaf = try p.turned(.{ .name = "leaf", .shape = leaf_shape, .size = 1.15, .core = 0.45, .power = 1.4, .glow = 0, .body = 1 }, 8, -80, 80),
            .blade = try p.turned(.{ .name = "blade", .shape = blade_shape, .size = 1.3, .stretch = 1.5, .core = 0.4, .power = 1.3, .glow = 0, .body = 1, .dy = -0.4 }, 5, -24, 24),
            .dash = try p.add(.{ .name = "dash", .shape = disc, .size = 1.5, .stretch = 0.3, .core = 0.25, .power = 1.4, .glow = 0.22, .body = 1 }),
            .pane = try p.add(.{ .name = "pane", .shape = squircle, .size = 0.8, .core = 0.45, .power = 1.3, .glow = 0.5, .body = 1, .weight = pane_weight }),
            .neon = try p.add(.{ .name = "neon", .shape = squircle, .size = 0.8, .core = 0.25, .power = 1.6, .glow = 1.5, .body = 0.7, .weight = pane_weight }),
            .halo = try p.add(.{ .name = "halo", .shape = disc, .size = 7.0, .core = 0.0, .power = 2.8, .glow = 0.7, .body = 0 }),
            .glow_small = try p.add(.{ .name = "glow", .shape = disc, .size = 2.6, .core = 0.0, .power = 2.4, .glow = 0.5, .body = 0 }),
            .glare = try p.add(.{ .name = "glare", .shape = sparkle, .size = 2.4, .core = 0.0, .power = 1.6, .glow = 0.9, .body = 0.4 }),
            .rain = try p.add(.{ .name = "rain", .shape = diamond, .size = 0.3, .stretch = 8.0, .rotation = 14, .core = 0.0, .power = 1.2, .glow = 0.4, .body = 0 }),
            .twinkle = try p.add(.{ .name = "twinkle", .shape = sparkle, .size = 1.2, .core = 0.0, .power = 1.5, .glow = 1.1, .body = 0.5 }),
        };
    }

    // The surfaces, each a ramp laid in one of the splats above.

    pub fn flat(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.pix), .lit = 0, .dither = .none };
    }
    pub fn smooth(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.tile), .grain = 0.06 };
    }
    pub fn haze(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.soft), .lit = 0 };
    }
    pub fn strokes(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.stroke), .bw = 2, .stagger = 1, .fill = .all, .filler = k.soft, .filler_tone = 0, .lit = 0 };
    }
    pub fn bricks(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.brick), .bw = 2, .stagger = 1, .fill = .joints, .filler = k.mortar, .jitter = 0.22, .dither = .none };
    }
    pub fn slabs(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.slab), .bw = 4, .bh = 3, .stagger = 2, .jitter = 0.14, .dither = .none };
    }
    pub fn blocks(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.block), .bw = 4, .bh = 2, .stagger = 2, .jitter = 0.2, .dither = .none };
    }
    pub fn cobbles(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = k.cobble, .bw = 2, .bh = 2, .stagger = 1, .jitter = 0.3, .dither = .none };
    }
    pub fn planks(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.plank), .bw = 2, .bh = 6, .stagger = 0, .jitter = 0.3, .dither = .none };
    }
    pub fn shingles(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.shingle), .bw = 2, .bh = 2, .stagger = 1, .jitter = 0.3, .dither = .none };
    }
    pub fn leaves(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = k.leaf, .grain = 0.3, .cloud = 0.5, .cloud_scale = 5, .dither = .noise, .lit = 0.6 };
    }
    pub fn grass(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = k.blade, .grain = 0.35, .cloud = 0.3, .cloud_scale = 6, .dither = .noise, .lit = 0.7 };
    }
    pub fn water(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.dash), .grain = 0.18, .dither = .noise, .lit = 0.8 };
    }
    pub fn panes(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.pane), .lit = 0, .grain = 0.1 };
    }
    pub fn tubes(k: Kit, r: Ramp) Mat {
        return .{ .ramp = r, .set = .one(k.neon), .lit = 0, .dither = .none };
    }
};

fn newScene(gpa: std.mem.Allocator, background: []const u8) !Document {
    return newSceneSized(gpa, W, H, 12, background);
}

pub fn newSceneSized(gpa: std.mem.Allocator, w: u32, h: u32, cell: u32, background: []const u8) !Document {
    var doc = try Document.init(gpa, w, h);
    errdefer doc.deinit();
    doc.margin = 0;
    doc.cell = cell;
    doc.background = try Color.parse(background);
    return doc;
}

// ---- scenes -----------------------------------------------------------------------------------

/// A street after rain, seen square on: three fronts, a gap of sky between them, wet ground.
/// Brick, panel and stone are each their own lattice; the signs are stock shapes used as letters;
/// the road is the street above it, upside down, in dashes.
fn neonStreet(gpa: std.mem.Allocator) !Document {
    var doc = try newScene(gpa, "#05050c");
    errdefer doc.deinit();
    doc.bloom = 0.55;
    var p = Painter.init(&doc);
    const k = try Kit.init(&p, false);

    const night = try p.ramp(&.{ "#060716", "#0c0f2c", "#181744", "#341c5e", "#5e246c", "#963672", "#cc5a78", "#f09080" });
    const far = try p.ramp(&.{ "#090b22", "#11143a", "#1a1e50", "#282a68", "#3c3880" });
    const moon = try p.ramp(&.{ "#5a3c86", "#9a70b0", "#d8b0d8", "#fbeaf2" });
    const brick = try p.ramp(&.{ "#150a18", "#2c1226", "#4c1c34", "#7a2a44", "#b04a62", "#ec8098" });
    const panel = try p.ramp(&.{ "#0a161e", "#122a34", "#1e4852", "#327078", "#62a8a8", "#a6e0d4" });
    const slate = try p.ramp(&.{ "#09091a", "#14162e", "#22264a", "#363e6c", "#5a64a0", "#90a0d8" });
    const stone = try p.ramp(&.{ "#0c0c18", "#1a1c2c", "#2e3246", "#4a526a", "#7882a0", "#b0bcd8" });
    const metal = try p.ramp(&.{ "#0a0c14", "#1c2230", "#38445a", "#687a94", "#a8bcd0" });
    const warm = try p.ramp(&.{ "#3a160c", "#8a3812", "#d87424", "#ffbc4c", "#fff0a4" });
    const cyan = try p.ramp(&.{ "#062028", "#0c4858", "#168898", "#3cd0e0", "#b4fff8" });
    const pink = try p.ramp(&.{ "#3c0a30", "#8a1458", "#e02c88", "#ff70b8", "#ffd0ec" });
    const dark = try p.ramp(&.{ "#04040a", "#0a0a14", "#12121e" });
    const red = try p.ramp(&.{ "#3a0810", "#a01420", "#ff3838" });
    // The billboard's colours travel: a run that a cycle rotates.
    const holo = try p.ramp(&.{ "#ff3ca0", "#c040ff", "#5a60ff", "#30c8ff", "#40ffd0", "#c040ff" });
    try doc.cycles.append(gpa, .{ .from = holo.first, .to = holo.first + holo.len - 1, .ms = 420, .mode = .forward, .smooth = true });
    // A tube that is about to go, and a beacon.
    const flicker = try p.ramp(&.{ "#ff70b8", "#ff70b8", "#8a1458", "#ff70b8", "#e02c88", "#ff70b8", "#ff70b8", "#ff70b8" });
    try doc.cycles.append(gpa, .{ .from = flicker.first, .to = flicker.first + flicker.len - 1, .ms = 110, .mode = .forward, .smooth = false });
    const beacon = try p.ramp(&.{ "#ff3838", "#3a0810", "#3a0810" });
    try doc.cycles.append(gpa, .{ .from = beacon.first, .to = beacon.first + beacon.len - 1, .ms = 600, .mode = .forward, .smooth = true });

    var sky = k.strokes(night);
    sky.tag = 1;
    var smog = k.haze(night);
    smog.cloud = 0.3;
    smog.cloud_scale = 11;
    smog.tag = 1;
    var far_wall = k.smooth(far);
    far_wall.lit = 0;
    far_wall.tag = 1;
    const line_dark = k.flat(dark);
    const frame = k.flat(metal);
    var steel = k.smooth(metal);
    steel.lit = 0.6;

    // -- the sky, the moon, the towers a long way off --
    p.rect(0, 0, W, 44, &sky, .{ .lin = .{ 0, 2, 0.02, 0, 40, 0.86 } });
    p.rect(44, 28, 124, 44, &smog, .{ .lin = .{ 0, 28, 0.62, 0, 40, 1.0 } });
    const moon_mat: Mat = .{ .ramp = moon, .set = .one(k.soft), .lit = 0, .cloud = 0.35, .cloud_scale = 4, .dither = .noise };
    p.ellipse(88, 15, 10.5, 10.5, &moon_mat, .{ .rad = .{ 84, 11, 15, 1.0, 0.25 } });
    p.spark(88, 15, moon.at(3), k.halo);

    const towers = [_][3]i32{ .{ 44, 51, 17 }, .{ 50, 57, 24 }, .{ 56, 64, 9 }, .{ 65, 70, 27 }, .{ 71, 80, 20 }, .{ 81, 86, 26 }, .{ 99, 108, 21 }, .{ 107, 115, 7 }, .{ 114, 124, 18 } };
    // Each: left edge, right edge, top.
    for (towers, 0..) |t, n| {
        const depth: f32 = if (n % 2 == 0) 0.05 else 0.3;
        p.rect(t[0], t[2], t[1], 44, &far_wall, .{ .lin = .{ 0, @floatFromInt(t[2]), depth, 0, 44, depth + 0.5 } });
        // Windows: a few lit, most not, in rows.
        var y = t[2] + 2;
        while (y < 42) : (y += 2) {
            var x = t[0] + 1;
            while (x < t[1] - 1) : (x += 2) {
                const h = hash(x, y, 5);
                if (h < 0.2) p.put(x, y, if (h < 0.13) warm.at(3) else cyan.at(3), k.pane);
            }
        }
        if (n % 3 == 0) {
            p.rect(t[0] + 2, t[2] - 4, t[0] + 3, t[2], &line_dark, .{ .flat = 1 });
            p.put(t[0] + 2, t[2] - 5, beacon.first, k.neon);
        }
    }
    const stars = [_][2]i32{ .{ 50, 3 }, .{ 61, 6 }, .{ 70, 2 }, .{ 76, 9 }, .{ 103, 3 }, .{ 111, 12 }, .{ 119, 5 }, .{ 97, 30 } };
    for (stars[0..7]) |s| p.put(s[0], s[1], moon.at(3), k.twinkle);

    // -- the line that crosses the gap, and the train on it --
    p.rect(44, 33, 124, 35, &line_dark, .{ .flat = 0.6 });
    p.rect(44, 35, 124, 36, &frame, .{ .flat = 0.3 });
    for ([_]i32{ 68, 98 }) |x| p.rect(x, 36, x + 2, 44, &line_dark, .{ .flat = 0.8 });
    p.rect(74, 28, 102, 33, &steel, .{ .lin = .{ 0, 28, 1.0, 0, 33, 0.55 } });
    p.rect(102, 29, 104, 33, &steel, .{ .flat = 0.7 });
    // Two cars, higher up, going the other way.
    for ([_][2]i32{ .{ 68, 14 }, .{ 50, 26 } }) |car| {
        p.rect(car[0], car[1], car[0] + 3, car[1] + 1, &line_dark, .{ .flat = 0.5 });
        p.spark(car[0] + 3, car[1], warm.at(4), k.glow_small);
        p.put(car[0] - 1, car[1], red.at(2), k.neon);
    }
    var wx: i32 = 76;
    while (wx < 101) : (wx += 2) p.put(wx, 30, cyan.at(4), k.pane);
    p.spark(104, 31, warm.at(4), k.glow_small);

    // -- the lights, before the fronts that take them --
    p.light(35, 30, 28, 0.75); // the pink sign
    p.light(16, 70, 20, 0.6); // the bar
    p.light(52, 50, 24, 0.6); // the street lamp
    p.light(90, 70, 20, 0.7); // the doorway
    p.light(107, 71, 12, 0.55); // the machine
    p.light(145, 30, 26, 0.75); // the blue sign
    p.light(107, 29, 16, 0.45); // the billboard

    // -- the alley between the first two fronts: haze, and what stands in it --
    p.rect(44, 44, 60, 80, &smog, .{ .lin = .{ 0, 44, 0.9, 0, 80, 0.35 } });
    p.rect(47, 52, 53, 80, &far_wall, .{ .lin = .{ 0, 52, 0.7, 0, 80, 0.2 } });
    p.rect(54, 60, 59, 80, &far_wall, .{ .lin = .{ 0, 60, 0.5, 0, 80, 0.1 } });

    // -- the first front: brick, a bar, a sign in a script nobody reads --
    const wall_a = k.bricks(brick);
    p.rect(0, 0, 44, 80, &wall_a, .{ .lin = .{ 0, 0, 0.12, 0, 80, 0.3 } });
    p.rect(42, 0, 44, 80, &steel, .{ .lin = .{ 42, 0, 0.7, 44, 0, 0.25 } });
    const blinds = k.panes(warm);
    const glass: Mat = .{ .ramp = slate, .set = .one(k.tile), .lit = 0.5, .grain = 0.1 };
    const tv = k.panes(pink);
    for ([_]i32{ 8, 26, 44 }, 0..) |wy, row| {
        for ([_]i32{ 4, 17 }, 0..) |wx0, col| {
            p.rect(wx0, wy, wx0 + 9, wy + 11, &line_dark, .{ .flat = 0.5 });
            const kind = (row * 2 + col) % 4;
            if (kind == 0) {
                // Blinds: light in bars.
                var y = wy + 1;
                while (y < wy + 10) : (y += 1) p.rect(wx0 + 1, y, wx0 + 8, y + 1, &blinds, .{ .flat = if (@mod(y, 2) == 0) 0.75 else 0.2 });
            } else if (kind == 3) {
                p.rect(wx0 + 1, wy + 1, wx0 + 8, wy + 10, &tv, .{ .rad = .{ @floatFromInt(wx0 + 6), @floatFromInt(wy + 7), 7, 0.8, 0.1 } });
            } else {
                p.rect(wx0 + 1, wy + 1, wx0 + 8, wy + 10, &glass, .{ .lin = .{ @floatFromInt(wx0), @floatFromInt(wy), 0.5, @floatFromInt(wx0 + 8), @floatFromInt(wy + 10), 0.1 } });
            }
            p.rect(wx0 + 4, wy + 1, wx0 + 5, wy + 10, &line_dark, .{ .flat = 0.5 });
            p.rect(wx0 - 1, wy + 11, wx0 + 10, wy + 12, &frame, .{ .flat = 0.55 });
        }
    }
    // An air conditioner under one of them, and what drips from it.
    p.rect(17, 38, 24, 42, &steel, .{ .lin = .{ 0, 38, 0.7, 0, 42, 0.3 } });
    for ([_]i32{ 18, 20, 22 }) |x| p.put(x, 40, dark.at(1), k.pix);
    // The sign: a dark board, a frame of light, five letters.
    p.rect(29, 6, 42, 54, &line_dark, .{ .flat = 0.4 });
    const tube_pink = k.tubes(pink);
    const tube_cyan = k.tubes(cyan);
    var sy: i32 = 7;
    while (sy < 53) : (sy += 2) {
        p.cell(30, sy, &tube_cyan, 0.75);
        p.cell(40, sy, &tube_cyan, 0.75);
    }
    const letter = try p.add(.{ .name = "letter ring", .shape = disc, .size = 2.6, .core = 0.75, .power = 1.6, .hole = 0.62, .glow = 1.5, .body = 0.8 });
    const letter_tri = try p.add(.{ .name = "letter delta", .shape = triangle, .size = 2.8, .core = 0.7, .power = 1.6, .hole = 0.55, .glow = 1.5, .body = 0.8, .dy = 0.3 });
    const letter_plus = try p.add(.{ .name = "letter cross", .shape = plus, .size = 2.6, .core = 0.5, .power = 1.5, .glow = 1.5, .body = 0.8 });
    const letter_dia = try p.add(.{ .name = "letter lozenge", .shape = diamond, .size = 2.7, .core = 0.7, .power = 1.6, .hole = 0.55, .glow = 1.5, .body = 0.8 });
    const letter_hex = try p.add(.{ .name = "letter cell", .shape = hexagon, .size = 2.6, .core = 0.75, .power = 1.6, .hole = 0.6, .glow = 1.5, .body = 0.8 });
    const letter_star = try p.add(.{ .name = "letter star", .shape = star, .size = 2.8, .core = 0.4, .power = 1.5, .glow = 1.5, .body = 0.8 });
    p.put(35, 12, pink.at(3), letter);
    p.put(35, 21, flicker.first, letter_tri);
    p.put(35, 30, pink.at(3), letter_plus);
    p.put(35, 39, pink.at(3), letter_dia);
    p.put(35, 48, pink.at(3), letter_hex);
    // The bar: an awning in stripes, a window full of light, a door.
    var ax: i32 = 2;
    while (ax < 31) : (ax += 1) {
        const stripe = k.smooth(if (@mod(@divFloor(ax, 3), 2) == 0) red else stone);
        p.rect(ax, 57, ax + 1, 62, &stripe, .{ .lin = .{ 0, 57, 0.9, 0, 62, 0.45 } });
    }
    p.rect(3, 62, 30, 78, &line_dark, .{ .flat = 0.5 });
    const bar = k.panes(warm);
    p.rect(4, 63, 29, 77, &bar, .{ .rad = .{ 16, 67, 16, 0.95, 0.3 } });
    // Shelves, bottles, someone at the counter.
    p.rect(4, 67, 29, 68, &line_dark, .{ .flat = 0.5 });
    for ([_]i32{ 6, 8, 11, 13, 20, 23, 26 }) |bx| p.rect(bx, 64 + @mod(bx, 2), bx + 1, 67, &line_dark, .{ .flat = 0.5 });
    p.rect(4, 73, 29, 77, &line_dark, .{ .flat = 0.9 });
    p.ellipse(17, 70.5, 2.2, 2.2, &line_dark, .{ .flat = 0.5 });
    p.rect(14, 72, 20, 74, &line_dark, .{ .flat = 0.5 });
    p.spark(16, 66, warm.at(4), k.halo);
    p.rect(32, 62, 41, 80, &steel, .{ .lin = .{ 32, 0, 0.25, 41, 0, 0.55 } });
    p.rect(32, 62, 41, 63, &line_dark, .{ .flat = 0.5 });
    p.rect(35, 65, 38, 69, &bar, .{ .flat = 0.7 });
    p.put(39, 72, metal.at(4), k.pix);

    // -- the second front: low, in panels, with a doorway lit from inside --
    const wall_b = k.slabs(panel);
    p.rect(60, 40, 120, 80, &wall_b, .{ .lin = .{ 0, 40, 0.3, 0, 80, 0.16 } });
    p.rect(59, 38, 121, 40, &steel, .{ .lin = .{ 0, 38, 0.8, 0, 40, 0.4 } });
    // A strip of windows, some of them awake.
    p.rect(63, 45, 117, 53, &line_dark, .{ .flat = 0.5 });
    const office = k.panes(cyan);
    var ox: i32 = 64;
    var bay: usize = 0;
    while (ox < 116) : ({
        ox += 6;
        bay += 1;
    }) {
        const lit = bay % 3 != 1;
        if (lit) p.rect(ox, 46, ox + 5, 52, if (bay % 4 == 0) &blinds else &office, .{ .lin = .{ 0, 46, 0.75, 0, 52, 0.35 } }) else p.rect(ox, 46, ox + 5, 52, &glass, .{ .flat = 0.2 });
    }
    // The doorway, and the bar of light over it.
    p.rect(82, 58, 99, 80, &line_dark, .{ .flat = 0.5 });
    const inside = k.panes(cyan);
    p.rect(84, 60, 97, 80, &inside, .{ .rad = .{ 90.5, 64, 18, 1.0, 0.2 } });
    p.rect(90, 60, 91, 80, &line_dark, .{ .flat = 0.5 });
    var dx: i32 = 82;
    while (dx < 99) : (dx += 1) p.cell(dx, 56, &tube_cyan, 0.8);
    p.spark(90, 62, cyan.at(3), k.halo);
    // A vent, pipes, a machine that sells things.
    p.ellipse(71, 67, 4.2, 4.2, &line_dark, .{ .flat = 0.5 });
    const vent = try p.add(.{ .name = "vent", .shape = disc, .size = 3.6, .core = 0.8, .power = 1.4, .hole = 0.72, .glow = 0, .body = 1 });
    const fan = try p.add(.{ .name = "fan", .shape = plus, .size = 3.0, .rotation = 22, .core = 0.6, .power = 1.3, .glow = 0, .body = 1 });
    p.put(71, 67, metal.at(2), fan);
    p.put(70, 66, metal.at(3), vent);
    p.rect(60, 56, 80, 57, &steel, .{ .flat = 0.6 });
    p.rect(79, 57, 80, 80, &steel, .{ .flat = 0.5 });
    p.rect(103, 64, 112, 80, &line_dark, .{ .flat = 0.5 });
    const machine = k.panes(pink);
    p.rect(104, 65, 111, 75, &machine, .{ .lin = .{ 0, 65, 0.9, 0, 75, 0.45 } });
    for ([_]i32{ 105, 107, 109 }) |mx| {
        p.put(mx, 67, cyan.at(3), k.pane);
        p.put(mx, 70, warm.at(3), k.pane);
        p.put(mx, 73, holo.first + 4, k.pane);
    }
    p.rect(105, 77, 110, 79, &line_dark, .{ .flat = 0.9 });
    p.spark(107, 70, pink.at(3), k.halo);
    // On the roof: a tank, a mast, and a board that never stops.
    p.rect(64, 28, 74, 38, &steel, .{ .lin = .{ 64, 0, 0.25, 74, 0, 0.8 } });
    p.ellipse(69, 28, 5, 1.6, &steel, .{ .flat = 0.75 });
    p.rect(65, 38, 66, 40, &line_dark, .{ .flat = 0.5 });
    p.rect(72, 38, 73, 40, &line_dark, .{ .flat = 0.5 });
    p.rect(98, 36, 99, 40, &line_dark, .{ .flat = 0.5 });
    p.rect(115, 36, 116, 40, &line_dark, .{ .flat = 0.5 });
    p.rect(95, 20, 119, 37, &line_dark, .{ .flat = 0.5 });
    const screen: Mat = .{ .ramp = holo, .set = .one(k.pane), .lit = 0, .dither = .bayer };
    p.rect(96, 21, 118, 36, &screen, .{ .lin = .{ 96, 21, 0.0, 118, 36, 1.0 } });
    const eye = try p.add(.{ .name = "logo", .shape = disc, .size = 5.0, .stretch = 0.6, .core = 0.8, .power = 1.5, .hole = 0.66, .glow = 1.0, .body = 0.9 });
    p.put(107, 28, moon.at(3), eye);
    p.spark(106, 27, moon.at(3), k.glare);

    // -- the third front: stone, small windows, a sign in blue --
    const wall_c = k.blocks(slate);
    p.rect(124, 4, W, 80, &wall_c, .{ .lin = .{ 0, 4, 0.14, 0, 80, 0.3 } });
    p.rect(123, 2, W, 4, &steel, .{ .flat = 0.7 });
    p.rect(120, 44, 124, 80, &smog, .{ .lin = .{ 0, 44, 0.8, 0, 80, 0.2 } });
    var cy: i32 = 9;
    while (cy < 56) : (cy += 8) {
        for ([_]i32{ 127, 133, 151, 156 }) |cx| {
            p.rect(cx - 1, cy - 1, cx + 3, cy + 5, &line_dark, .{ .flat = 0.5 });
            const h = hash(cx, cy, 21);
            if (h < 0.35) p.rect(cx, cy, cx + 2, cy + 4, &blinds, .{ .flat = 0.7 }) else if (h < 0.5) p.rect(cx, cy, cx + 2, cy + 4, &office, .{ .flat = 0.7 }) else p.rect(cx, cy, cx + 2, cy + 4, &glass, .{ .flat = 0.25 });
        }
    }
    p.rect(139, 8, 150, 56, &line_dark, .{ .flat = 0.4 });
    sy = 9;
    while (sy < 55) : (sy += 2) {
        p.cell(140, sy, &tube_pink, 0.75);
        p.cell(148, sy, &tube_pink, 0.75);
    }
    p.put(144, 14, cyan.at(3), letter_star);
    p.put(144, 23, cyan.at(3), letter);
    p.put(144, 32, cyan.at(3), letter_dia);
    p.put(144, 41, cyan.at(3), letter_plus);
    p.put(144, 50, cyan.at(3), letter_tri);
    // A shutter, and a door with a red eye over it.
    var gy: i32 = 62;
    while (gy < 80) : (gy += 1) p.rect(127, gy, 147, gy + 1, &steel, .{ .flat = if (@mod(gy, 2) == 0) 0.55 else 0.2 });
    p.rect(126, 61, 148, 62, &line_dark, .{ .flat = 0.5 });
    p.rect(151, 64, 158, 80, &line_dark, .{ .flat = 0.9 });
    p.rect(152, 65, 157, 80, &steel, .{ .lin = .{ 152, 0, 0.2, 157, 0, 0.45 } });
    p.put(154, 62, beacon.first, k.neon);

    // -- what the fronts have grown: a fire escape, a small sign, railings, a mast, a scooter --
    for ([_]i32{ 21, 39 }) |fy| {
        p.rect(2, fy, 29, fy + 1, &steel, .{ .flat = 0.75 });
        p.rect(2, fy - 4, 29, fy - 3, &steel, .{ .flat = 0.5 });
        var fx: i32 = 2;
        while (fx < 29) : (fx += 3) p.rect(fx, fy - 3, fx + 1, fy, &steel, .{ .flat = 0.45 });
    }
    p.line(25, 22, 9, 36, 1.0, &steel, .{ .flat = 0.6 });
    p.line(27, 22, 11, 36, 1.0, &steel, .{ .flat = 0.6 });
    p.line(9, 40, 23, 54, 1.0, &steel, .{ .flat = 0.6 });
    p.line(11, 40, 25, 54, 1.0, &steel, .{ .flat = 0.6 });
    const tube_warm = k.tubes(warm);
    for ("## # ### ## # ## ###", 5..) |ch, x| {
        if (ch == '#') p.cell(@intCast(x), 55, &tube_warm, 0.78);
    }
    p.rect(60, 35, 95, 36, &steel, .{ .flat = 0.7 });
    var rail: i32 = 60;
    while (rail < 95) : (rail += 5) p.rect(rail, 35, rail + 1, 38, &steel, .{ .flat = 0.5 });
    p.rect(80, 21, 81, 38, &line_dark, .{ .flat = 0.5 });
    p.rect(78, 24, 83, 25, &line_dark, .{ .flat = 0.5 });
    p.rect(79, 28, 82, 29, &line_dark, .{ .flat = 0.5 });
    p.put(80, 20, beacon.first, k.neon);
    // Paint on the shutter: somebody's name.
    const spray = k.smooth(pink);
    const spray_cyan = k.smooth(cyan);
    p.line(130, 76, 133, 67, 1.2, &spray, .{ .flat = 0.55 });
    p.line(133, 67, 136, 76, 1.2, &spray, .{ .flat = 0.55 });
    p.line(136, 76, 139, 67, 1.2, &spray, .{ .flat = 0.55 });
    p.line(139, 67, 143, 75, 1.2, &spray, .{ .flat = 0.55 });
    p.line(129, 78, 145, 77, 1.0, &spray_cyan, .{ .flat = 0.5 });
    for ([_]i32{ 63, 76, 100 }) |bx| p.rect(bx, 81, bx + 1, 85, &steel, .{ .flat = 0.6 });
    // A scooter, left where it should not be.
    const wheel = try p.add(.{ .name = "wheel", .shape = disc, .size = 1.7, .core = 0.8, .power = 1.4, .hole = 0.45, .glow = 0, .body = 1 });
    p.poly(&.{ .{ 119, 80 }, .{ 127, 79 }, .{ 129, 82 }, .{ 120, 83.5 } }, &spray, .{ .lin = .{ 119, 79, 0.75, 129, 84, 0.3 } });
    p.line(126.5, 79, 125.5, 76, 1.0, &line_dark, .{ .flat = 0.5 });
    p.hole(120.5, 84.5, 1.6, 1.6);
    p.hole(128.5, 84.5, 1.6, 1.6);
    p.put(120, 84, metal.at(1), wheel);
    p.put(128, 84, metal.at(1), wheel);
    p.put(118, 80, red.at(2), k.neon);
    p.spark(129, 80, cyan.at(4), k.glow_small);

    // -- wires across the gap, with lanterns on them --
    const lantern = k.panes(warm);
    for ([_][3]f32{ .{ 44, 9, 7 }, .{ 44, 22, 5 } }) |wire| {
        var x: f32 = 44;
        while (x < 124) : (x += 1) {
            const u = (x - 84) / 40;
            const y = wire[1] + wire[2] * (1 - u * u);
            p.cell(@intFromFloat(x), @intFromFloat(y), &line_dark, 0.5);
            if (@mod(@as(i32, @intFromFloat(x)), 13) == 5 and wire[2] > 6) {
                const lx: i32 = @intFromFloat(x);
                const ly: i32 = @intFromFloat(y);
                p.rect(lx, ly + 1, lx + 2, ly + 3, &lantern, .{ .flat = 0.8 });
                p.spark(lx, ly + 2, warm.at(3), k.glow_small);
            }
        }
    }

    // -- the pavement, the lamp, the things left on it --
    const paving = k.cobbles(stone);
    p.rect(0, 80, W, 87, &paving, .{ .lin = .{ 0, 80, 0.3, 0, 87, 0.12 } });
    p.rect(0, 86, W, 87, &frame, .{ .flat = 0.3 });
    p.rect(51, 47, 53, 86, &line_dark, .{ .flat = 0.5 });
    p.rect(50, 84, 54, 86, &line_dark, .{ .flat = 0.5 });
    p.rect(49, 45, 56, 47, &line_dark, .{ .flat = 0.5 });
    p.rect(50, 47, 55, 48, &lantern, .{ .flat = 0.9 });
    p.spark(52, 49, warm.at(4), k.halo);
    p.spark(52, 48, warm.at(4), k.glare);
    // Bags against the wall, and a cat that has seen you.
    p.ellipse(46.5, 78, 2.6, 2.4, &line_dark, .{ .flat = 0.9 });
    p.ellipse(57, 78.5, 2.2, 2.0, &line_dark, .{ .flat = 0.9 });
    // (It sits on the air conditioner.)
    p.ellipse(21.5, 36.6, 2.4, 1.5, &line_dark, .{ .flat = 0.5 });
    p.rect(19, 33, 21, 36, &line_dark, .{ .flat = 0.5 });
    p.put(19, 32, dark.at(0), k.pix);
    p.put(20, 32, dark.at(0), k.pix);
    p.rect(23, 32, 24, 36, &line_dark, .{ .flat = 0.5 });
    p.put(19, 34, warm.at(4), k.pix);
    p.put(20, 34, warm.at(4), k.pix);
    // Steam from a grate.
    const steam: Mat = .{ .ramp = stone, .set = .one(k.soft), .lit = 1.2, .cloud = 0.5, .cloud_scale = 3, .dither = .noise };
    p.blob(66, 74, 3.5, 5.5, 0.5, &steam, .{ .lin = .{ 0, 66, 0.55, 0, 80, 0.75 } });

    // -- the road: what stands above it, upside down and broken up --
    const asphalt: Mat = .{ .ramp = dark, .set = .one(k.dash), .lit = 0, .grain = 0.6, .dither = .noise };
    p.rect(0, 87, W, H, &asphalt, .{ .flat = 0.45 });
    p.reflect(0, W, 87, H, 3, k.dash, 1);

    // -- rain, over all of it --
    for (0..150) |n| {
        const x: i32 = @intFromFloat(hash(@intCast(n), 1, 300) * W);
        const y: i32 = @intFromFloat(hash(@intCast(n), 2, 300) * 84);
        p.put(x, y, slate.at(5), k.rain);
    }
    return doc;
}

/// A clockmaker's attic, in which nothing stands straight. The wallpaper is a lattice: a lilac
/// ground with a motif every fourth cell, lozenges and crosses in turn. The gears on the wall are
/// one splat each, a toothed shape with its middle taken out. The floor is squares that get
/// smaller toward a horizon that is not level.
fn clockmaker(gpa: std.mem.Allocator) !Document {
    var doc = try newScene(gpa, "#0a0612");
    errdefer doc.deinit();
    doc.bloom = 0.5;
    var p = Painter.init(&doc);
    const k = try Kit.init(&p, false);

    const purple = try p.ramp(&.{ "#1a0e30", "#2c1a50", "#452a76", "#684498", "#9870c4", "#ceb0ee" });
    const teal = try p.ramp(&.{ "#081a20", "#0e3038", "#185058", "#2a8080", "#58b8a8" });
    const wood = try p.ramp(&.{ "#22100c", "#482010", "#783a16", "#ae6024", "#de9040", "#ffd080" });
    const green = try p.ramp(&.{ "#0a1c14", "#123222", "#1c5232", "#2e7c46", "#56ac5e", "#a0e080" });
    const cream = try p.ramp(&.{ "#3a2c3c", "#6a5460", "#a08878", "#d8c098", "#fff0c4" });
    const brass = try p.ramp(&.{ "#382206", "#785010", "#be8a20", "#f0c444", "#fff2a8" });
    const warm = try p.ramp(&.{ "#3a160c", "#8a3812", "#d87424", "#ffbc4c", "#fff0a4" });
    const night = try p.ramp(&.{ "#080a20", "#101640", "#1c2868", "#30489a", "#5878c8" });
    const moon = try p.ramp(&.{ "#8a90c0", "#c8d0f0", "#f8fbff" });
    const potion = try p.ramp(&.{ "#083818", "#10802c", "#30d850", "#a8ff98" });
    const pink = try p.ramp(&.{ "#3c0a30", "#8a1458", "#e02c88", "#ff70b8", "#ffd0ec" });
    const cyan = try p.ramp(&.{ "#062028", "#0c4858", "#168898", "#3cd0e0", "#b4fff8" });
    const red = try p.ramp(&.{ "#2c0814", "#5a1020", "#981c2c", "#d64038", "#ff8858" });
    const dark = try p.ramp(&.{ "#07040c", "#0e0814", "#181020" });
    // The pendulum's bob catches the light and loses it; the brew does not keep still.
    const tick = try p.ramp(&.{ "#fff2a8", "#f0c444", "#be8a20", "#785010" });
    try doc.cycles.append(gpa, .{ .from = tick.first, .to = tick.first + tick.len - 1, .ms = 240, .mode = .pingpong, .smooth = true });
    const fizz = try p.ramp(&.{ "#a8ff98", "#30d850", "#10802c", "#30d850" });
    try doc.cycles.append(gpa, .{ .from = fizz.first, .to = fizz.first + fizz.len - 1, .ms = 300, .mode = .forward, .smooth = true });

    const line_dark = k.flat(dark);
    const frame_wood = k.smooth(wood);
    const gilt = k.smooth(brass);

    p.light(70, 19, 30, 0.45); // the lantern
    p.light(127, 52, 30, 0.7); // the bench lamp
    p.light(72, 88, 26, 0.3); // moonlight on the floor
    p.light(110, 60, 10, 0.3); // the brew

    // -- the room: ceiling, two side walls, the back wall and its panelling --
    const beams = k.blocks(wood);
    p.poly(&.{ .{ 0, 0 }, .{ 160, 0 }, .{ 132, 8 }, .{ 22, 14 } }, &beams, .{ .lin = .{ 0, 0, 0.04, 0, 14, 0.24 } });
    p.line(38, 0, 47, 12.6, 2.4, &line_dark, .{ .flat = 0.9 });
    p.line(112, 0, 104, 9.6, 2.4, &line_dark, .{ .flat = 0.9 });
    const stripes = k.planks(teal);
    p.poly(&.{ .{ 0, 0 }, .{ 22, 14 }, .{ 14, 74 }, .{ 0, 88 } }, &stripes, .{ .lin = .{ 0, 0, 0.42, 22, 0, 0.14 } });
    p.poly(&.{ .{ 160, 0 }, .{ 132, 8 }, .{ 140, 70 }, .{ 160, 84 } }, &stripes, .{ .lin = .{ 132, 0, 0.16, 160, 0, 0.46 } });
    const motif_a = try p.add(.{ .name = "motif lozenge", .shape = diamond, .size = 1.5, .core = 0.6, .power = 1.4, .glow = 0, .body = 1 });
    const motif_b = try p.add(.{ .name = "motif cross", .shape = plus, .size = 1.25, .core = 0.6, .power = 1.4, .glow = 0, .body = 1 });
    var motifs: Set = .{ .n = 2 };
    motifs.ids[0] = motif_a;
    motifs.ids[1] = motif_b;
    const paper: Mat = .{ .ramp = purple, .set = motifs, .bw = 4, .bh = 4, .stagger = 2, .fill = .all, .filler = k.soft, .filler_tone = -0.2, .lit = 0.8 };
    const back = [_][2]f32{ .{ 22, 14 }, .{ 132, 8 }, .{ 140, 70 }, .{ 14, 74 } };
    p.poly(&back, &paper, .{ .lin = .{ 0, 10, 0.44, 0, 74, 0.62 } });
    const boards = k.planks(wood);
    p.poly(&.{ .{ 15.6, 60 }, .{ 138.6, 56 }, .{ 140, 70 }, .{ 14, 74 } }, &boards, .{ .lin = .{ 14, 0, 0.22, 140, 0, 0.42 } });
    p.line(15.6, 60, 138.6, 56, 1.4, &frame_wood, .{ .flat = 0.6 });
    p.line(22, 14, 14, 74, 1.0, &line_dark, .{ .flat = 0.5 });
    p.line(132, 8, 140, 70, 1.0, &line_dark, .{ .flat = 0.5 });
    p.line(22, 14, 132, 8, 1.0, &line_dark, .{ .flat = 0.5 });

    // -- the floor: green, then every other square in cream --
    var floor_a = k.smooth(green);
    floor_a.tag = 2;
    floor_a.grain = 0;
    var floor_b = k.smooth(cream);
    floor_b.tag = 2;
    floor_b.grain = 0;
    p.poly(&.{ .{ 14, 74 }, .{ 140, 70 }, .{ 160, 84 }, .{ 160, 100 }, .{ 0, 100 }, .{ 0, 88 } }, &floor_a, .{ .lin = .{ 0, 70, 0.2, 0, 100, 0.48 } });
    var y: i32 = 68;
    while (y < H) : (y += 1) {
        var x: i32 = 0;
        while (x < W) : (x += 1) {
            if (p.tagAt(x, y) != 2) continue;
            const fx = @as(f32, @floatFromInt(x)) + 0.5;
            const from_horizon = @as(f32, @floatFromInt(y)) + 0.5 - 56 - (fx - 80) * 0.03;
            const u = (fx - 70) / from_horizon * 5.0 + 100;
            const v = 176.0 / from_horizon;
            if (@mod(@as(i32, @intFromFloat(@floor(u))) + @as(i32, @intFromFloat(@floor(v))), 2) == 0) continue;
            p.cell(x, y, &floor_b, 0.22 + 0.012 * @as(f32, @floatFromInt(y - 68)));
        }
    }
    p.line(14, 74, 140, 70, 1.0, &line_dark, .{ .flat = 0.5 });
    // A rug, with stars round its edge.
    const rug = k.smooth(red);
    p.ellipse(74, 89.5, 31, 6.8, &line_dark, .{ .flat = 0.5 });
    p.ellipse(74, 89.5, 30, 6.2, &rug, .{ .rad = .{ 74, 89.5, 30, 0.8, 0.35 } });
    const rug_star = try p.add(.{ .name = "rug star", .shape = star, .size = 1.25, .core = 0.5, .power = 1.4, .glow = 0.1, .body = 1 });
    var a: f32 = 0;
    while (a < std.math.tau - 0.01) : (a += std.math.tau / 22.0) {
        p.put(@intFromFloat(74 + 25.5 * @cos(a)), @intFromFloat(89.5 + 4.4 * @sin(a)), brass.at(3), rug_star);
    }

    // -- the round window, and the night in it --
    p.ellipse(92, 34, 16.6, 16.6, &line_dark, .{ .flat = 0.5 });
    p.ellipse(92, 34, 15.6, 15.6, &frame_wood, .{ .rad = .{ 98, 28, 24, 0.85, 0.3 } });
    p.ellipse(92, 34, 12.6, 12.6, &line_dark, .{ .flat = 0.5 });
    const outside = k.strokes(night);
    p.ellipse(92, 34, 11.8, 11.8, &outside, .{ .lin = .{ 0, 22, 0.1, 0, 46, 0.95 } });
    const moon_dot = try p.add(.{ .name = "moon", .shape = disc, .size = 1.1, .core = 0.5, .power = 1.5, .glow = 0.3, .body = 1 });
    const moon_mat: Mat = .{ .ramp = moon, .set = .one(moon_dot), .lit = 0, .dither = .noise };
    p.ellipse(97.5, 28.5, 4.2, 4.2, &moon_mat, .{ .rad = .{ 96, 27, 6, 1.0, 0.45 } });
    for ([_][2]i32{ .{ 85, 27 }, .{ 88, 41 }, .{ 99, 40 }, .{ 84, 35 }, .{ 91, 25 } }) |s| p.put(s[0], s[1], moon.at(2), k.twinkle);
    p.line(92, 22, 92, 46, 1.2, &frame_wood, .{ .flat = 0.5 });
    p.line(80, 34.6, 104, 33.4, 1.2, &frame_wood, .{ .flat = 0.5 });
    // The light it lets fall: one tall splat of nothing but light, leaning.
    const moonbeam = try p.add(.{ .name = "moonbeam", .shape = disc, .size = 11, .stretch = 2.6, .rotation = 24, .core = 0, .power = 2.2, .glow = 0.1, .body = 0 });
    p.spark(81, 64, moon.at(1), moonbeam);

    // -- shelves of books --
    const book_red = k.smooth(red);
    const book_teal = k.smooth(teal);
    const book_brass = k.smooth(brass);
    const book_green = k.smooth(green);
    const book_cream = k.smooth(cream);
    for ([_]i32{ 30, 44 }) |shelf| {
        p.rect(56, shelf, 79, shelf + 1, &frame_wood, .{ .flat = 0.6 });
        p.rect(56, shelf + 1, 79, shelf + 2, &line_dark, .{ .flat = 0.5 });
        var bx: i32 = 57;
        while (bx < 78) : (bx += 1) {
            if (hash(bx, shelf, 40) < 0.14) continue;
            const tall: i32 = 5 + @as(i32, @intFromFloat(hash(bx, shelf, 41) * 4));
            const cover = switch (@as(u32, @intFromFloat(hash(bx, shelf, 42) * 5))) {
                0 => &book_red,
                1 => &book_teal,
                2 => &book_brass,
                3 => &book_green,
                else => &book_cream,
            };
            p.rect(bx, shelf - tall, bx + 1, shelf, cover, .{ .lin = .{ 0, @floatFromInt(shelf - tall), 0.8, 0, @floatFromInt(shelf), 0.35 } });
        }
    }

    // -- gears on the wall: each is one splat --
    var teeth: [40]Point = undefined;
    for (&teeth, 0..) |*pt, i| {
        const angle = @as(f32, @floatFromInt(i)) * std.math.tau / 40.0;
        const r: f32 = if (i % 4 < 2) 1.0 else 0.76;
        pt.* = .{ .x = r * @cos(angle), .y = r * @sin(angle) };
    }
    const gear_shape = try p.shape("gear", &teeth, 0);
    for ([_][4]f32{ .{ 118, 25, 6.5, 0 }, .{ 128.5, 33.5, 4.2, 9 }, .{ 112, 38, 3.4, 4 }, .{ 131, 62.5, 1.9, 0 }, .{ 135, 64.5, 1.4, 12 } }, 0..) |g, n| {
        const gear = try p.add(.{ .name = "gear", .shape = gear_shape, .size = g[2], .rotation = g[3], .core = 0.86, .power = 1.3, .hole = 0.3, .glow = 0.04, .body = 1 });
        if (n < 3) p.hole(g[0], g[1], g[2] * 0.96, g[2] * 0.96);
        p.put(@intFromFloat(g[0]), @intFromFloat(g[1]), brass.at(2 + n % 2), gear);
    }

    // -- the clock, leaning --
    const case_wood = k.planks(wood);
    const body = [_][2]f32{ .{ 31, 24 }, .{ 48, 20 }, .{ 51, 78 }, .{ 32, 80 } };
    p.poly(&body, &case_wood, .{ .lin = .{ 31, 0, 0.3, 51, 0, 0.7 } });
    p.stroke(&body, &line_dark, 0.5);
    const bonnet = [_][2]f32{ .{ 28, 25 }, .{ 51, 19.5 }, .{ 49, 13 }, .{ 39, 8 }, .{ 30, 16 } };
    p.poly(&bonnet, &frame_wood, .{ .lin = .{ 28, 0, 0.35, 51, 0, 0.75 } });
    p.stroke(&bonnet, &line_dark, 0.5);
    const foot = [_][2]f32{ .{ 29, 78.5 }, .{ 53, 75.5 }, .{ 55, 85 }, .{ 27, 88 } };
    p.poly(&foot, &frame_wood, .{ .lin = .{ 27, 0, 0.3, 55, 0, 0.65 } });
    p.stroke(&foot, &line_dark, 0.5);
    p.ellipse(39.5, 31, 7.4, 7.4, &line_dark, .{ .flat = 0.5 });
    p.ellipse(39.5, 31, 6.8, 6.8, &gilt, .{ .rad = .{ 42, 28, 9, 0.9, 0.4 } });
    const face = k.smooth(cream);
    p.ellipse(39.5, 31, 5.4, 5.4, &face, .{ .rad = .{ 41, 29, 7, 1.0, 0.6 } });
    p.line(39.5, 31.5, 39.5, 27, 1.0, &line_dark, .{ .flat = 0.5 });
    p.line(39.5, 31.5, 43, 33, 1.0, &line_dark, .{ .flat = 0.5 });
    for ([_][2]i32{ .{ 44, 31 }, .{ 34, 31 }, .{ 39, 35 } }) |mark| p.put(mark[0], mark[1], dark.at(2), k.pix);
    const well = [_][2]f32{ .{ 36, 43 }, .{ 46, 41.5 }, .{ 47.5, 70 }, .{ 37, 71.5 } };
    p.poly(&well, &line_dark, .{ .flat = 0.9 });
    p.line(41, 43, 43.5, 62, 1.0, &gilt, .{ .flat = 0.55 });
    const bob: Mat = .{ .ramp = tick, .set = .one(k.pane), .lit = 0, .dither = .none };
    p.ellipse(43.8, 64, 2.6, 2.6, &bob, .{ .flat = 0 });
    p.put(41, 41, brass.at(4), k.pix);

    // -- the door, in the right-hand wall, with a light on behind it --
    const jamb = [_][2]f32{ .{ 142, 24 }, .{ 159, 15 }, .{ 159, 83 }, .{ 143.5, 70.5 } };
    p.poly(&jamb, &frame_wood, .{ .lin = .{ 142, 0, 0.3, 159, 0, 0.6 } });
    p.stroke(&jamb, &line_dark, 0.5);
    const door = [_][2]f32{ .{ 144, 25 }, .{ 157, 18 }, .{ 157, 81 }, .{ 145.5, 70.5 } };
    const door_boards = k.planks(green);
    p.poly(&door, &door_boards, .{ .lin = .{ 144, 0, 0.3, 158, 0, 0.55 } });
    p.stroke(&door, &line_dark, 0.5);
    p.put(147, 49, brass.at(3), k.pane);
    const crack = k.tubes(warm);
    p.line(146.5, 72, 157, 82, 1.0, &crack, .{ .flat = 0.8 });

    // -- the bench, and what is being made on it --
    p.rect(103, 74, 106, 93, &frame_wood, .{ .flat = 0.22 });
    p.rect(151, 69, 154, 91, &frame_wood, .{ .flat = 0.22 });
    p.poly(&.{ .{ 100, 70 }, .{ 158, 65 }, .{ 158, 69.5 }, .{ 100.5, 74.5 } }, &frame_wood, .{ .flat = 0.3 });
    const top = [_][2]f32{ .{ 102, 62 }, .{ 150, 58 }, .{ 158, 65 }, .{ 100, 70 } };
    p.poly(&top, &frame_wood, .{ .rad = .{ 128, 62, 30, 0.9, 0.4 } });
    p.stroke(&top, &line_dark, 0.5);
    p.ellipse(141, 60.5, 3.2, 1.3, &gilt, .{ .flat = 0.5 });
    var arm = k.smooth(brass);
    arm.lit = 0;
    p.line(141, 60, 137, 48, 1.5, &arm, .{ .flat = 0.45 });
    p.line(137, 48, 130, 45, 1.5, &arm, .{ .flat = 0.55 });
    const shade = [_][2]f32{ .{ 124, 43.5 }, .{ 131, 42 }, .{ 135, 49.5 }, .{ 120, 51.5 } };
    p.poly(&shade, &arm, .{ .lin = .{ 0, 42, 0.25, 0, 52, 0.75 } });
    p.stroke(&shade, &line_dark, 0.5);
    p.spark(127, 53, warm.at(4), k.halo);
    p.spark(127, 52, warm.at(4), k.glare);
    const brew: Mat = .{ .ramp = fizz, .set = .one(k.pane), .lit = 0, .dither = .noise };
    const glass = k.panes(cyan);
    p.rect(110, 53, 112, 58, &glass, .{ .flat = 0.35 });
    p.ellipse(110.5, 60.5, 3.6, 3.3, &line_dark, .{ .flat = 0.5 });
    p.ellipse(110.5, 60.5, 3.0, 2.8, &brew, .{ .rad = .{ 110.5, 61.5, 4, 0.0, 1.0 } });
    p.spark(110, 57, potion.at(2), k.glow_small);
    const bubble = try p.add(.{ .name = "bubble", .shape = disc, .size = 0.9, .core = 0.8, .power = 1.4, .hole = 0.55, .glow = 0.9, .body = 0.5 });
    p.put(111, 50, fizz.first, bubble);
    p.put(113, 46, fizz.first + 1, bubble);
    p.put(110, 43, fizz.first + 2, bubble);
    const rose = k.panes(pink);
    p.ellipse(119.5, 63, 2.6, 2.3, &rose, .{ .rad = .{ 119.5, 63.5, 3, 0.9, 0.4 } });
    p.rect(119, 58, 120, 61, &glass, .{ .flat = 0.35 });
    p.rect(146, 51, 148, 60, &glass, .{ .lin = .{ 0, 51, 0.3, 0, 60, 0.95 } });

    // -- on the left wall: a picture nobody has straightened, and a sconce --
    const picture = [_][2]f32{ .{ 3, 28 }, .{ 15, 34 }, .{ 15, 55 }, .{ 3, 53 } };
    p.poly(&picture, &gilt, .{ .lin = .{ 3, 0, 0.75, 15, 0, 0.35 } });
    p.stroke(&picture, &line_dark, 0.5);
    p.poly(&.{ .{ 5, 31.5 }, .{ 13, 35.5 }, .{ 13, 52 }, .{ 5, 50.5 } }, &line_dark, .{ .flat = 0.9 });
    const keepsake = try p.add(.{ .name = "keepsake", .shape = heart, .size = 3.4, .core = 0.6, .power = 1.4, .glow = 0.25, .body = 1 });
    p.put(9, 41, pink.at(2), keepsake);
    p.rect(8, 64, 10, 68, &gilt, .{ .flat = 0.5 });
    p.spark(9, 62, warm.at(4), k.glow_small);
    p.put(9, 63, warm.at(4), k.pane);

    // -- the lantern on its chain, a stool, and who lives in the skirting --
    p.rect(70, 0, 71, 13, &line_dark, .{ .flat = 0.5 });
    const lantern = [_][2]f32{ .{ 67, 13 }, .{ 74, 13 }, .{ 75.5, 20 }, .{ 65.5, 20 } };
    const lamp_glass = k.panes(warm);
    p.poly(&lantern, &lamp_glass, .{ .rad = .{ 70.5, 17, 6, 1.0, 0.5 } });
    p.stroke(&lantern, &line_dark, 0.5);
    p.spark(70, 16, warm.at(4), k.halo);
    p.spark(70, 17, warm.at(4), k.glare);
    p.line(55, 80, 54, 88, 1.0, &frame_wood, .{ .flat = 0.3 });
    p.line(61, 80, 62.5, 88, 1.0, &frame_wood, .{ .flat = 0.3 });
    p.line(58, 80, 58, 87, 1.0, &frame_wood, .{ .flat = 0.25 });
    p.ellipse(58, 79, 4.6, 1.6, &frame_wood, .{ .flat = 0.6 });
    p.ellipse(24.5, 70.6, 2.2, 2.8, &line_dark, .{ .flat = 0.9 });
    p.put(24, 70, warm.at(4), k.pix);
    p.put(25, 70, warm.at(4), k.pix);
    return doc;
}

/// One house of the harbour: a wall, a roof in scallops, windows with someone home.
fn house(p: *Painter, x0: i32, y0: i32, w: i32, h: i32, roof_h: f32, wall: *const Mat, roof: *const Mat, edge: *const Mat, lit: *const Mat, seed: u32) void {
    const fx: f32 = @floatFromInt(x0);
    const fy: f32 = @floatFromInt(y0);
    const fw: f32 = @floatFromInt(w);
    p.rect(x0, y0, x0 + w, y0 + h, wall, .{ .lin = .{ fx, 0, 0.3, fx + fw, 0, 0.8 } });
    const slope = [_][2]f32{ .{ fx - 1.5, fy + 0.5 }, .{ fx + 2, fy - roof_h }, .{ fx + fw - 2, fy - roof_h }, .{ fx + fw + 1.5, fy + 0.5 } };
    p.poly(&slope, roof, .{ .lin = .{ fx, 0, 0.25, fx + fw, 0, 0.9 } });
    p.line(fx - 1.5, fy + 0.5, fx + fw + 1.5, fy + 0.5, 1.0, edge, .{ .flat = 0.5 });
    var wy = y0 + 3;
    while (wy + 4 <= y0 + h - 4) : (wy += 7) {
        var wx = x0 + 2;
        while (wx + 3 <= x0 + w - 1) : (wx += 6) {
            p.rect(wx - 1, wy - 1, wx + 4, wy + 5, edge, .{ .flat = 0.5 });
            if (hash(wx, wy, seed) < 0.72) p.rect(wx, wy, wx + 3, wy + 4, lit, .{ .lin = .{ 0, @floatFromInt(wy), 0.95, 0, @floatFromInt(wy + 4), 0.5 } });
        }
    }
    const mid = x0 + @divFloor(w, 2);
    p.rect(mid - 2, y0 + h - 7, mid + 2, y0 + h, edge, .{ .flat = 0.9 });
}

/// A harbour as the lamps come on. Roofs in scallops, a quay in blocks, grass in blades, the
/// crowns of the trees in leaves turned every way, the sea in flat dashes; the lighthouse's beam
/// is a single wedge of light sixteen cells long.
fn lanternHarbour(gpa: std.mem.Allocator) !Document {
    var doc = try newScene(gpa, "#08060f");
    errdefer doc.deinit();
    doc.bloom = 0.6;
    var p = Painter.init(&doc);
    const k = try Kit.init(&p, false);

    const dusk = try p.ramp(&.{ "#12122e", "#241a4e", "#46246a", "#7a2d6e", "#b8405e", "#e8704a", "#ffb050", "#ffe090" });
    const cloud = try p.ramp(&.{ "#2a1c50", "#5a2a68", "#a03c66", "#e06a50", "#ffb060" });
    const sunr = try p.ramp(&.{ "#ffb050", "#ffe090", "#fffbe0" });
    const isle = try p.ramp(&.{ "#2a1c50", "#46246a", "#7a3a78" });
    const sea = try p.ramp(&.{ "#0c1030", "#1a2458", "#34387c", "#6a4a90", "#c06a80", "#f8a868", "#ffe0a0" });
    const turf = try p.ramp(&.{ "#0e1a22", "#16302c", "#285038", "#4a7a40", "#8aa848", "#d8c860" });
    const leaf = try p.ramp(&.{ "#0a1620", "#122c28", "#1e4a30", "#3a7038", "#7a9a40", "#d0b850" });
    const quay = try p.ramp(&.{ "#1a1424", "#30243a", "#544058", "#86687a", "#c09a90", "#f0d0a8" });
    const plaster = try p.ramp(&.{ "#2a1a30", "#4c2c44", "#80485a", "#c0786a", "#f0b080", "#ffe0b0" });
    const plaster_blue = try p.ramp(&.{ "#161a34", "#262e58", "#444c84", "#7a78a8", "#c0a0b0", "#f8d0b0" });
    const tile_red = try p.ramp(&.{ "#200c14", "#44141c", "#7a2420", "#b84428", "#e87838", "#ffb860" });
    const wood = try p.ramp(&.{ "#1c0e10", "#3c1c14", "#6a341a", "#a05a28", "#d89048", "#ffd088" });
    const warm = try p.ramp(&.{ "#3a160c", "#8a3812", "#d87424", "#ffbc4c", "#fff0a4" });
    const white = try p.ramp(&.{ "#4a4468", "#8a80a0", "#d0c0c8", "#fff4e4" });
    const red = try p.ramp(&.{ "#3a0c18", "#7a1820", "#c03028", "#ff6840" });
    const dark = try p.ramp(&.{ "#07050c", "#0e0a16", "#181222" });
    const glitter = try p.ramp(&.{ "#fff0b0", "#ffc860", "#f8a868", "#c06a80" });
    try doc.cycles.append(gpa, .{ .from = glitter.first, .to = glitter.first + glitter.len - 1, .ms = 180, .mode = .forward, .smooth = true });
    const sweep = try p.ramp(&.{ "#fff4c0", "#ffd880", "#a07040", "#503828" });
    try doc.cycles.append(gpa, .{ .from = sweep.first, .to = sweep.first + sweep.len - 1, .ms = 700, .mode = .pingpong, .smooth = true });

    const line_dark = k.flat(dark);
    const timber = k.smooth(wood);
    const lit = k.panes(warm);

    // -- the sky, its clouds lit from below, the sun going --
    var sky = k.strokes(dusk);
    sky.tag = 1;
    p.rect(0, 0, W, 60, &sky, .{ .lin = .{ 0, 0, 0.03, 0, 60, 0.97 } });
    const cloud_m: Mat = .{ .ramp = cloud, .set = .one(k.soft), .lit = 0, .cloud = 0.25, .cloud_scale = 4, .dither = .noise, .tag = 1 };
    for ([_][4]f32{ .{ 30, 13, 16, 3.2 }, .{ 46, 17, 10, 2.2 }, .{ 96, 9, 18, 3.0 }, .{ 132, 19, 14, 2.6 }, .{ 74, 29, 13, 2.0 }, .{ 146, 35, 11, 1.8 }, .{ 104, 40, 9, 1.4 } }) |c| {
        p.blob(c[0], c[1], c[2], c[3], 0.35, &cloud_m, .{ .lin = .{ 0, c[1] - c[3], 0.08, 0, c[1] + c[3], 1.0 } });
    }
    for ([_][2]i32{ .{ 40, 4 }, .{ 62, 7 }, .{ 84, 3 }, .{ 150, 5 }, .{ 24, 8 }, .{ 118, 4 } }) |s| p.put(s[0], s[1], white.at(3), k.twinkle);
    const sun_dot = try p.add(.{ .name = "sun", .shape = disc, .size = 1.2, .core = 0.5, .power = 1.5, .glow = 0.4, .body = 1 });
    const sun_m: Mat = .{ .ramp = sunr, .set = .one(sun_dot), .lit = 0, .dither = .noise, .tag = 1 };
    p.ellipse(118, 57, 6.8, 6.8, &sun_m, .{ .rad = .{ 118, 57, 6.8, 1.0, 0.6 } });
    p.spark(118, 56, sunr.at(2), k.halo);
    var isle_m = k.smooth(isle);
    isle_m.lit = 0;
    p.poly(&.{ .{ 126, 60 }, .{ 134, 55 }, .{ 144, 52.5 }, .{ 152, 55.5 }, .{ 160, 53 }, .{ 160, 60 } }, &isle_m, .{ .lin = .{ 126, 0, 0.8, 160, 0, 0.2 } });
    for ([_][2]i32{ .{ 140, 57 }, .{ 147, 56 }, .{ 155, 58 } }) |w| p.put(w[0], w[1], warm.at(3), k.pix);
    for ([_][2]i32{ .{ 60, 22 }, .{ 84, 36 }, .{ 140, 12 } }) |g| {
        p.put(g[0] - 1, g[1], white.at(3), k.pix);
        p.put(g[0] + 1, g[1], white.at(3), k.pix);
        p.put(g[0], g[1] + 1, white.at(2), k.pix);
    }

    // -- the sea, and the sun's road across it --
    p.light(118, 62, 46, 0.35);
    var sea_m = k.water(sea);
    sea_m.tag = 1;
    p.rect(0, 60, W, H, &sea_m, .{ .lin = .{ 0, 60, 0.7, 0, H, 0.06 } });
    p.light_count = 0;
    var gy: i32 = 60;
    while (gy < H) : (gy += 1) {
        const half = 2.0 + @as(f32, @floatFromInt(gy - 60)) * 0.3;
        var gx: i32 = 100;
        while (gx < 137) : (gx += 1) {
            if (@abs(@as(f32, @floatFromInt(gx)) + 0.5 - 118) < half and @mod(gx + gy * 3, 4) < 2) {
                p.put(gx, gy, glitter.first + @as(u8, @intCast(@mod(@divFloor(gx, 2) + gy, 4))), k.dash);
            }
        }
    }

    p.light(22, 70, 16, 0.45);
    p.light(62, 70, 16, 0.45);
    p.light(102, 72, 16, 0.45);

    // -- the hill, and the light at the top of it --
    const grass = k.grass(turf);
    p.poly(&.{ .{ 0, 30 }, .{ 14, 26 }, .{ 34, 30 }, .{ 52, 42 }, .{ 64, 54 }, .{ 76, 63 }, .{ 76, 65 }, .{ 0, 65 } }, &grass, .{ .lin = .{ 0, 0, 0.2, 76, 0, 0.72 } });
    const white_m = k.smooth(white);
    const red_m = k.smooth(red);
    var ly: i32 = 9;
    while (ly < 31) : (ly += 1) {
        const half = 2.6 + @as(f32, @floatFromInt(ly - 9)) * 0.1;
        const band = if (@mod(@divFloor(ly - 9, 4), 2) == 0) &white_m else &red_m;
        p.rect(@intFromFloat(@round(14.5 - half)), ly, @intFromFloat(@round(14.5 + half)), ly + 1, band, .{ .lin = .{ 11, 0, 0.3, 18, 0, 0.98 } });
    }
    p.rect(10, 7, 19, 9, &line_dark, .{ .flat = 0.5 });
    p.rect(12, 3, 17, 7, &lit, .{ .flat = 0.92 });
    p.poly(&.{ .{ 11, 3.5 }, .{ 18, 3.5 }, .{ 14.5, 0 } }, &red_m, .{ .flat = 0.4 });
    const wedge = try p.shape("wedge", &.{ .{ .x = -1, .y = 0 }, .{ .x = 1, .y = -1 }, .{ .x = 1, .y = 1 } }, 0);
    const beam = try p.add(.{ .name = "beam", .shape = wedge, .size = 16, .stretch = 0.2, .rotation = -7, .core = 0, .power = 1.0, .glow = 0.45, .body = 0 });
    p.spark(31, 3, sweep.first, beam);
    p.spark(14, 4, warm.at(4), k.halo);
    p.spark(15, 5, warm.at(4), k.glare);

    // -- the houses, back to front, and the trees among them --
    const shingled = k.shingles(tile_red);
    const wall_brick = k.bricks(plaster_blue);
    const wall_plain = k.smooth(plaster);
    const wall_stone = k.blocks(plaster);
    const crown = k.leaves(leaf);
    const smoke: Mat = .{ .ramp = white, .set = .one(k.soft), .lit = 0, .cloud = 0.4, .cloud_scale = 3, .dither = .noise };
    house(&p, 24, 31, 17, 16, 7, &wall_brick, &shingled, &line_dark, &lit, 1);
    p.rect(36, 19, 39, 25, &wall_brick, .{ .flat = 0.5 });
    p.blob(39, 14, 2.6, 3.6, 0.5, &smoke, .{ .lin = .{ 0, 10, 0.15, 0, 18, 0.5 } });
    p.line(45.5, 40, 45.5, 52, 1.6, &timber, .{ .flat = 0.2 });
    p.blob(45.5, 36, 6.5, 6.2, 0.3, &crown, .{ .rad = .{ 48.5, 33, 9, 0.95, 0.25 } });
    house(&p, 3, 44, 18, 21, 8, &wall_plain, &shingled, &line_dark, &lit, 2);
    house(&p, 47, 51, 15, 14, 6, &wall_stone, &shingled, &line_dark, &lit, 3);
    p.line(69, 54, 69, 63, 1.4, &timber, .{ .flat = 0.2 });
    p.blob(69, 51, 5.2, 4.8, 0.3, &crown, .{ .rad = .{ 71.5, 48.5, 7, 0.95, 0.25 } });
    p.blob(26, 62.5, 4.5, 2.4, 0.3, &crown, .{ .flat = 0.4 });
    p.blob(40, 63, 4.2, 2.2, 0.3, &crown, .{ .flat = 0.45 });

    // -- the quay, and the lamps along it --
    const quay_wall = k.blocks(quay);
    const cap = k.smooth(quay);
    p.rect(0, 65, 80, 75, &quay_wall, .{ .lin = .{ 0, 0, 0.28, 80, 0, 0.72 } });
    p.rect(0, 64, 81, 65, &cap, .{ .lin = .{ 0, 0, 0.5, 80, 0, 0.9 } });
    var qx: i32 = 6;
    while (qx < 80) : (qx += 12) {
        p.rect(qx, 58, qx + 1, 64, &line_dark, .{ .flat = 0.5 });
        p.put(qx, 57, warm.at(4), k.pane);
        p.spark(qx, 56, warm.at(3), k.glow_small);
    }

    // -- a boat coming in, another far out --
    p.rect(103, 44, 104, 67, &line_dark, .{ .flat = 0.5 });
    p.poly(&.{ .{ 104.5, 46 }, .{ 104.5, 64.5 }, .{ 116, 64.5 } }, &white_m, .{ .lin = .{ 104, 0, 0.6, 116, 0, 1.0 } });
    p.poly(&.{ .{ 102.5, 49 }, .{ 102.5, 64.5 }, .{ 94, 64.5 } }, &white_m, .{ .lin = .{ 94, 0, 0.2, 103, 0, 0.5 } });
    const hull = k.smooth(red);
    p.poly(&.{ .{ 91, 66 }, .{ 116, 66 }, .{ 112.5, 70.5 }, .{ 94.5, 70.5 } }, &hull, .{ .lin = .{ 91, 0, 0.25, 116, 0, 0.85 } });
    p.rect(91, 65, 117, 66, &timber, .{ .flat = 0.7 });
    p.put(103, 43, red.at(3), k.pane);
    p.spark(92, 64, warm.at(4), k.glow_small);
    p.poly(&.{ .{ 143, 61 }, .{ 151, 61 }, .{ 150, 63 }, .{ 144, 63 } }, &line_dark, .{ .flat = 0.9 });
    p.poly(&.{ .{ 147, 54 }, .{ 147, 60.5 }, .{ 151, 60.5 } }, &line_dark, .{ .flat = 0.9 });

    // -- all of it again in the water --
    p.reflect(0, 84, 75, H, 1.6, k.dash, 1);
    p.reflect(88, 120, 71, 92, 1.5, k.dash, 1);
    p.reflect(124, W, 60, 70, 1.2, k.dash, 1);

    // -- the pier in front: boards, posts, lamps, and someone with time --
    const deck = k.blocks(wood);
    for ([_]i32{ 6, 26, 46, 66, 86, 104 }) |px| p.rect(px, 88, px + 2, H, &timber, .{ .lin = .{ 0, 88, 0.3, 0, H, 0.08 } });
    p.rect(0, 84, 108, 88, &deck, .{ .lin = .{ 0, 0, 0.3, 108, 0, 0.75 } });
    p.rect(0, 84, 108, 85, &timber, .{ .lin = .{ 0, 0, 0.5, 108, 0, 0.95 } });
    for ([_]i32{ 20, 60, 100 }) |px| {
        p.rect(px, 67, px + 1, 84, &line_dark, .{ .flat = 0.5 });
        p.rect(px, 67, px + 4, 68, &line_dark, .{ .flat = 0.5 });
        p.rect(px + 2, 68, px + 4, 71, &lit, .{ .flat = 0.95 });
        p.spark(px + 2, 71, warm.at(4), k.halo);
        p.spark(px + 3, 72, warm.at(4), k.glare);
    }
    for ([_]f32{ 40, 80 }) |mid| {
        var rx: f32 = mid - 19;
        while (rx < mid + 19) : (rx += 1) {
            const u = (rx - mid) / 19;
            p.cell(@intFromFloat(rx), @intFromFloat(77 + 3.2 * (1 - u * u)), &line_dark, 0.5);
        }
    }
    p.rect(86, 78, 91, 84, &timber, .{ .lin = .{ 86, 0, 0.3, 91, 0, 0.85 } });
    p.rect(86, 79, 91, 80, &line_dark, .{ .flat = 0.5 });
    p.rect(86, 82, 91, 83, &line_dark, .{ .flat = 0.5 });
    const crate = k.planks(wood);
    p.rect(92, 79, 98, 84, &crate, .{ .lin = .{ 92, 0, 0.4, 98, 0, 0.8 } });
    p.rect(104, 79, 106, 84, &line_dark, .{ .flat = 0.9 });
    p.ellipse(105, 77.6, 1.4, 1.4, &line_dark, .{ .flat = 0.9 });
    p.rect(103, 76, 108, 77, &line_dark, .{ .flat = 0.9 });
    p.rect(106, 84, 109, 85, &line_dark, .{ .flat = 0.9 });
    p.rect(108, 85, 109, 88, &line_dark, .{ .flat = 0.9 });
    p.line(106, 80, 123, 70, 0.9, &line_dark, .{ .flat = 0.9 });
    p.rect(123, 70, 124, 84, &white_m, .{ .flat = 0.3 });
    p.put(123, 84, red.at(3), k.pane);
    p.poly(&.{ .{ 58, 90 }, .{ 77, 90 }, .{ 75, 93.5 }, .{ 60, 93.5 } }, &hull, .{ .lin = .{ 58, 0, 0.3, 77, 0, 0.8 } });
    p.rect(60, 90, 75, 91, &line_dark, .{ .flat = 0.5 });
    return doc;
}

/// What a scene's own executable does (`tools/scenes/*.zig`): make the document, write it.
pub fn emit(init: std.process.Init, name: []const u8, make: *const fn (std.mem.Allocator) anyerror!Document) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "samples/backdrops";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    var doc = try make(gpa);
    defer doc.deinit();
    const bytes = try glow.save(&doc, gpa);
    defer gpa.free(bytes);
    const path = try std.fmt.allocPrint(gpa, "{s}/{s}.glow", .{ dir, name });
    defer gpa.free(path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
    std.debug.print("wrote {s} ({d} colours, {d} splats)\n", .{ path, doc.palette.items.len, doc.splats.items.len });
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "samples/backdrops";
    try std.Io.Dir.cwd().createDirPath(io, dir);

    const Scene = struct { name: []const u8, make: *const fn (std.mem.Allocator) anyerror!Document };
    const scenes = [_]Scene{
        .{ .name = "neon-street", .make = neonStreet },
        .{ .name = "clockmaker", .make = clockmaker },
        .{ .name = "lantern-harbour", .make = lanternHarbour },
    };
    for (scenes) |s| {
        var doc = try s.make(gpa);
        defer doc.deinit();
        const bytes = try glow.save(&doc, gpa);
        defer gpa.free(bytes);
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}.glow", .{ dir, s.name });
        defer gpa.free(path);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
        std.debug.print("wrote {s} ({d} colours, {d} splats)\n", .{ path, doc.palette.items.len, doc.splats.items.len });
    }
}
