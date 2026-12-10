//! `samples/backdrops/greenhouse.glow`: the greenhouse of a botanist with odd tastes, late in the
//! afternoon. Nothing in it stands straight. The sun comes in low through the glass wall at the
//! back and lays the grid of its panes across the floor.

const std = @import("std");
const glow = @import("glow");
const bd = @import("backdrops");
const Painter = bd.Painter;
const Mat = bd.Mat;
const Ramp = bd.Ramp;
const Set = bd.Set;
const Tone = bd.Tone;
const Shape = bd.Shape;

const N = 256;
/// Where the lines of the floor meet, and how hard they run to it.
const vp = [2]f32{ 127.4, 102 };
const focal: f32 = 160;

fn fl(i: i32) f32 {
    return @as(f32, @floatFromInt(i)) + 0.5;
}

fn it(f: f32) i32 {
    return @intFromFloat(@floor(f));
}

// ---- the back wall: a leaning sheet of glass with an arched top ---------------------------------

const Wall = struct { u: f32, v: f32, in: bool };

/// A cell of the screen in the wall's own frame: `u` 0..160 across, `v` 17 (top) to 164 (floor).
/// The wall's top edge runs up to the right and its foot runs down to the right.
fn wallAt(x: f32, y: f32) Wall {
    const dx = x - 128;
    const v = (y + 0.07272 * dx) / (1 + 0.000748 * dx);
    const k = (v - 17) / 147;
    const xl = 46 + 6 * k;
    const xr = 212 - 6 * k;
    const u = (x - xl) / (xr - xl) * 160;
    return .{ .u = u, .v = v, .in = v >= 17 and v <= 166.5 and u >= 0 and u <= 160 };
}

const sill_v: f32 = 138;
const spring_v: f32 = 72;

const Glass = enum { out, frame, bar, pane };

fn glassAt(u: f32, v: f32, half: f32) Glass {
    if (v > sill_v) return .out;
    const du = u - 80;
    const dv = spring_v - v;
    if (v >= spring_v) {
        if (u < 18 or u > 142) return if (u >= 13.5 and u <= 146.5) .frame else .out;
        if (@abs(v - spring_v) < half * 1.5) return .bar;
        if (@abs(v - 94.7) < half or @abs(v - 117.3) < half) return .bar;
        const c = (u - 18) / 15.5;
        if (@abs(c - @round(c)) * 15.5 < half) return .bar;
        return .pane;
    }
    const rn = @sqrt((du / 62) * (du / 62) + (dv / 46) * (dv / 46));
    if (rn > 1) return if (rn <= 1.075) .frame else .out;
    if (rn > 1 - half / 54) return .bar;
    if (@abs(rn - 0.38) * 54 < half) return .bar;
    if (rn > 0.38) {
        const rr = @sqrt(du * du + dv * dv);
        const a = std.math.atan2(dv, du);
        var k: f32 = 1;
        while (k < 6) : (k += 1) {
            const d = a - k * std.math.pi / 6.0;
            if (@abs(d) < 0.5 and rr * @abs(@sin(d)) < half) return .bar;
        }
    }
    return .pane;
}

/// Whether the low sun, coming through the glass from behind and from the right, reaches this
/// cell of the floor.
fn sunOnFloor(x: f32, y: f32) bool {
    const dy = y - vp[1];
    if (dy <= 1) return false;
    const xw = (x - vp[0]) / dy;
    const zw = focal / dy;
    const d = 2.58 - zw;
    if (d <= 0) return false;
    const h = d * 1.25;
    const xwin = xw + d * 0.55;
    return glassAt((xwin + 1.24) / 2.48 * 160, 164 - h * 62, 1.1) == .pane;
}

fn floorTop(x: f32) f32 {
    if (x < 52) return 160 + (52 - x) * 40.0 / 52.0;
    if (x > 206) return 168 + (x - 206) * 42.0 / 50.0;
    return 160 + (x - 52) * 8.0 / 154.0;
}

// ---- shapes the painter does not have -----------------------------------------------------------

/// A bent stroke that may taper: the points of a polyline and the width at each end.
const Curve = struct {
    pts: []const [2]f32,
    w0: f32,
    w1: f32,
    /// Extra width in the middle of its length: a blade.
    belly: f32 = 0,

    fn has(c: Curve, fx: f32, fy: f32) bool {
        const n: f32 = @floatFromInt(c.pts.len - 1);
        for (0..c.pts.len - 1) |i| {
            const a = c.pts[i];
            const b = c.pts[i + 1];
            const dx = b[0] - a[0];
            const dy = b[1] - a[1];
            const len2 = dx * dx + dy * dy;
            const k = if (len2 == 0) 0 else std.math.clamp(((fx - a[0]) * dx + (fy - a[1]) * dy) / len2, 0, 1);
            const px = a[0] + dx * k - fx;
            const py = a[1] + dy * k - fy;
            const t = (@as(f32, @floatFromInt(i)) + k) / n;
            const half = (c.w0 + (c.w1 - c.w0) * t + c.belly * @sin(std.math.pi * t)) / 2;
            if (px * px + py * py <= half * half) return true;
        }
        return false;
    }

    fn box(c: Curve) [4]f32 {
        const w = (@max(c.w0, c.w1) + c.belly) / 2 + 1;
        var r: [4]f32 = .{ c.pts[0][0], c.pts[0][1], c.pts[0][0], c.pts[0][1] };
        for (c.pts) |pt| r = .{ @min(r[0], pt[0]), @min(r[1], pt[1]), @max(r[2], pt[0]), @max(r[3], pt[1]) };
        return .{ r[0] - w, r[1] - w, r[2] + w + 1, r[3] + w + 1 };
    }
};

/// A shape with a bite out of it.
const Minus = struct {
    a: Shape,
    b: Shape,
    fn has(m: Minus, fx: f32, fy: f32) bool {
        return m.a.has(fx, fy) and !m.b.has(fx, fy);
    }
    fn box(m: Minus) [4]f32 {
        return m.a.box();
    }
};

/// What two shapes have in common.
fn Both(comptime A: type, comptime B: type) type {
    return struct {
        a: A,
        b: B,
        fn has(s: @This(), fx: f32, fy: f32) bool {
            return s.a.has(fx, fy) and s.b.has(fx, fy);
        }
        fn box(s: @This()) [4]f32 {
            return s.a.box();
        }
    };
}

const Box = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

fn cells(b: [4]f32, grow: i32) Box {
    return .{
        .x0 = @max(it(b[0]) - grow, 0),
        .y0 = @max(it(b[1]) - grow, 0),
        .x1 = @min(it(@ceil(b[2])) + grow, N),
        .y1 = @min(it(@ceil(b[3])) + grow, N),
    };
}

/// Fill any shape that can say `has` and `box`, with the material's relief.
fn paint(p: *Painter, shape: anytype, m: *const Mat, tone: Tone) void {
    const b = cells(shape.box(), 0);
    const sx = p.sun[0] * m.bevel_width;
    const sy = p.sun[1] * m.bevel_width;
    var y = b.y0;
    while (y < b.y1) : (y += 1) {
        var x = b.x0;
        while (x < b.x1) : (x += 1) {
            const fx = fl(x);
            const fy = fl(y);
            if (!shape.has(fx, fy)) continue;
            var t = tone.at(fx, fy);
            if (m.bevel != 0) {
                if (!shape.has(fx + sx, fy + sy)) t += m.bevel;
                if (!shape.has(fx - sx, fy - sy)) t -= m.bevel * 0.8;
            }
            p.cell(x, y, m, t);
        }
    }
}

/// The line round a shape: every cell just outside it.
fn outline(p: *Painter, shape: anytype, ink: *const Mat) void {
    const b = cells(shape.box(), 1);
    var y = b.y0;
    while (y < b.y1) : (y += 1) {
        var x = b.x0;
        while (x < b.x1) : (x += 1) {
            const fx = fl(x);
            const fy = fl(y);
            if (shape.has(fx, fy)) continue;
            if (shape.has(fx - 1, fy) or shape.has(fx + 1, fy) or shape.has(fx, fy - 1) or shape.has(fx, fy + 1)) p.cell(x, y, ink, 0.1);
        }
    }
}

/// Outlined, then filled.
fn inked(p: *Painter, shape: anytype, m: *const Mat, tone: Tone, ink: *const Mat) void {
    outline(p, shape, ink);
    paint(p, shape, m, tone);
}

/// Light or shadow over any shape, for `finish` to take up.
fn gain(p: *Painter, shape: anytype, amount: f32) void {
    const b = cells(shape.box(), 0);
    var y = b.y0;
    while (y < b.y1) : (y += 1) {
        var x = b.x0;
        while (x < b.x1) : (x += 1) {
            if (shape.has(fl(x), fl(y))) p.gain[@as(usize, @intCast(y)) * N + @as(usize, @intCast(x))] += amount;
        }
    }
}

/// A quadratic bend from `a` to `c`, pulled towards `b`, as `out.len` points.
fn bend(a: [2]f32, b: [2]f32, c: [2]f32, out: [][2]f32) [][2]f32 {
    for (out, 0..) |*o, i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(out.len - 1));
        const u = 1 - t;
        o.* = .{ u * u * a[0] + 2 * u * t * b[0] + t * t * c[0], u * u * a[1] + 2 * u * t * b[1] + t * t * c[1] };
    }
    return out;
}

const sun_at = [2]f32{ 168, 100 };

/// Turn the painter's light to where the sun stands as seen from here: everything in the room is
/// lit from behind, so the bright edge of a thing is the one towards the sun.
fn aim(p: *Painter, cx: f32, cy: f32) void {
    const dx = sun_at[0] - cx;
    const dy = sun_at[1] - cy;
    const l = @sqrt(dx * dx + dy * dy) + 0.001;
    p.sun = .{ dx / l, dy / l };
}

fn solid(r: Ramp, splat: u8, bevel: f32) Mat {
    return .{ .ramp = r, .set = .one(splat), .dither = .none, .bevel = bevel };
}

/// Light on the side towards the sun, dark on the other.
fn side(cx: f32, half: f32, lit: f32, dark: f32) Tone {
    return if (sun_at[0] > cx) .{ .lin = .{ cx - half, 0, dark, cx + half, 0, lit } } else .{ .lin = .{ cx - half, 0, lit, cx + half, 0, dark } };
}

fn P(pts: []const [2]f32) Shape {
    return .{ .poly = pts };
}
fn E(cx: f32, cy: f32, rx: f32, ry: f32) Shape {
    return .{ .blob = .{ .cx = cx, .cy = cy, .rx = rx, .ry = ry } };
}
fn R(x0: f32, y0: f32, x1: f32, y1: f32) Shape {
    return .{ .rect = .{ x0, y0, x1, y1 } };
}
fn L(x0: f32, y0: f32, x1: f32, y1: f32, w: f32) Shape {
    return .{ .line = .{ x0, y0, x1, y1, w } };
}

/// The shadow a thing standing at (cx, y) throws: forward and to the left, away from the glass.
fn shadow(p: *Painter, cx: f32, y: f32, rx: f32, ry: f32) void {
    p.gainBlob(cx - rx * 0.55, y + ry * 0.4, rx * 1.35, ry * 1.3, -0.55);
    p.finish();
}

/// A flower pot: a tapered body under a rim, its top edge at `top`.
fn pot(p: *Painter, cx: f32, top: f32, wt: f32, wb: f32, h: f32, m: *const Mat, ink: *const Mat, lit: f32) void {
    aim(p, cx, top);
    inked(p, P(&.{ .{ cx - wt / 2, top + 2 }, .{ cx + wt / 2, top + 2 }, .{ cx + wb / 2, top + h }, .{ cx - wb / 2, top + h } }), m, side(cx, wt / 2, lit, lit - 0.38), ink);
    inked(p, R(cx - wt / 2 - 1, top, cx + wt / 2 + 1, top + @max(2, h * 0.18)), m, side(cx, wt / 2, lit + 0.12, lit - 0.28), ink);
}

/// One leaf, one splat: the same leaf twelve ways round, and under each a slightly larger one in
/// ink. The fill counts for ten times the ink, and the ink for more than what it lies on, so the
/// two together are a leaf with a line round it wherever they are dropped.
const Leaves = struct {
    fill: [12]u8,
    line: [12]u8,

    fn init(p: *Painter, shape: u16, size: f32) !Leaves {
        var l: Leaves = undefined;
        for (0..12) |i| {
            const r: f32 = @floatFromInt(i * 15);
            l.fill[i] = try p.add(.{ .name = "leaf", .shape = shape, .size = size, .rotation = r, .core = 0.93, .power = 1.1, .glow = 0, .body = 1, .weight = 100 });
            l.line[i] = try p.add(.{ .name = "leaf line", .shape = shape, .size = size + 0.8, .stretch = (size + 0.55) / (size + 0.8), .rotation = r, .core = 0.95, .power = 1.1, .glow = 0, .body = 1, .weight = 10, .dx = 1 });
        }
        return l;
    }

    /// A leaf centred on (x, y), pointing along (dx, dy).
    fn put(l: Leaves, p: *Painter, x: i32, y: i32, dx: f32, dy: f32, color: u8, ink: u8) void {
        const i = turn12(dx, dy);
        p.put(x - 1, y, ink, l.line[i]);
        p.put(x, y, color, l.fill[i]);
    }
};

/// Which of twelve turns, fifteen degrees apart, lies along (dx, dy).
fn turn12(dx: f32, dy: f32) usize {
    const deg = std.math.atan2(dx, -dy) * 180.0 / std.math.pi;
    return @intCast(@mod(@as(i32, @intFromFloat(@round(deg / 15.0))), 12));
}

fn make(gpa: std.mem.Allocator) !glow.Document {
    var doc = try bd.newSceneSized(gpa, N, N, 8, "#0c0820");
    errdefer doc.deinit();
    doc.bloom = 0.5;
    var p = Painter.init(&doc);
    p.sun = .{ 0.65, -0.75 };
    const k = try bd.Kit.init(&p, true);

    // -- colours, each ramp dark to light and turning in hue as it goes --
    const sky = try p.ramp(&.{ "#2a1a5e", "#4a2478", "#7a2e8a", "#b83a80", "#e85a60", "#ff8a48", "#ffc050", "#fff0a0" });
    const sunr = try p.ramp(&.{ "#ffd860", "#fff4b0", "#fffff0" });
    const far = try p.ramp(&.{ "#6a2c7a", "#8a3a80", "#b04c7c", "#d8686c", "#f89060" });
    const lawn = try p.ramp(&.{ "#3a1c5c", "#5c2c68", "#8c4464", "#c06c54", "#eca04c", "#ffd060" });
    const shade = try p.ramp(&.{ "#1c0e3c", "#2c1650", "#44206a", "#6a2c78" });
    const teal = try p.ramp(&.{ "#141a3a", "#1a2c52", "#1f4868", "#286c7c", "#3a938a", "#6cbc94", "#b4e0a0" });
    const violet = try p.ramp(&.{ "#1a1238", "#2a1c54", "#3e2e74", "#5a4894", "#7e6cb0", "#a898cc", "#dcc8e4" });
    const brick = try p.ramp(&.{ "#2a1030", "#4a1838", "#7a2840", "#b04444", "#dc6c50", "#f8a068" });
    const clay = try p.ramp(&.{ "#3a1430", "#5c1e36", "#8a2e38", "#b84a38", "#dc703c", "#f49a4c", "#ffc870" });
    const cream = try p.ramp(&.{ "#4a3458", "#6e4e70", "#96708a", "#c098a0", "#e4c4b0", "#fae4c0", "#fff8dc" });
    const iron = try p.ramp(&.{ "#120c24", "#1e1638", "#30264e", "#4a3c6c" });
    const green = try p.ramp(&.{ "#0c1c2c", "#103430", "#165038", "#2a7438", "#58a038", "#9cc840", "#e0e868" });
    const bluegreen = try p.ramp(&.{ "#0e1a34", "#143048", "#1c4c5c", "#2c7068", "#50987a", "#90c890" });
    const copper = try p.ramp(&.{ "#3a1420", "#7a3020", "#c05c28", "#f09840", "#ffe090" });
    const magenta = try p.ramp(&.{ "#3a0c3c", "#6a1458", "#a02070", "#d83c88", "#f870a0", "#ffb8c8" });
    const warm = try p.ramp(&.{ "#3a160c", "#8a3812", "#d87424", "#ffbc4c", "#fff0a4" });
    const cyan = try p.ramp(&.{ "#0c3a50", "#1880a0", "#40d0e0", "#c0fff8" });
    const red = try p.ramp(&.{ "#5a0c20", "#a01828", "#e03030", "#ff7050" });
    const yellow = try p.ramp(&.{ "#c07010", "#ffc020", "#fff080" });
    const purple = try p.ramp(&.{ "#1c0c34", "#34145a", "#542080", "#7c38a8", "#a860c8", "#d8a0e8" });
    const hose = try p.ramp(&.{ "#0c3020", "#147040", "#30b050", "#90e870" });
    const glass = try p.ramp(&.{ "#2a3a6a", "#4a70a0", "#80b8d0", "#c8f0f0", "#ffffff" });
    const fizz = try p.ramp(&.{ "#e8ffa0", "#90f050", "#40c048", "#208850" });
    try doc.cycles.append(gpa, .{ .from = fizz.first, .to = fizz.first + fizz.len - 1, .ms = 160, .mode = .forward, .smooth = true });
    const blink = try p.ramp(&.{ "#f8ffb0", "#b0e860", "#508848", "#284838" });
    try doc.cycles.append(gpa, .{ .from = blink.first, .to = blink.first + blink.len - 1, .ms = 420, .mode = .pingpong, .smooth = true });
    const dust = try p.ramp(&.{ "#fffbe0", "#ffd880", "#f0a050", "#c87848" });
    try doc.cycles.append(gpa, .{ .from = dust.first, .to = dust.first + dust.len - 1, .ms = 300, .mode = .forward, .smooth = true });
    const drip = try p.ramp(&.{ "#d0fff8", "#1f4868", "#1f4868", "#1f4868", "#1f4868", "#1f4868", "#1f4868", "#1f4868" });
    try doc.cycles.append(gpa, .{ .from = drip.first, .to = drip.first + drip.len - 1, .ms = 90, .mode = .forward, .smooth = false });
    const wood = try p.ramp(&.{ "#24102a", "#44203a", "#6e3840", "#9c5a44", "#c88850", "#f0c070" });

    // -- splats of this scene --
    // A crisp cell: what is drawn rather than laid.
    const chip = try p.add(.{ .name = "chip", .shape = bd.squircle, .size = 0.6, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 3 });
    const flag = try p.add(.{ .name = "flag", .shape = bd.square, .size = 0.56, .core = 0.86, .power = 1.1, .glow = 0, .body = 1 });
    const ink: Mat = .{ .ramp = iron, .set = .one(k.pix), .lit = 0, .dither = .none };

    const soft_wall = try p.add(.{ .name = "wash", .shape = bd.disc, .size = 1.15, .core = 0.35, .power = 1.5, .glow = 0, .body = 1 });
    const sun_dot = try p.add(.{ .name = "sun", .shape = bd.disc, .size = 1.2, .core = 0.5, .power = 1.5, .glow = 0.45, .body = 1 });

    // -- the glass roof, and the iron that holds it --
    var roof = k.strokes(sky);
    roof.lit = 1;
    p.poly(&.{ .{ 0, 0 }, .{ 256, 0 }, .{ 212, 12 }, .{ 46, 22 } }, &roof, .{ .lin = .{ 0, 0, 0.04, 0, 24, 0.5 } });
    for ([_]f32{ 74, 101, 129, 157, 185 }) |bx| {
        const yb = 17 - 0.06 * (bx - 128) + 1;
        p.line(bx, yb, bx + (bx - vp[0]) * yb / (vp[1] - yb), 0, 1.5, &ink, .{ .flat = 0.1 });
    }
    p.line(22, 10, 235, 5.5, 1.3, &ink, .{ .flat = 0.1 });

    // -- the left wall: painted boards, a rail, panels under it --
    const boards: Mat = .{ .ramp = teal, .set = .one(soft_wall), .grain = 0.03, .tag = 2 };
    {
        var y: i32 = 0;
        while (y < 202) : (y += 1) {
            var x: i32 = 0;
            while (x < 53) : (x += 1) {
                const fx = fl(x);
                const fy = fl(y);
                const top = 22.0 * fx / 46.0;
                const bottom = 200 - 40.0 * fx / 52.0;
                if (fy < top or fy > bottom or fx > 46 + 6 * (fy - 22) / 138) continue;
                const hf = (fy - top) / (bottom - top);
                const depth = 1 - fx / 49;
                var tone: f32 = 0.56 - 0.2 * depth - 0.16 * @max(0.25 - hf, 0) / 0.25;
                var groove = false;
                var i: f32 = 1;
                while (i < 7) : (i += 1) {
                    if (@abs(fx - 49 * (1 - std.math.pow(f32, i / 7, 0.75))) < 0.5) groove = true;
                }
                if (hf > 0.63) {
                    tone -= 0.1;
                    if (hf > 0.97) tone -= 0.16;
                } else if (hf > 0.6) {
                    tone += 0.12;
                    groove = false;
                }
                if (groove) tone -= 0.13;
                p.dab(x, y, &boards, tone);
            }
        }
    }

    // -- the right wall, in shadow --
    const plaster: Mat = .{ .ramp = violet, .set = .one(soft_wall), .grain = 0.03, .tag = 3 };
    p.poly(&.{ .{ 256, 0 }, .{ 212, 12 }, .{ 206, 168 }, .{ 256, 210 } }, &plaster, .{ .lin = .{ 206, 0, 0.46, 256, 60, 0.24 } });
    p.line(206, 166, 256, 208, 3.2, &plaster, .{ .flat = 0.12 });

    // -- what the glass shows: the sky going, and the garden against it --
    const view_sky: Mat = .{ .ramp = sky, .set = .one(k.stroke), .bw = 2, .stagger = 1, .fill = .all, .filler = k.soft, .filler_tone = 0, .tag = 1 };
    const cloudr = try p.ramp(&.{ "#4a2478", "#8a3088", "#d04878", "#ff7858", "#ffb850", "#ffe890" });
    const view_cloud: Mat = .{ .ramp = cloudr, .set = .one(k.soft), .cloud = 0.2, .cloud_scale = 4, .dither = .noise, .tag = 1 };
    const view_sun: Mat = .{ .ramp = sunr, .set = .one(sun_dot), .lit = 0, .dither = .noise, .tag = 1 };
    const view_far: Mat = .{ .ramp = far, .set = .one(k.soft), .tag = 1 };
    const view_lawn: Mat = .{ .ramp = lawn, .set = .one(k.soft), .dither = .noise, .grain = 0.08, .tag = 1 };
    const clouds = [_][4]f32{ .{ 95, 47, 22, 3.6 }, .{ 152, 39, 18, 3.0 }, .{ 122, 63, 26, 3.8 }, .{ 178, 71, 15, 2.6 }, .{ 84, 80, 15, 2.4 }, .{ 138, 85, 19, 2.2 }, .{ 190, 52, 10, 2.0 } };
    {
        var y: i32 = 8;
        while (y < 150) : (y += 1) {
            var x: i32 = 40;
            while (x < 218) : (x += 1) {
                const fx = fl(x);
                const fy = fl(y);
                const w = wallAt(fx, fy);
                if (!w.in) continue;
                const g = glassAt(w.u, w.v, 0.72);
                if (g != .pane and g != .bar) continue;
                const near_sun = @exp(-@abs(fx - 168) / 34.0);
                if ((fx - 168) * (fx - 168) + (fy - 100) * (fy - 100) < 81 and fy < 110) {
                    p.cell(x, y, &view_sun, 1.0 - 0.5 * @sqrt((fx - 168) * (fx - 168) + (fy - 100) * (fy - 100)) / 9);
                    continue;
                }
                if (fy > 118.5 + 1.5 * @sin(fx * 0.07)) {
                    p.cell(x, y, &view_lawn, 0.72 - (fy - 118) / 22 * 0.5 + 0.3 * near_sun);
                    continue;
                }
                if (fy > 108 - 4 * @sin(fx * 0.05 + 1) - 2 * @sin(fx * 0.13)) {
                    p.cell(x, y, &view_far, 0.25 + 0.75 * near_sun);
                    continue;
                }
                var in_cloud = false;
                for (clouds) |c| {
                    const dx = (fx - c[0]) / c[2];
                    const dy = (fy - c[1]) / c[3];
                    const edge = 1 + 0.35 * (bd.noise(fx, fy * 2, 4, 51) * 2 - 1);
                    if (dx * dx + dy * dy < edge * edge) {
                        p.cell(x, y, &view_cloud, 0.5 + 0.5 * dy + 0.25 * near_sun + (fy - 40) / 160);
                        in_cloud = true;
                        break;
                    }
                }
                if (in_cloud) continue;
                p.cell(x, y, &view_sky, std.math.clamp((fy - 20) / 88, 0.03, 1) + 0.1 * @exp(-((fx - 168) * (fx - 168) + (fy - 100) * (fy - 100)) / 1800));
            }
        }
    }

    // The garden, dark against the light, each thing with the sun on its edge.
    const dark: Mat = .{ .ramp = shade, .set = .one(chip), .lit = 0, .dither = .none, .bevel = 0.5, .tag = 1 };
    const dark_soft: Mat = .{ .ramp = shade, .set = k.leaf, .lit = 0, .dither = .noise, .grain = 0.3, .bevel = 0.55, .bevel_width = 1.6, .tag = 1 };
    p.line(73, 138, 74.5, 112, 2.6, &dark, .{ .flat = 0.2 });
    p.blob(75, 102, 11.5, 10.5, 0.28, &dark_soft, .{ .rad = .{ 82, 96, 16, 0.6, 0.1 } });
    p.line(93, 138, 93, 114, 1.5, &dark, .{ .flat = 0.2 });
    p.ellipse(93, 112.5, 5.6, 5.6, &dark, .{ .flat = 0.3 });
    p.ellipse(93, 103.5, 3.8, 3.8, &dark, .{ .flat = 0.3 });
    p.ellipse(93, 97.3, 2.4, 2.4, &dark, .{ .flat = 0.3 });
    p.poly(&.{ .{ 113.5, 84 }, .{ 119, 112 }, .{ 118, 137 }, .{ 109, 137 }, .{ 108, 112 } }, &dark, .{ .flat = 0.25 });
    p.line(137, 138, 139, 105, 1.5, &dark, .{ .flat = 0.2 });
    p.poly(&.{ .{ 133, 96 }, .{ 145, 94 }, .{ 146, 105 }, .{ 134, 106 } }, &dark, .{ .flat = 0.3 });
    p.poly(&.{ .{ 130, 97.5 }, .{ 138, 88 }, .{ 148.5, 95 } }, &dark, .{ .flat = 0.15 });
    p.put(139, 100, sky.at(6), k.pane);
    p.ellipse(155, 134.5, 3.2, 3.6, &dark, .{ .flat = 0.3 });
    p.poly(&.{ .{ 151.5, 132 }, .{ 158.5, 132 }, .{ 155.5, 122 } }, &dark, .{ .flat = 0.3 });
    {
        var fx: i32 = 62;
        while (fx < 200) : (fx += 3) {
            const top = 128 + it(bd.hash(fx, 0, 9) * 3) + @as(i32, @intFromFloat(@as(f32, @floatFromInt(fx - 62)) * 0.03));
            if (fx > 150 and fx < 160) continue;
            p.rect(fx, top, fx + 1, 140, &dark, .{ .flat = 0.2 });
            p.rect(fx + 1, top + 1, fx + 2, 140, &dark, .{ .flat = 0.2 });
        }
        p.line(62, 133, 200, 136, 1.0, &dark, .{ .flat = 0.2 });
    }
    for ([_][2]i32{ .{ 108, 34 }, .{ 118, 40 }, .{ 160, 56 } }) |b| {
        p.put(b[0] - 1, b[1], iron.at(1), k.pix);
        p.put(b[0], b[1] + 1, iron.at(1), k.pix);
        p.put(b[0] + 1, b[1], iron.at(1), k.pix);
        p.put(b[0] + 2, b[1] - 1, iron.at(1), k.pix);
    }
    // A sheen across the glass.
    p.gainPoly(&.{ .{ 104, 26 }, .{ 114, 26 }, .{ 76, 140 }, .{ 66, 140 } }, 0.07);
    p.gainPoly(&.{ .{ 120, 22 }, .{ 124, 22 }, .{ 86, 140 }, .{ 82, 140 } }, 0.05);
    p.gainPoly(&.{ .{ 186, 40 }, .{ 196, 40 }, .{ 164, 140 }, .{ 154, 140 } }, 0.06);
    p.finish();

    // -- the wall itself: plaster round the arch, a frame, a low wall of brick with a stone on top --
    const back_plaster: Mat = .{ .ramp = teal, .set = .one(soft_wall), .cloud = 0.05, .cloud_scale = 9, .tag = 2 };
    const frame: Mat = .{ .ramp = wood, .set = .one(chip), .dither = .none };
    var low_wall = k.blocks(brick);
    low_wall.jitter = 0.3;
    const stone: Mat = .{ .ramp = cream, .set = .one(chip), .dither = .none };
    {
        var y: i32 = 8;
        while (y < 172) : (y += 1) {
            var x: i32 = 40;
            while (x < 218) : (x += 1) {
                const fx = fl(x);
                const fy = fl(y);
                const w = wallAt(fx, fy);
                if (!w.in) continue;
                if (w.u < 2.2 or w.u > 157.8) {
                    p.cell(x, y, &ink, 0.4);
                    continue;
                }
                if (w.v > 141.5) {
                    p.cell(x, y, &low_wall, 0.5 - 0.16 * (w.v - 141) / 24);
                    continue;
                }
                if (w.v > sill_v) {
                    p.cell(x, y, &stone, if (w.v < 139.6) 0.9 else 0.42);
                    continue;
                }
                switch (glassAt(w.u, w.v, 0.72)) {
                    .pane => {},
                    .bar => p.cell(x, y, &ink, 0.1),
                    .frame => p.cell(x, y, &frame, if (glassAt(w.u + 1.6, w.v + 1.6, 0.62) == .out and glassAt(w.u - 1.6, w.v + 1.6, 0.62) != .out) 0.5 else if (glassAt(w.u + 1.3, w.v - 1.3, 0.1) == .out) 0.2 else 0.36),
                    .out => p.cell(x, y, &back_plaster, 0.26 + 0.24 * (w.v - 17) / 120),
                }
            }
        }
    }

    // -- the floor: a chequer running hard to its vanishing point --
    const tiles_a: Mat = .{ .ramp = clay, .set = .one(flag), .dither = .none };
    const tiles_b: Mat = .{ .ramp = cream, .set = .one(flag), .dither = .none };
    {
        var y: i32 = 150;
        while (y < N) : (y += 1) {
            var x: i32 = 0;
            while (x < N) : (x += 1) {
                const fx = fl(x);
                const fy = fl(y);
                if (fy < floorTop(fx)) continue;
                const dy = fy - vp[1];
                const zw = focal / dy;
                const xw = (fx - vp[0]) / dy + 0.03 * @sin(zw * 3.0);
                const t = 0.2;
                const ux = xw / t + 100;
                const uz = zw / t;
                const ix = it(ux);
                const iz = it(uz);
                const m = if (@mod(ix + iz, 2) == 0) &tiles_a else &tiles_b;
                // How far this cell is from the edge of its tile, in cells of the screen.
                const ex = @min(ux - @floor(ux), 1 - (ux - @floor(ux))) * t * dy;
                const ez = @min(uz - @floor(uz), 1 - (uz - @floor(uz))) * t * dy * dy / focal;
                var tone: f32 = 0.34 + 0.06 * (bd.hash(ix, iz, 5) - 0.5);
                tone -= 0.12 * @abs(fx - 128) / 128 * (fy - 164) / 92;
                if (t * dy > 9 and (ex < 0.55 or ez < 0.55)) tone -= 0.14;
                p.dab(x, y, m, tone);
            }
        }
    }

    // -- the sun on it --
    {
        var y: i32 = 160;
        while (y < N) : (y += 1) {
            var x: i32 = 0;
            while (x < N) : (x += 1) {
                if (fl(y) < floorTop(fl(x))) continue;
                if (sunOnFloor(fl(x), fl(y))) p.gain[@as(usize, @intCast(y)) * N + @as(usize, @intCast(x))] += 0.36;
            }
        }
    }
    p.finish();

    // ---- everything that stands in the room, back to front -------------------------------------

    const clay_m = solid(clay, chip, 0.14);
    const wood_m = solid(wood, chip, 0.14);
    const copper_m = solid(copper, chip, 0.22);
    const green_m = solid(green, chip, 0.14);
    const cream_m = solid(cream, chip, 0.1);
    const magenta_m = solid(magenta, chip, 0.1);
    const purple_m = solid(purple, chip, 0.1);
    const red_m = solid(red, chip, 0.2);
    const glass_m = solid(glass, chip, 0.2);
    const hose_m = solid(hose, chip, 0.3);
    const cyan_m = solid(cyan, chip, 0);
    const warm_m: Mat = .{ .ramp = warm, .set = .one(k.pane), .lit = 0, .dither = .none };
    var buf: [16][2]f32 = undefined;
    var long: [40][2]f32 = undefined;

    // -- the sun on the left wall, slanting, and shafts of it across the low wall --
    {
        const wp = struct {
            fn at(t: f32, hf: f32) [2]f32 {
                const x = 49 * (1 - t);
                const top = 22.0 * x / 46.0;
                const bottom = 200 - 40.0 * x / 52.0;
                return .{ x, top + hf * (bottom - top) };
            }
        };
        for (0..3) |c| {
            for (0..2) |r| {
                const t0 = 0.08 + 0.3 * @as(f32, @floatFromInt(c));
                const t1 = t0 + 0.22;
                const h0 = 0.14 + 0.25 * @as(f32, @floatFromInt(r));
                p.gainPoly(&.{ wp.at(t0, h0 + 0.16 * t0), wp.at(t1, h0 + 0.16 * t1), wp.at(t1, h0 + 0.21 + 0.16 * t1), wp.at(t0, h0 + 0.21 + 0.16 * t0) }, 0.24);
            }
        }
        for (0..8) |c| {
            const x0 = 51 + (18 + 15.5 * @as(f32, @floatFromInt(c))) / 160 * 156 + 2;
            p.gainPoly(&.{ .{ x0, 142 }, .{ x0 + 11, 142 }, .{ x0 + 4, 166 }, .{ x0 - 7, 166 } }, 0.14);
        }
        p.gainBlob(238, 196, 44, 40, 0.22);
        p.gainBlob(10, 30, 50, 44, -0.2);
        p.gainBlob(32, 140, 26, 22, 0.3);
        p.finish();
    }

    // -- copper pipes round the arch, a valve, a gauge, and a rose that drips --
    aim(&p, 56, 80);
    inked(&p, L(60, 25, 204, 16.2, 2.6), &copper_m, .{ .lin = .{ 60, 0, 0.45, 204, 0, 0.7 } }, &ink);
    inked(&p, L(56, 28, 56, 137, 2.6), &copper_m, .{ .flat = 0.5 }, &ink);
    inked(&p, L(56, 28, 60, 25, 2.6), &copper_m, .{ .flat = 0.5 }, &ink);
    for ([_]f32{ 44, 70, 118 }) |jy| inked(&p, R(54, jy, 59, jy + 2), &copper_m, .{ .flat = 0.75 }, &ink);
    aim(&p, 204, 40);
    inked(&p, L(204, 17, 204, 58, 2.6), &copper_m, .{ .flat = 0.55 }, &ink);
    inked(&p, P(&.{ .{ 202, 58 }, .{ 207, 58 }, .{ 209, 63 }, .{ 200, 63 } }), &copper_m, .{ .flat = 0.7 }, &ink);
    const mark = try p.add(.{ .name = "mark", .shape = bd.square, .size = 0.5, .core = 0.9, .power = 1.0, .glow = 0, .body = 1, .weight = 100 });
    const valve = try p.add(.{ .name = "valve", .shape = bd.hexagon, .size = 3.3, .core = 0.85, .power = 1.1, .hole = 0.45, .glow = 0, .body = 1, .weight = 30 });
    const dot = try p.add(.{ .name = "dot", .shape = bd.disc, .size = 0.95, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 40 });
    const dot_l = try p.add(.{ .name = "dot l", .shape = bd.disc, .size = 1.7, .core = 0.85, .power = 1.2, .glow = 0, .body = 1, .weight = 40 });
    const face = try p.add(.{ .name = "face", .shape = bd.disc, .size = 3.6, .core = 0.9, .power = 1.1, .glow = 0, .body = 1, .weight = 10 });
    const bezel = try p.add(.{ .name = "bezel", .shape = bd.disc, .size = 4.5, .core = 0.9, .power = 1.1, .glow = 0, .body = 1, .weight = 4 });
    p.put(56, 96, red.at(2), valve);
    p.put(56, 95, copper.at(4), dot);
    inked(&p, L(57, 39, 62, 39, 2.2), &copper_m, .{ .flat = 0.5 }, &ink);
    p.put(67, 40, copper.at(2), bezel);
    p.put(67, 39, cream.at(6), face);
    p.put(66, 38, red.at(2), mark);
    p.put(65, 37, red.at(2), mark);
    p.put(68, 40, iron.at(1), mark);
    const drop = try p.add(.{ .name = "drop", .shape = bd.disc, .size = 1.15, .core = 0.35, .power = 1.5, .glow = 0, .body = 1 });
    {
        var dy: i32 = 65;
        while (dy < 100) : (dy += 1) p.put(204, dy, drip.first + @as(u8, @intCast(@mod(dy, 8))), drop);
    }

    // -- a shelf on the left wall, and what is kept on it --
    aim(&p, 20, 60);
    inked(&p, P(&.{ .{ 47, 70 }, .{ 47, 72.4 }, .{ 0, 54 }, .{ 0, 50.5 } }), &wood_m, .{ .lin = .{ 0, 0, 0.5, 47, 0, 0.7 } }, &ink);
    p.poly(&.{ .{ 40, 72 }, .{ 40, 78 }, .{ 36, 71 } }, &wood_m, .{ .flat = 0.3 });
    p.poly(&.{ .{ 13, 61 }, .{ 13, 69 }, .{ 8, 59.5 } }, &wood_m, .{ .flat = 0.3 });
    // A jar of fireflies.
    inked(&p, R(37, 59, 43, 67), &glass_m, .{ .lin = .{ 37, 0, 0.25, 43, 0, 0.5 } }, &ink);
    p.rect(37, 58, 43, 59, &copper_m, .{ .flat = 0.6 });
    p.put(39, 62, blink.first, chip);
    p.put(41, 64, blink.first + 2, chip);
    p.put(40, 60, blink.first + 1, chip);
    p.put(38, 65, blink.first + 3, chip);
    // Books.
    for ([_][4]f32{ .{ 26, 55, 28, 0.55 }, .{ 28, 54, 31, 0.4 }, .{ 31, 56, 33, 0.7 } }, 0..) |b, i| {
        const m = switch (i) {
            0 => &red_m,
            1 => &purple_m,
            else => &clay_m,
        };
        inked(&p, R(b[0], b[1], b[2], 64 - (33 - b[2]) * 0.4), m, .{ .flat = b[3] }, &ink);
    }
    // A rosette in a pot, and a bottle garden.
    const star_l = try p.add(.{ .name = "star l", .shape = bd.star, .size = 3.2, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 30 });
    const star_m = try p.add(.{ .name = "star m", .shape = bd.star, .size = 1.9, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 45 });
    const star_s = try p.add(.{ .name = "star s", .shape = bd.star, .size = 1.25, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 45 });
    pot(&p, 18, 53, 8, 6, 6, &clay_m, &ink, 0.6);
    p.put(18, 51, green.at(3), star_l);
    p.put(18, 50, green.at(5), star_m);
    inked(&p, E(6, 45.5, 5.6, 6.6), &glass_m, .{ .rad = .{ 8, 42, 9, 0.75, 0.2 } }, &ink);
    p.rect(4, 37, 8, 39, &copper_m, .{ .flat = 0.6 });
    p.rect(2, 48, 10, 51, &wood_m, .{ .flat = 0.15 });
    p.put(6, 46, green.at(4), star_m);
    p.put(4, 48, green.at(5), k.leaf.ids[2]);
    p.put(8, 48, green.at(3), k.leaf.ids[5]);

    // -- tools on a rail --
    p.line(36, 92.5, 0, 88.6, 1.3, &wood_m, .{ .flat = 0.2 });
    const tool_keys = [_]bd.Key{ .{ .ch = 'w', .color = wood.at(4), .splat = chip }, .{ .ch = 's', .color = cream.at(5), .splat = chip }, .{ .ch = 'd', .color = cream.at(3), .splat = chip }, .{ .ch = 'k', .color = iron.at(0), .splat = k.pix }, .{ .ch = 'r', .color = red.at(2), .splat = chip } };
    p.sprite(27, 93, &.{ " k ", " w ", " w ", " w ", "sss", "ssd", "ssd", " d " }, &tool_keys);
    p.sprite(17, 92, &.{ "  k  ", "  w  ", "  w  ", "  w  ", "  s  ", "sssss", "s s d", "s s d", "s s d" }, &tool_keys);
    p.sprite(5, 91, &.{ "  k  ", " r r ", "r   r", "r   r", " r r ", "  k  ", " s d ", " s d ", " s d ", " s d ", "  s  " }, &tool_keys);

    // -- on the stone under the glass, small things with the light behind them --
    const sill = struct {
        fn y(x: f32) f32 {
            return 137.4 * (1 + 0.000748 * (x - 128)) - 0.07272 * (x - 128);
        }
    };
    const heart_s = [3]u8{
        try p.add(.{ .name = "heart", .shape = bd.heart, .size = 1.5, .rotation = -28, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 12 }),
        try p.add(.{ .name = "heart", .shape = bd.heart, .size = 1.5, .rotation = 0, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 12 }),
        try p.add(.{ .name = "heart", .shape = bd.heart, .size = 1.5, .rotation = 28, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 12 }),
    };
    const tulip = try p.add(.{ .name = "tulip", .shape = bd.diamond, .size = 1.4, .stretch = 1.4, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 30 });
    {
        const y0 = sill.y(86);
        pot(&p, 86, y0 - 6, 7, 5, 6, &clay_m, &ink, 0.42);
        p.rect(86, it(y0) - 11, 87, it(y0) - 6, &green_m, .{ .flat = 0.3 });
        p.put(84, it(y0) - 11, green.at(5), heart_s[0]);
        p.put(88, it(y0) - 12, green.at(6), heart_s[2]);
        const y1 = sill.y(106);
        pot(&p, 106, y1 - 4, 9, 7, 4, &clay_m, &ink, 0.42);
        aim(&p, 106, 128);
        inked(&p, E(106, y1 - 8.5, 4.6, 5), &green_m, .{ .rad = .{ 109, y1 - 11, 8, 0.75, 0.15 } }, &ink);
        p.put(106, it(y1) - 14, magenta.at(4), star_m);
        const y2 = sill.y(126);
        aim(&p, 126, 130);
        inked(&p, R(124.6, y2 - 13, 127.4, y2 - 7), &glass_m, .{ .flat = 0.55 }, &ink);
        inked(&p, E(126, y2 - 4.4, 4.6, 4.4), &cyan_m, .{ .rad = .{ 128, y2 - 6, 7, 1.0, 0.45 } }, &ink);
        p.put(126, it(y2) - 5, cyan.at(3), k.glow_small);
        p.put(125, it(y2) - 15, fizz.first, chip);
        p.put(127, it(y2) - 18, fizz.first + 1, chip);
        p.put(125, it(y2) - 21, fizz.first + 2, chip);
        const y3 = sill.y(147);
        pot(&p, 147, y3 - 5, 7, 5, 5, &clay_m, &ink, 0.42);
        p.rect(147, it(y3) - 15, 148, it(y3) - 5, &green_m, .{ .flat = 0.25 });
        p.put(147, it(y3) - 17, red.at(1), tulip);
        p.put(145, it(y3) - 9, green.at(2), k.leaf.ids[2]);
        p.put(149, it(y3) - 8, green.at(4), k.leaf.ids[5]);
    }

    // -- a palm in the back corner, its leaves lit through --
    var frond: [12]u8 = undefined;
    const lens = try p.shape("lens", &.{ .{ .x = 0, .y = -1 }, .{ .x = 0.3, .y = -0.55 }, .{ .x = 0.46, .y = 0 }, .{ .x = 0.3, .y = 0.55 }, .{ .x = 0, .y = 1 }, .{ .x = -0.3, .y = 0.55 }, .{ .x = -0.46, .y = 0 }, .{ .x = -0.3, .y = -0.55 } }, 0.1);
    const leaf_m = try Leaves.init(&p, lens, 2.4);
    const leaf_l = try Leaves.init(&p, lens, 4.4);
    var leaf_xl: [12]u8 = undefined;
    var leaf_rim: [12]u8 = undefined;
    for (0..12) |i| {
        const r: f32 = @floatFromInt(i * 15);
        frond[i] = try p.add(.{ .name = "frond", .shape = k.leaf_shape, .size = 1.15, .stretch = 2.3, .rotation = r, .core = 0.7, .power = 1.2, .glow = 0, .body = 1, .weight = 8 });
        leaf_xl[i] = try p.add(.{ .name = "leaf xl", .shape = lens, .size = 8.0, .rotation = r, .core = 0.93, .power = 1.2, .glow = 0, .body = 1, .weight = 100 });
        leaf_rim[i] = try p.add(.{ .name = "leaf rim", .shape = lens, .size = 8.0, .rotation = r, .core = 0.93, .power = 1.2, .glow = 0, .body = 1, .weight = 1.5 });
    }
    const under = try p.add(.{ .name = "heart of a flower", .shape = bd.disc, .size = 0.7, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 100, .dy = 1 });
    const bezel_s = try p.add(.{ .name = "bezel s", .shape = bd.disc, .size = 2.2, .core = 0.9, .power = 1.1, .glow = 0, .body = 1, .weight = 12, .dy = 1 });
    const sign = try p.add(.{ .name = "sign", .shape = bd.triangle, .size = 5.4, .core = 0.9, .power = 1.1, .glow = 0.15, .body = 1, .weight = 30 });
    const shroom = try p.add(.{ .name = "shroom", .shape = bd.disc, .size = 1.6, .stretch = 0.7, .core = 0.5, .power = 1.4, .glow = 1.0, .body = 1, .weight = 30 });
    const fruit = try p.add(.{ .name = "fruit", .shape = bd.disc, .size = 2.6, .core = 0.3, .power = 2.2, .glow = 1.1, .body = 1, .weight = 2 });
    const wing_l = try p.add(.{ .name = "wing", .shape = bd.triangle, .size = 1.3, .rotation = -50, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 60 });
    const wing_r = try p.add(.{ .name = "wing", .shape = bd.triangle, .size = 1.3, .rotation = 50, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 60 });
    const mote = try p.add(.{ .name = "mote", .shape = bd.disc, .size = 0.62, .core = 0.2, .power = 1.2, .glow = 0.8, .body = 0.85, .weight = 6 });
    shadow(&p, 81, 181, 12, 4);
    pot(&p, 81, 166, 16, 11, 15, &clay_m, &ink, 0.6);
    aim(&p, 80, 130);
    {
        const trunk: Curve = .{ .pts = bend(.{ 81, 167 }, .{ 72, 140 }, .{ 84, 105 }, &buf), .w0 = 5.6, .w1 = 3.8 };
        inked(&p, trunk, &wood_m, .{ .lin = .{ 74, 0, 0.3, 87, 0, 0.8 } }, &ink);
        for (trunk.pts[1 .. trunk.pts.len - 1], 0..) |pt, i| {
            if (i % 2 == 0) paint(&p, Both(Shape, Curve){ .a = L(pt[0] - 4, pt[1] + 1, pt[0] + 4, pt[1] - 1, 0.8), .b = trunk }, &wood_m, .{ .flat = 0.2 });
        }
    }
    // Each frond one blade, cut into leaflets.
    for ([_][5]f32{ .{ 82, 72, 77, 60, 0.45 }, .{ 70, 72, 53, 77, 0.4 }, .{ 98, 72, 113, 79, 0.86 }, .{ 62, 82, 45, 103, 0.34 }, .{ 107, 84, 119, 105, 0.92 }, .{ 66, 94, 58, 122, 0.5 }, .{ 99, 94, 107, 123, 0.74 } }) |f| {
        const pts = bend(.{ 84, 103 }, .{ f[0], f[1] }, .{ f[2], f[3] }, buf[0..12]);
        const blade: Curve = .{ .pts = pts, .w0 = 1.6, .w1 = 0.6, .belly = 7 };
        inked(&p, blade, &green_m, .{ .flat = f[4] }, &ink);
        for (1..pts.len - 1) |i| {
            const dx = pts[i + 1][0] - pts[i - 1][0];
            const dy = pts[i + 1][1] - pts[i - 1][1];
            const l = @sqrt(dx * dx + dy * dy) + 0.001;
            for ([_]f32{ -1, 1 }) |out| {
                const ex = pts[i][0] - dy / l * out * 5 + dx / l * 2.6;
                const ey = pts[i][1] + dx / l * out * 5 + dy / l * 2.6;
                paint(&p, Both(Shape, Curve){ .a = L(pts[i][0], pts[i][1], ex, ey, 0.75), .b = blade }, &green_m, .{ .flat = f[4] - 0.24 });
            }
        }
        paint(&p, Curve{ .pts = pts, .w0 = 1.2, .w1 = 0.8 }, &green_m, .{ .flat = 0.14 });
    }
    p.put(82, 106, wood.at(2), dot_l);
    p.put(87, 107, wood.at(1), dot_l);

    // -- the bench along the left wall --
    aim(&p, 30, 160);
    p.gainPoly(&.{ .{ 52, 160 }, .{ 73, 165 }, .{ 0, 250 }, .{ 0, 200 } }, -0.16);
    p.finish();
    inked(&p, R(69.5, 138, 73, 166), &wood_m, .{ .flat = 0.3 }, &ink);
    inked(&p, R(9, 184, 17, 236), &wood_m, .{ .lin = .{ 9, 0, 0.25, 17, 0, 0.5 } }, &ink);
    inked(&p, L(71, 154, 13, 213, 2.4), &wood_m, .{ .flat = 0.3 }, &ink);
    // A sack of soil under it.
    aim(&p, 38, 190);
    inked(&p, P(&.{ .{ 30, 187 }, .{ 46, 186 }, .{ 48.5, 198 }, .{ 45, 203.5 }, .{ 32, 203.5 }, .{ 28.5, 198 } }), &wood_m, .{ .lin = .{ 30, 0, 0.55, 48, 0, 0.88 } }, &ink);
    inked(&p, P(&.{ .{ 33, 180 }, .{ 44, 179.5 }, .{ 41.5, 184 }, .{ 42, 187 }, .{ 35, 187 }, .{ 35.5, 184 } }), &wood_m, .{ .lin = .{ 33, 0, 0.6, 44, 0, 0.95 } }, &ink);
    p.rect(35, 184, 42, 185, &red_m, .{ .flat = 0.5 });
    p.rect(34, 191, 44, 199, &cream_m, .{ .flat = 0.82 });
    p.put(39, 195, green.at(3), k.leaf.ids[3]);
    aim(&p, 30, 160);
    inked(&p, P(&.{ .{ 47, 133 }, .{ 73, 135 }, .{ 0, 180 }, .{ 0, 151 } }), &wood_m, .{ .lin = .{ 60, 134, 0.82, 0, 170, 0.55 } }, &ink);
    p.line(56, 135, 0, 161.5, 0.8, &wood_m, .{ .flat = 0.42 });
    p.line(65, 135.5, 0, 171, 0.8, &wood_m, .{ .flat = 0.42 });
    inked(&p, P(&.{ .{ 73, 135.6 }, .{ 0, 180.6 }, .{ 0, 192 }, .{ 73, 140 } }), &wood_m, .{ .lin = .{ 73, 0, 0.4, 0, 0, 0.24 } }, &ink);

    // Seedlings, at the far end.
    inked(&p, R(59, 133, 71, 136.5), &clay_m, .{ .flat = 0.5 }, &ink);
    for ([_]i32{ 61, 65, 69 }, 0..) |sx, i| {
        p.rect(sx, 130, sx + 1, 133, &green_m, .{ .flat = 0.35 });
        p.put(sx, 129, green.at(4 + i % 3), heart_s[i % 3]);
    }
    // Two flasks on a stand, one of them working.
    inked(&p, R(42, 141, 59, 143.5), &wood_m, .{ .flat = 0.35 }, &ink);
    inked(&p, R(46.2, 125, 49, 131), &glass_m, .{ .flat = 0.6 }, &ink);
    inked(&p, E(47.6, 135.2, 4.8, 4.8), &glass_m, .{ .rad = .{ 49.5, 132.5, 8, 0.85, 0.3 } }, &ink);
    {
        var y: i32 = 134;
        while (y < 141) : (y += 1) {
            var x: i32 = 43;
            while (x < 53) : (x += 1) {
                if (E(47.6, 135.2, 4.0, 4.0).has(fl(x), fl(y))) p.put(x, y, if (bd.hash(x, y, 3) < 0.3) fizz.first + @as(u8, @intCast(@mod(x + y * 2, 4))) else hose.at(2), chip);
            }
        }
    }
    p.put(47, 122, fizz.first + 1, chip);
    p.put(48, 119, fizz.first + 2, chip);
    p.put(46, 116, fizz.first + 3, chip);
    p.put(48, 113, fizz.first, chip);
    inked(&p, R(53.6, 129, 55.6, 134), &glass_m, .{ .flat = 0.6 }, &ink);
    inked(&p, E(54.6, 137.2, 3.5, 3.5), &magenta_m, .{ .rad = .{ 56, 135, 6, 0.95, 0.4 } }, &ink);
    // An oil lamp.
    inked(&p, R(27, 147.5, 36, 150.5), &copper_m, .{ .flat = 0.5 }, &ink);
    inked(&p, E(31.5, 145, 4.6, 2.8), &copper_m, .{ .rad = .{ 33, 144, 6, 0.85, 0.3 } }, &ink);
    inked(&p, P(&.{ .{ 28.6, 142.5 }, .{ 34.4, 142.5 }, .{ 33.4, 130.5 }, .{ 29.6, 130.5 } }), &warm_m, .{ .lin = .{ 0, 131, 0.35, 0, 141, 0.7 } }, &ink);
    inked(&p, R(29.5, 128, 33.5, 130.5), &copper_m, .{ .flat = 0.55 }, &ink);
    paint(&p, Curve{ .pts = bend(.{ 27, 146 }, .{ 20, 134 }, .{ 31, 127 }, &buf), .w0 = 1.1, .w1 = 1.1 }, &ink, .{ .flat = 0.1 });
    p.put(31, 138, warm.at(4), k.pane);
    p.put(31, 136, warm.at(4), k.glare);
    p.put(32, 138, warm.at(3), k.halo);
    // Something with big leaves, at the near end.
    pot(&p, 11, 152, 17, 12, 15, &clay_m, &ink, 0.6);
    for ([_][3]f32{ .{ -0.8, -0.7, 2 }, .{ -0.2, -1, 4 }, .{ 0.5, -1, 5 }, .{ 1, -0.5, 3 }, .{ 1, 0.1, 4 } }) |f| {
        leaf_l.put(&p, it(11 + f[0] * 9), it(148 + f[1] * 9), f[0], f[1], green.at(@intFromFloat(f[2])), iron.at(0));
    }

    // -- the big one: it has laid the table --
    shadow(&p, 196, 205, 22, 7);
    pot(&p, 196, 176, 31, 21, 29, &clay_m, &ink, 0.66);
    p.rect(183, 186, 210, 188, &cream_m, .{ .lin = .{ 183, 0, 0.75, 210, 0, 0.4 } });
    aim(&p, 190, 150);
    {
        const stalk: Curve = .{ .pts = bend(.{ 196, 177 }, .{ 180, 158 }, .{ 197, 136 }, &buf), .w0 = 5.6, .w1 = 4.2 };
        inked(&p, stalk, &green_m, .{ .lin = .{ 184, 0, 0.75, 199, 0, 0.35 } }, &ink);
    }
    leaf_l.put(&p, 187, 172, -1, -0.45, green.at(5), iron.at(0));
    leaf_l.put(&p, 206, 171, 1, -0.5, green.at(2), iron.at(0));
    leaf_m.put(&p, 193, 169, -0.3, -1, green.at(3), iron.at(0));
    // Arms, and what they hold.
    inked(&p, Curve{ .pts = bend(.{ 189, 153 }, .{ 177, 153 }, .{ 171, 144 }, &buf), .w0 = 2.4, .w1 = 1.8 }, &green_m, .{ .flat = 0.6 }, &ink);
    inked(&p, Curve{ .pts = bend(.{ 203, 152 }, .{ 215, 153 }, .{ 219, 145 }, &buf), .w0 = 2.4, .w1 = 1.8 }, &green_m, .{ .flat = 0.35 }, &ink);
    leaf_m.put(&p, 170, 141, -0.3, -1, green.at(5), iron.at(0));
    leaf_m.put(&p, 220, 142, 0.3, -1, green.at(3), iron.at(0));
    const dark_keys = [_]bd.Key{ .{ .ch = 'k', .color = iron.at(0), .splat = chip }, .{ .ch = 's', .color = cream.at(6), .splat = chip }, .{ .ch = 'd', .color = cream.at(3), .splat = chip } };
    p.sprite(168, 126, &.{ "k k k", "k k k", "k k k", "kkkkk", " kkk ", "  k  ", "  k  ", "  k  ", "  k  ", "  k  ", "  k  ", "  k  " }, &dark_keys);
    inked(&p, P(&.{ .{ 218, 122 }, .{ 222, 126 }, .{ 222, 136 }, .{ 218, 136 } }), &cream_m, .{ .lin = .{ 218, 0, 0.95, 222, 0, 0.6 } }, &ink);
    inked(&p, R(218.6, 136, 221.4, 143), &wood_m, .{ .flat = 0.5 }, &ink);
    // The head, and the grin.
    aim(&p, 199, 119);
    leaf_m.put(&p, 194, 102, -0.6, -1, green.at(5), iron.at(0));
    leaf_m.put(&p, 199, 100, 0.05, -1, green.at(4), iron.at(0));
    leaf_m.put(&p, 204, 102, 0.7, -0.9, green.at(3), iron.at(0));
    inked(&p, E(199, 119, 19.5, 15.5), &magenta_m, .{ .rad = .{ 188, 109, 30, 0.95, 0.25 } }, &ink);
    const maw = solid(purple, chip, 0);
    inked(&p, Minus{ .a = E(199, 121.5, 15.5, 9), .b = E(199, 114, 21, 8.5) }, &maw, .{ .flat = 0.08 }, &ink);
    paint(&p, E(200, 128, 4.2, 1.9), &magenta_m, .{ .flat = 0.85 });
    const tooth = try p.add(.{ .name = "tooth", .shape = bd.triangle, .size = 1.5, .rotation = 180, .core = 0.85, .power = 1.2, .glow = 0, .body = 1, .weight = 60, .dy = -0.2 });
    for ([_]f32{ 187.5, 191.5, 195.5, 199.5, 203.5, 207.5, 211.5 }) |tx| {
        const ty = 114 + 8.5 * @sqrt(1 - ((tx - 199) / 21) * ((tx - 199) / 21));
        p.put(it(tx), it(ty + 0.9), cream.at(6), tooth);
    }
    p.put(189, 109, cream.at(5), dot_l);
    p.put(203, 106, cream.at(5), dot);
    p.put(211, 113, cream.at(4), dot_l);
    p.put(196, 105, cream.at(5), dot);
    p.put(183, 117, cream.at(5), dot);
    p.put(208, 107, cream.at(4), dot);
    // A napkin.
    inked(&p, P(&.{ .{ 190.5, 135 }, .{ 207.5, 135 }, .{ 199, 147.5 } }), &cream_m, .{ .lin = .{ 190, 0, 0.95, 208, 0, 0.6 } }, &ink);
    p.put(196, 137, red.at(2), chip);
    p.put(201, 138, red.at(2), chip);
    p.put(199, 142, red.at(2), chip);
    p.put(198, 135, red.at(2), chip);
    p.put(203, 135, red.at(2), chip);
    // And a fly who has read the menu.
    p.sprite(175, 111, &.{ "s s", " k " }, &dark_keys);
    for ([_][2]i32{ .{ 173, 115 }, .{ 171, 118 }, .{ 172, 121 }, .{ 175, 123 }, .{ 178, 121 }, .{ 179, 118 } }) |t| p.put(t[0], t[1], iron.at(1), k.pix);


    // -- a door on the right, hung by someone in a hurry --
    aim(&p, 236, 120);
    inked(&p, P(&.{ .{ 221.5, 60 }, .{ 250.5, 45.5 }, .{ 249.5, 206 }, .{ 219.5, 182 } }), &wood_m, .{ .lin = .{ 0, 50, 0.5, 0, 200, 0.3 } }, &ink);
    inked(&p, P(&.{ .{ 224.5, 64 }, .{ 247.5, 52 }, .{ 246.5, 200.5 }, .{ 222.5, 181.5 } }), &purple_m, .{ .lin = .{ 0, 55, 0.62, 0, 200, 0.34 } }, &ink);
    inked(&p, P(&.{ .{ 228.5, 129 }, .{ 243, 127 }, .{ 242.4, 189 }, .{ 227.5, 177 } }), &purple_m, .{ .lin = .{ 0, 126, 0.5, 0, 190, 0.26 } }, &ink);
    inked(&p, P(&.{ .{ 229, 73 }, .{ 243.6, 65.5 }, .{ 243.2, 117 }, .{ 228.6, 119 } }), &purple_m, .{ .lin = .{ 0, 66, 0.78, 0, 119, 0.5 } }, &ink);
    p.line(235.8, 130, 235.2, 182, 0.8, &purple_m, .{ .flat = 0.16 });
    p.rect(246, 72, 248, 77, &copper_m, .{ .flat = 0.6 });
    p.rect(246, 168, 248, 173, &copper_m, .{ .flat = 0.5 });
    // A thermometer nobody reads.
    inked(&p, R(211.5, 70, 215.5, 98), &cream_m, .{ .flat = 0.8 }, &ink);
    p.rect(213, 80, 214, 96, &red_m, .{ .flat = 0.5 });
    for ([_]i32{ 73, 77, 81, 85, 89, 93 }) |ty| p.put(212, ty, iron.at(1), k.pix);
    p.put(213, 99, red.at(2), dot);
    inked(&p, E(235.6, 90, 6.6, 8.4), &warm_m, .{ .rad = .{ 235.6, 90, 9, 0.95, 0.55 } }, &ink);
    p.line(235.6, 82, 235.6, 98, 0.9, &ink, .{ .flat = 0.1 });
    p.line(229.5, 90.6, 241.6, 89.4, 0.9, &ink, .{ .flat = 0.1 });
    p.put(234, 88, warm.at(3), k.halo);
    p.put(243, 143, copper.at(4), dot_l);
    p.put(243, 142, copper.at(2), bezel_s);
    // Fair warning, over the lintel.
    p.put(236, 39, yellow.at(1), sign);
    p.put(236, 36, iron.at(0), mark);
    p.put(236, 37, iron.at(0), mark);
    p.put(236, 38, iron.at(0), mark);
    p.put(236, 41, iron.at(0), mark);

    // -- the watering can, left where it was last wanted --
    shadow(&p, 69, 226, 13, 4.5);
    aim(&p, 70, 210);
    inked(&p, Curve{ .pts = bend(.{ 78, 221 }, .{ 90, 219 }, .{ 96, 206 }, &buf), .w0 = 3.6, .w1 = 2.4 }, &copper_m, .{ .flat = 0.5 }, &ink);
    inked(&p, E(97, 204.5, 3.0, 2.6), &copper_m, .{ .flat = 0.78 }, &ink);
    inked(&p, Curve{ .pts = bend(.{ 62, 209 }, .{ 66, 193 }, .{ 78, 206 }, &buf), .w0 = 1.9, .w1 = 1.9 }, &copper_m, .{ .flat = 0.7 }, &ink);
    inked(&p, P(&.{ .{ 61, 207 }, .{ 79, 206 }, .{ 80, 226 }, .{ 60, 227 } }), &copper_m, .{ .lin = .{ 61, 0, 0.28, 80, 0, 0.8 } }, &ink);
    p.rect(61, 212, 80, 213, &copper_m, .{ .flat = 0.2 });
    p.rect(61, 221, 80, 222, &copper_m, .{ .flat = 0.2 });

    // -- the hose, from the tap in the low wall to wherever it was dropped --
    aim(&p, 150, 180);
    inked(&p, R(147, 148.5, 154, 152), &copper_m, .{ .flat = 0.6 }, &ink);
    p.sprite(149, 145, &.{ "rrr", " k ", " k " }, &tool_keys);
    {
        var n: usize = 0;
        for ([_][6]f32{ .{ 150.5, 153, 150.5, 160, 150.5, 166 }, .{ 150.5, 166, 149, 181, 137, 182 }, .{ 137, 182, 126, 183, 133, 190 }, .{ 133, 190, 141, 197, 160, 192 }, .{ 160, 192, 187, 186, 172, 205 } }) |sg| {
            const start = if (n == 0) 0 else n - 1;
            n = start + bend(.{ sg[0], sg[1] }, .{ sg[2], sg[3] }, .{ sg[4], sg[5] }, long[start .. start + 8]).len;
        }
        p.gainBlob(146, 195, 24, 5, -0.3);
        p.finish();
        inked(&p, Curve{ .pts = long[0..n], .w0 = 3.2, .w1 = 3.2 }, &hose_m, .{ .flat = 0.5 }, &ink);
    }
    inked(&p, R(169.8, 205, 174.2, 211), &copper_m, .{ .flat = 0.7 }, &ink);
    const puddle: Mat = .{ .ramp = glass, .set = .one(flag), .dither = .none };
    p.blob(180, 216.5, 11, 3.2, 0.25, &puddle, .{ .lin = .{ 169, 0, 0.6, 191, 0, 0.2 } });
    p.blob(178, 216, 6, 1.4, 0.2, &puddle, .{ .flat = 0.9 });
    p.blob(160, 222, 4, 1.3, 0.2, &puddle, .{ .flat = 0.5 });

    // -- a stool, with the one plant that is doing as it is told --
    p.gainBlob(104, 228, 20, 7, -0.5);
    p.finish();
    aim(&p, 112, 200);
    inked(&p, L(105, 199, 100.5, 225, 2.4), &wood_m, .{ .flat = 0.3 }, &ink);
    inked(&p, L(119, 199, 124.5, 224, 2.4), &wood_m, .{ .flat = 0.5 }, &ink);
    inked(&p, L(112, 200, 113, 229, 2.6), &wood_m, .{ .flat = 0.4 }, &ink);
    inked(&p, L(102.5, 214, 123, 213, 1.5), &wood_m, .{ .flat = 0.35 }, &ink);
    inked(&p, E(112, 198.4, 12, 3.4), &wood_m, .{ .flat = 0.3 }, &ink);
    inked(&p, E(112, 196.4, 12, 3.4), &wood_m, .{ .lin = .{ 100, 0, 0.6, 124, 0, 0.95 } }, &ink);
    pot(&p, 112, 186, 10, 8, 9, &clay_m, &ink, 0.6);
    p.rect(112, 175, 113, 186, &green_m, .{ .flat = 0.3 });
    p.put(112, 172, cream.at(6), star_l);
    p.put(112, 171, yellow.at(1), under);
    leaf_m.put(&p, 109, 181, -0.8, -0.6, green.at(4), iron.at(0));
    leaf_m.put(&p, 116, 180, 0.8, -0.7, green.at(5), iron.at(0));

    // -- a cactus by the door --
    shadow(&p, 236, 246, 14, 4.5);
    aim(&p, 236, 200);
    pot(&p, 236, 226, 21, 15, 20, &purple_m, &ink, 0.75);
    p.rect(228, 234, 245, 236, &cream_m, .{ .lin = .{ 228, 0, 0.9, 245, 0, 0.5 } });
    p.rect(229, 239, 244, 241, &cream_m, .{ .lin = .{ 229, 0, 0.9, 244, 0, 0.5 } });
    const cactus = solid(bluegreen, chip, 0.16);
    inked(&p, L(229, 206, 223.5, 206, 5.4), &cactus, .{ .flat = 0.7 }, &ink);
    inked(&p, L(223.5, 206, 223.5, 190, 5.4), &cactus, .{ .lin = .{ 221, 0, 0.9, 226, 0, 0.5 } }, &ink);
    inked(&p, L(243, 198, 249.5, 198, 5.4), &cactus, .{ .flat = 0.4 }, &ink);
    inked(&p, L(249.5, 198, 249.5, 180, 5.4), &cactus, .{ .lin = .{ 247, 0, 0.6, 252, 0, 0.25 } }, &ink);
    inked(&p, L(236, 224, 236, 176, 12.4), &cactus, .{ .lin = .{ 230, 0, 0.95, 242, 0, 0.3 } }, &ink);
    for ([_]f32{ 233.5, 236.5, 239.5 }) |rx| p.line(rx, 178, rx, 224, 0.8, &cactus, .{ .flat = if (rx < 235) 0.6 else 0.2 });
    for ([_][2]i32{ .{ 232, 182 }, .{ 238, 188 }, .{ 235, 196 }, .{ 232, 208 }, .{ 240, 212 }, .{ 235, 218 }, .{ 238, 202 }, .{ 223, 194 }, .{ 249, 186 }, .{ 241, 180 } }) |sp| p.put(sp[0], sp[1], cream.at(6), chip);
    p.put(236, 168, magenta.at(4), star_l);
    p.put(236, 167, yellow.at(2), under);
    p.put(223, 186, magenta.at(5), star_s);

    // -- mushrooms in a box, at the front --
    aim(&p, 128, 225);
    const cap = struct {
        fn of(cx: f32, cy: f32, rx: f32, ry: f32) Minus {
            return .{ .a = E(cx, cy, rx, ry), .b = R(cx - rx - 2, cy, cx + rx + 2, cy + ry + 2) };
        }
    };
    inked(&p, P(&.{ .{ 146.5, 232 }, .{ 151.5, 232 }, .{ 152.5, 242 }, .{ 145.5, 242 } }), &cream_m, .{ .lin = .{ 146, 0, 0.5, 152, 0, 0.85 } }, &ink);
    inked(&p, cap.of(149, 232.5, 8.5, 6.5), &red_m, .{ .rad = .{ 153, 228, 12, 1.0, 0.2 } }, &ink);
    p.put(146, 229, cream.at(6), dot);
    p.put(152, 228, cream.at(6), dot);
    inked(&p, R(104.5, 235, 108.5, 242), &cream_m, .{ .lin = .{ 104, 0, 0.5, 109, 0, 0.85 } }, &ink);
    inked(&p, cap.of(106.5, 235.5, 6.5, 5), &red_m, .{ .rad = .{ 109, 232, 9, 1.0, 0.2 } }, &ink);
    p.put(104, 233, cream.at(6), dot);
    p.put(109, 233, cream.at(6), dot);
    inked(&p, P(&.{ .{ 122.5, 222 }, .{ 131.5, 222 }, .{ 133, 242 }, .{ 121, 242 } }), &cream_m, .{ .lin = .{ 122, 0, 0.45, 133, 0, 0.9 } }, &ink);
    p.rect(118, 223, 137, 225, &cream_m, .{ .lin = .{ 118, 0, 0.3, 137, 0, 0.6 } });
    inked(&p, cap.of(127, 223.5, 14, 11), &red_m, .{ .rad = .{ 134, 215, 20, 1.0, 0.15 } }, &ink);
    p.put(121, 218, cream.at(6), dot_l);
    p.put(130, 215, cream.at(6), dot_l);
    p.put(136, 220, cream.at(5), dot);
    p.put(125, 214, cream.at(6), dot);
    p.put(116, 221, cream.at(5), dot);
    for ([_][2]i32{ .{ 140, 236 }, .{ 114, 237 }, .{ 160, 235 }, .{ 164, 238 }, .{ 99, 238 } }) |g| {
        p.put(g[0], g[1] + 1, cream.at(5), chip);
        p.put(g[0], g[1] + 2, cream.at(4), chip);
        p.put(g[0], g[1], cyan.at(2), shroom);
    }
    inked(&p, R(94, 242, 174, 256), &wood_m, .{ .lin = .{ 0, 242, 0.42, 0, 256, 0.22 } }, &ink);
    {
        var gx: f32 = 104;
        while (gx < 174) : (gx += 10) p.line(gx, 244, gx, 256, 0.8, &wood_m, .{ .flat = 0.14 });
    }
    inked(&p, R(92, 240, 176, 243.5), &wood_m, .{ .lin = .{ 92, 0, 0.55, 176, 0, 0.85 } }, &ink);
    inked(&p, R(124, 246.5, 146, 253), &cream_m, .{ .flat = 0.8 }, &ink);
    p.sprite(126, 248, &.{ "kk k kkk k kk kk k", "                  ", "k kkk kk k kkk k  " }, &tool_keys);

    // -- baskets from the roof --
    const basket = struct {
        fn hang(pp: *Painter, cx: f32, top: f32, m: *const Mat, line: *const Mat) void {
            pp.line(cx, 3, cx - 8, top, 0.9, line, .{ .flat = 0.1 });
            pp.line(cx, 3, cx + 8, top, 0.9, line, .{ .flat = 0.1 });
            pp.line(cx, 0, cx, 4, 0.9, line, .{ .flat = 0.1 });
            aim(pp, cx, top);
            inked(pp, Minus{ .a = E(cx, top, 9.5, 8), .b = R(cx - 12, top - 10, cx + 12, top) }, m, side(cx, 9, 0.75, 0.25), line);
            inked(pp, R(cx - 10.5, top - 1, cx + 10.5, top + 1.5), m, side(cx, 10, 0.9, 0.4), line);
        }
    };
    // One of ferns, against the sky.
    for ([_][3]f32{ .{ -1, -0.5, 2 }, .{ -0.7, -1, 4 }, .{ -0.2, -1, 5 }, .{ 0.3, -1, 3 }, .{ 0.8, -0.8, 5 }, .{ 1, -0.3, 6 }, .{ -1, 0.1, 3 }, .{ 1, 0.25, 4 } }) |f| {
        leaf_m.put(&p, it(101 + f[0] * 6), it(28 + f[1] * 5), f[0], f[1], green.at(@intFromFloat(f[2])), iron.at(0));
    }
    basket.hang(&p, 101, 30, &wood_m, &ink);
    for ([_][3]f32{ .{ 93, 36, 66 }, .{ 101, 38, 76 }, .{ 108, 36, 58 } }, 0..) |v, vi| {
        var y: f32 = v[1];
        var i: usize = 0;
        while (y < v[2]) : (y += 1) {
            const x = v[0] + 1.6 * @sin(y * 0.4 + @as(f32, @floatFromInt(vi)));
            p.put(it(x), it(y), green.at(1), k.pix);
            if (@mod(it(y), 4) == 0) {
                p.put(it(x) + (if (i % 2 == 0) @as(i32, -2) else 2), it(y), green.at(if (i % 3 == 0) 5 else 2), heart_s[i % 3]);
                i += 1;
            }
        }
    }
    // One whose fruit gives light.
    for ([_][3]f32{ .{ -1, -0.4, 2 }, .{ -0.5, -1, 3 }, .{ 0.1, -1, 2 }, .{ 0.7, -0.9, 4 }, .{ 1, -0.2, 3 } }) |f| {
        leaf_m.put(&p, it(186 + f[0] * 6), it(27 + f[1] * 5), f[0], f[1], bluegreen.at(@intFromFloat(f[2])), iron.at(0));
    }
    basket.hang(&p, 186, 29, &wood_m, &ink);
    for ([_][3]f32{ .{ 179, 35, 52 }, .{ 185, 37, 68 }, .{ 191, 36, 47 }, .{ 195, 34, 60 } }, 0..) |v, vi| {
        var y: f32 = v[1];
        while (y < v[2]) : (y += 1) {
            const x = v[0] + 1.2 * @sin(y * 0.5 + @as(f32, @floatFromInt(vi)) * 2);
            p.put(it(x), it(y), bluegreen.at(1), k.pix);
            if (@mod(it(y), 5) == 2) p.put(it(x) + 1, it(y), bluegreen.at(3), k.leaf.ids[vi + 2]);
        }
        p.put(it(v[0]), it(v[2]) + 1, warm.at(3), fruit);
    }
    // And one on the dark side of the room, all fronds.
    basket.hang(&p, 24, 24, &wood_m, &ink);
    for ([_][2]f32{ .{ -1, 0.5 }, .{ -0.9, -0.2 }, .{ -0.5, -0.9 }, .{ 0, -1 }, .{ 0.5, -0.9 }, .{ 0.9, -0.3 }, .{ 1, 0.5 }, .{ -0.6, 1 }, .{ 0.7, 1 } }, 0..) |f, i| {
        const ctrl = [2]f32{ 24 + f[0] * 11, 20 + f[1] * 8 - 4 };
        const tip = [2]f32{ 24 + f[0] * 17, 22 + f[1] * 8 + 9 };
        const pts = bend(.{ 24, 21 }, ctrl, tip, buf[0..9]);
        for (pts[1..], 0..) |pt, j| p.put(it(pt[0]), it(pt[1]), green.at(3 + (i + j) % 4), frond[turn12(pt[0] - pts[j][0] + 0.3 * f[0], pt[1] - pts[j][1] + 0.5)]);
    }

    // -- creepers along the top of the wall --
    for ([_][6]f32{ .{ 47, 28, 128, 46, 211, 19 }, .{ 0, 42, 22, 66, 47, 31 } }, 0..) |c, ci| {
        const pts = bend(.{ c[0], c[1] }, .{ c[2], c[3] }, .{ c[4], c[5] }, long[0..if (ci == 0) 40 else 14]);
        paint(&p, Curve{ .pts = pts, .w0 = 1.9, .w1 = 1.9 }, &green_m, .{ .flat = 0.14 });
        for (pts, 0..) |pt, i| {
            if (i % 3 != 1) continue;
            const below = (i / 3) % 2 == 0;
            const tone: usize = if (ci == 0) @as(usize, if (below) 3 else 2) + (i / 3) % 3 else 3 + (i / 3) % 3;
            leaf_m.put(&p, it(pt[0]), it(pt[1]) + (if (below) @as(i32, 3) else -3), if (below) 0.5 else -0.4, if (below) 1 else -1, green.at(tone), iron.at(0));
            if (i % 9 == 4) p.put(it(pt[0]) + 3, it(pt[1]) + 1, if (ci == 0) magenta.at(4) else yellow.at(1), star_m);
        }
    }

    // -- things with wings --
    for ([_][3]i32{ .{ 118, 54, 0 }, .{ 151, 83, 1 }, .{ 34, 112, 2 }, .{ 214, 128, 0 } }) |b| {
        const c = switch (b[2]) {
            0 => yellow.at(1),
            1 => purple.at(1),
            else => cyan.at(3),
        };
        p.put(b[0], b[1], c, wing_l);
        p.put(b[0] + 1, b[1], c, wing_r);
    }
    for ([_][2]i32{ .{ 12, 70 }, .{ 30, 100 }, .{ 44, 50 }, .{ 20, 124 }, .{ 232, 110 }, .{ 246, 150 }, .{ 214, 76 }, .{ 228, 22 }, .{ 40, 84 } }, 0..) |f, i| p.put(f[0], f[1], blink.first + @as(u8, @intCast(i % 4)), k.twinkle);

    // -- dust, turning in the light --
    {
        var i: i32 = 0;
        while (i < 70) : (i += 1) {
            const x = 58 + it(bd.hash(i, 1, 71) * 150);
            const y = 44 + it(bd.hash(i, 2, 72) * 120);
            const w = wallAt(fl(x), fl(y));
            if (!w.in or p.colorAt(x, y) == 0 or p.tagAt(x, y) == 0) continue;
            p.put(x, y, dust.first + @as(u8, @intCast(@mod(i, 4))), mote);
        }
    }

    // -- a pot that did not survive, and petals --
    shadow(&p, 198, 248, 12, 3.5);
    aim(&p, 198, 240);
    inked(&p, P(&.{ .{ 190, 235 }, .{ 207, 237.5 }, .{ 206, 246.5 }, .{ 190, 249 } }), &clay_m, .{ .lin = .{ 0, 235, 0.8, 0, 249, 0.3 } }, &ink);
    inked(&p, E(189.5, 242, 2.9, 6.8), &clay_m, .{ .flat = 0.12 }, &ink);
    paint(&p, E(181.5, 247.5, 6.5, 2.4), &wood_m, .{ .flat = 0.08 });
    p.put(179, 245, green.at(4), heart_s[0]);
    for ([_][2]i32{ .{ 152, 226 }, .{ 158, 230 }, .{ 100, 229 }, .{ 88, 236 }, .{ 214, 222 }, .{ 164, 222 } }, 0..) |pt, i| p.put(pt[0], pt[1], if (i % 2 == 0) magenta.at(4) else yellow.at(1), chip);

    // -- and the leaves nearest us: larger, darker, with the light along one edge --
    const fgr = try p.ramp(&.{ "#081226", "#0c2030", "#12363c", "#1c5640", "#4a8a3c", "#a4cc4c" });
    const near = try p.turned(.{ .name = "near leaf", .shape = lens, .size = 2.5, .core = 0.9, .power = 1.2, .glow = 0, .body = 1, .weight = 60, .dx = 0.5, .dy = 0.5 }, 8, -80, 80);
    const near_m: Mat = .{ .ramp = fgr, .set = near, .bw = 2, .bh = 2, .stagger = 1, .jitter = 0.3, .dither = .none, .lit = 0, .bevel = 0.6, .bevel_width = 3.5 };
    aim(&p, 20, 240);
    p.blob(4, 254, 46, 30, 0.3, &near_m, .{ .rad = .{ 34, 226, 54, 0.32, 0.06 } });
    aim(&p, 250, 6);
    p.blob(259, -3, 37, 27, 0.3, &near_m, .{ .rad = .{ 226, 20, 46, 0.32, 0.06 } });
    for ([_][4]f32{ .{ 38, 230, 0.8, -0.6 }, .{ 15, 215, 0.3, -1 }, .{ 56, 249, 1, -0.15 } }, 0..) |f, i| {
        const t = turn12(f[2], f[3]);
        p.put(it(f[0]) + 1, it(f[1]) - 1, fgr.at(4 + i % 2), leaf_rim[t]);
        p.put(it(f[0]), it(f[1]), fgr.at(1), leaf_xl[t]);
    }
    for ([_][4]f32{ .{ 216, 9, -1, 0.22 }, .{ 251, 37, -0.05, 1 }, .{ 232, 24, -0.8, 0.7 } }, 0..) |f, i| {
        const t = turn12(f[2], f[3]);
        p.put(it(f[0]) - 1, it(f[1]) + 1, fgr.at(4 + i % 2), leaf_rim[t]);
        p.put(it(f[0]), it(f[1]), fgr.at(1), leaf_xl[t]);
    }

    // -- the sun itself, flaring through the glass, and its shafts through the dusty air. Light
    // alone needs a cell to sit on: these sit on cells of the dark iron, which are not missed. --
    const flare = try p.add(.{ .name = "flare", .shape = bd.disc, .size = 15, .core = 0, .power = 2.4, .glow = 0.42, .body = 0 });
    const shaft_shape = try p.shape("shaft", &.{ .{ .x = -0.16, .y = -1 }, .{ .x = 0.16, .y = -1 }, .{ .x = 0.42, .y = 1 }, .{ .x = -0.42, .y = 1 } }, 0);
    const shaft = try p.add(.{ .name = "shaft", .shape = shaft_shape, .size = 15, .rotation = 24, .core = 0, .power = 0.6, .glow = 0.2, .body = 0, .dx = -3, .dy = 7 });
    {
        var x: i32 = 160;
        while (x < 180) : (x += 1) {
            if (p.colorAt(x, 94) == iron.at(0)) {
                p.put(x, 94, sunr.at(1), flare);
                break;
            }
        }
        for ([_]i32{ 84, 99, 129, 144 }) |mx| {
            var dx: i32 = -3;
            while (dx <= 3) : (dx += 1) {
                if (p.colorAt(mx + dx, 131) == iron.at(0)) {
                    p.put(mx + dx, 131, warm.at(3), shaft);
                    break;
                }
            }
        }
    }

    return doc;
}

pub fn main(init: std.process.Init) !void {
    try bd.emit(init, "greenhouse", make);
}
