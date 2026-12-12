//! `samples/backdrops/beuvray-queules.glow` (`zig build scene-beuvray-queules`): the beech forest
//! of Mont Beuvray on an October morning, 256 cells a side.
//!
//! A hollow way climbs between two banks to an opening full of light. Along its lips stand the
//! *queules*: beeches that were laid as a living hedge long ago, so that each trunk runs low and
//! sideways before it turns up into several stems. Every one of them is a skeleton of bent limbs,
//! filled in together: the bark is laid in strokes turned the way the limb runs, lit along the
//! edge that faces the sun and mossed on the one that faces the weather. Behind them the straight
//! beeches go paler and bluer plane by plane into the mist; shafts of sun come down across it all.

const std = @import("std");
const glow = @import("glow");
const bd = @import("backdrops");
const Painter = bd.Painter;
const Mat = bd.Mat;
const Ramp = bd.Ramp;
const Kit = bd.Kit;

const W = 256;
const H = 256;

// Tags: what a later pass needs to know about a cell.
const mist_tag = 1; // the air itself: soft splats that close over a cell taken from them
const far_tag = 2; // what stands in the mist
const ground_tag = 3;
const near_tag = 4;

const sun_x = 214.0;
const sun_y = 26.0;
/// A step towards the sun, and one towards the weather: bark is lit on one, mossed on the other.
const light = [2]f32{ 0.6, -0.8 };
const weather = [2]f32{ -0.3, -0.95 };
/// Where the path comes out into the light.
const opening = [2]f32{ 138, 98 };

fn ff(v: i32) f32 {
    return @floatFromInt(v);
}
fn fi(v: f32) i32 {
    return @intFromFloat(@floor(v));
}
fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}
fn sat(t: f32) f32 {
    return std.math.clamp(t, 0, 1);
}
fn step(a: f32, b: f32, x: f32) f32 {
    const t = sat((x - a) / (b - a));
    return t * t * (3 - 2 * t);
}
fn mark(p: *Painter, x: i32, y: i32, tag: u8) void {
    if (p.inside(x, y)) p.tag[@as(usize, @intCast(y)) * W + @as(usize, @intCast(x))] = tag;
}

// ---- the lie of the land ------------------------------------------------------------------------
//
// The path is told by its depth `t`: 0 at the crest, 1 at the bottom of the picture. Each bank is
// a slope from the path's edge up to a lip, and behind the lip the forest floor runs level.

const horizon = 113.0;
fn tOf(y: f32) f32 {
    return (y - horizon) / 143.0;
}
fn yOf(t: f32) f32 {
    return horizon + 143.0 * t;
}
fn centre(t: f32) f32 {
    return 138 - 16 * t + 8 * @sin(t * 3.6);
}
fn half(t: f32) f32 {
    return 4 + 78 * t;
}
fn lip(left: bool, t: f32) [2]f32 {
    return if (left) .{ centre(t) - half(t) * 1.3, yOf(t) - half(t) * 0.95 } else .{ centre(t) + half(t) * 1.45, yOf(t) - half(t) * 0.62 };
}
fn foot(left: bool, t: f32) [2]f32 {
    return .{ if (left) centre(t) - half(t) else centre(t) + half(t), yOf(t) };
}
/// How deep the level floor behind a lip is at the height `y`.
fn floorDepth(left: bool, y: f32) f32 {
    return if (left) (y - 109.2) / 68.9 else (y - 110.5) / 94.6;
}

const Face = struct { t: f32, v: f32 };

/// Where a cell beside the path lies on its bank: at which depth, and how far down the slope
/// (0 at the lip, 1 at the foot; less than 0 is the floor behind the lip).
fn face(left: bool, fx: f32, fy: f32) Face {
    var lo: f32 = 0;
    var hi: f32 = 2.2;
    for (0..18) |_| {
        const mid = (lo + hi) / 2;
        const a = lip(left, mid);
        const b = foot(left, mid);
        const cross = (b[0] - a[0]) * (fy - a[1]) - (b[1] - a[1]) * (fx - a[0]);
        if ((cross > 0) == left) lo = mid else hi = mid;
    }
    const t = (lo + hi) / 2;
    const a = lip(left, t);
    const b = foot(left, t);
    const dx = b[0] - a[0];
    const dy = b[1] - a[1];
    return .{ .t = t, .v = ((fx - a[0]) * dx + (fy - a[1]) * dy) / (dx * dx + dy * dy) };
}

// ---- wood ---------------------------------------------------------------------------------------

/// What a tree is made of.
const Wood = struct {
    bark: Ramp,
    /// The bark's stroke, turned eight ways over half a turn; or one splat for wood too far to tell.
    set: bd.Set,
    moss: ?Ramp = null,
    moss_splat: u8 = 0,
    /// The tone in the middle of a limb, how much it turns across it, and the edge the sun catches.
    base: f32 = 0.3,
    round: f32 = 0.2,
    rim: f32 = 0.3,
    /// Lower is mossier.
    mossy: f32 = 0.4,
    knobby: f32 = 0.1,
    lit: f32 = 0.3,
    tag: u8 = 0,
    salt: u32 = 0,
};

const Near = struct { u: f32 = 9, nx: f32 = 0, ny: f32 = 0, tx: f32 = 0, ty: f32 = -1, run: f32 = 0, width: f32 = 1 };

/// The limb a point belongs to: the one whose axis it is nearest to, counted in half-widths.
fn nearest(limbs: []const []const [3]f32, fx: f32, fy: f32) Near {
    var best: Near = .{};
    for (limbs, 0..) |pts, li| {
        var run: f32 = ff(@intCast(li)) * 37;
        var i: usize = 0;
        while (i < @max(pts.len - 1, 1)) : (i += 1) {
            const a = pts[i];
            const b = pts[@min(i + 1, pts.len - 1)];
            const dx = b[0] - a[0];
            const dy = b[1] - a[1];
            const len2 = dx * dx + dy * dy;
            const len = @sqrt(len2);
            const kk = if (len2 == 0) 0 else sat(((fx - a[0]) * dx + (fy - a[1]) * dy) / len2);
            const hw = lerp(a[2], b[2], kk) / 2;
            const ox = fx - (a[0] + dx * kk);
            const oy = fy - (a[1] + dy * kk);
            const dist = @sqrt(ox * ox + oy * oy);
            if (dist / hw < best.u) {
                best = .{
                    .u = dist / hw,
                    .nx = if (dist > 0.001) ox / dist else 0,
                    .ny = if (dist > 0.001) oy / dist else 0,
                    .tx = if (len > 0) dx / len else 0,
                    .ty = if (len > 0) dy / len else -1,
                    .run = run + len * kk,
                    .width = hw,
                };
            }
            run += len;
        }
    }
    return best;
}

/// A tree as a skeleton: each limb a run of points `x, y, width`. All of them are filled together,
/// every cell belonging to the limb it is nearest to, so that limbs swell into one another where
/// they meet. A limb of one point is a burl.
///
/// The light is behind the wood. Each limb is a round thing, a tone lighter on the side turned to
/// the opening and darker on the other, and whatever lies on the tree's outline takes a thin warm
/// rim, strong on the side of the light and faint on the other.
fn grow(p: *Painter, wd: *const Wood, limbs: []const []const [3]f32) void {
    var lo = [2]f32{ 1e9, 1e9 };
    var hi = [2]f32{ -1e9, -1e9 };
    for (limbs) |pts| {
        for (pts) |n| {
            lo = .{ @min(lo[0], n[0] - n[2]), @min(lo[1], n[1] - n[2]) };
            hi = .{ @max(hi[0], n[0] + n[2]), @max(hi[1], n[1] + n[2]) };
        }
    }
    var y = @max(fi(lo[1]) - 1, 0);
    const y1 = @min(fi(hi[1]) + 2, H);
    while (y < y1) : (y += 1) {
        var x = @max(fi(lo[0]) - 1, 0);
        const x1 = @min(fi(hi[0]) + 2, W);
        while (x < x1) : (x += 1) {
            const fx = ff(x) + 0.5;
            const fy = ff(y) + 0.5;
            const n = nearest(limbs, fx, fy);
            if (n.u > 1.2) continue;
            const edge = 1 + wd.knobby * (bd.noise(n.run, 0.5, 5, wd.salt + 5) - 0.5) * 2;
            if (n.u > edge) continue;
            const u = @min(n.u / edge, 1);
            // Where the light comes from, seen from this cell: the opening, and a little the sun.
            var lx = opening[0] - fx;
            var ly = opening[1] - fy;
            const ll = @max(@sqrt(lx * lx + ly * ly), 1);
            lx = lx / ll * 0.65 + light[0] * 0.35;
            ly = ly / ll * 0.65 + light[1] * 0.35;
            const lm = @max(@sqrt(lx * lx + ly * ly), 0.2);
            const facing = (n.nx * lx + n.ny * ly) / lm;
            const f = facing * u;
            var rim: f32 = 0;
            if (wd.rim != 0) {
                // The rim is a cell or so wide on a trunk, and thinner than that on a twig.
                const side = 0.1 + 0.9 * sat(0.42 + 0.62 * facing);
                const reach = std.math.clamp(n.width * 0.24, 0.45, 1.3);
                if (nearest(limbs, fx + n.nx * reach, fy + n.ny * reach).u > edge - 0.02) {
                    rim = side;
                } else if (n.width > 7 and nearest(limbs, fx + n.nx * 2.5, fy + n.ny * 2.5).u > edge - 0.02) rim = side * 0.3;
            }
            const across = (n.nx * -n.ty + n.ny * n.tx) * u * n.width;
            const grain = bd.noise(across + 40, n.run * 0.2, 1.5, wd.salt + 9) - 0.5;
            const turn = std.math.atan2(n.tx, -n.ty) * 180.0 / std.math.pi;
            const ways: f32 = @floatFromInt(wd.set.n);
            const way: usize = if (wd.set.n > 1) @as(usize, @intFromFloat(@round(@mod(turn, 180.0) / (180.0 / ways)))) % wd.set.n else 0;
            var m: Mat = .{ .ramp = wd.bark, .set = .one(wd.set.ids[way]), .dither = .noise, .lit = wd.lit, .tag = wd.tag, .salt = wd.salt };
            var tone = wd.base + wd.round * f + wd.rim * rim + grain * 0.18;
            if (wd.moss) |moss| {
                const mf = (n.nx * weather[0] + n.ny * weather[1]) * u;
                const patch = bd.noise(fx, fy, 7, wd.salt + 13) + 0.5 * bd.noise(fx, fy, 2.5, wd.salt + 14) - 0.75;
                if (mf + patch * 1.1 > wd.mossy) {
                    m.ramp = moss;
                    m.set = .one(wd.moss_splat);
                    tone = 0.36 + 0.26 * f + 0.5 * (bd.noise(fx, fy, 3, wd.salt + 15) - 0.5) + wd.rim * 0.5 * rim;
                }
            }
            p.dab(x, y, &m, tone);
        }
    }
}

/// The shade a root lying on the ground casts beside itself, away from the sun.
fn rootShade(p: *Painter, pts: []const [3]f32) void {
    for (pts[0 .. pts.len - 1], pts[1..]) |a, b| {
        p.gainShape(.{ .line = .{ a[0] - 1.6, a[1] + 1.9, b[0] - 1.6, b[1] + 1.9, (a[2] + b[2]) / 2 + 1.6 } }, -0.17);
    }
}

/// Leaves lying on a root itself, more of them the further it runs from its tree: it goes under.
fn bury(p: *Painter, pts: []const [3]f32, leaf: *const Mat, tone: f32, salt: u32) void {
    var total: f32 = 0;
    for (pts[0 .. pts.len - 1], pts[1..]) |a, b| total += @sqrt((b[0] - a[0]) * (b[0] - a[0]) + (b[1] - a[1]) * (b[1] - a[1]));
    var run: f32 = 0;
    for (pts[0 .. pts.len - 1], pts[1..]) |a, b| {
        const dx = b[0] - a[0];
        const dy = b[1] - a[1];
        const len = @max(@sqrt(dx * dx + dy * dy), 0.01);
        var s: f32 = 0;
        while (s < len) : (s += 0.6) {
            const kk = s / len;
            const w = lerp(a[2], b[2], kk) / 2;
            const far = (run + s) / total;
            var o: f32 = -w;
            while (o <= w) : (o += 0.8) {
                const x = fi(a[0] + dx * kk + dy / len * o);
                const y = fi(a[1] + dy * kk - dx / len * o);
                const h = bd.hash(x, y, salt);
                if (h < far * far * 0.75 + 0.3 * step(0.55, 0.75, bd.noise(ff(x), ff(y), 4, salt + 1))) p.dab(x, y, leaf, tone + (h - 0.4) * 0.3);
            }
        }
        run += len;
    }
}

/// Leaves the wind has heaped against the uphill side of a root.
fn heap(p: *Painter, pts: []const [3]f32, leaf: *const Mat, tone: f32, salt: u32) void {
    for (pts[0 .. pts.len - 1], pts[1..]) |a, b| {
        const dx = b[0] - a[0];
        const dy = b[1] - a[1];
        const len = @max(@sqrt(dx * dx + dy * dy), 0.01);
        var nx = dy / len;
        var ny = -dx / len;
        if (ny > 0) {
            nx = -nx;
            ny = -ny;
        }
        var s: f32 = 0;
        while (s < len) : (s += 0.7) {
            const kk = s / len;
            const w = lerp(a[2], b[2], kk) / 2;
            for (0..3) |r| {
                const off = w + 0.5 + @as(f32, @floatFromInt(r));
                const x = fi(a[0] + dx * kk + nx * off);
                const y = fi(a[1] + dy * kk + ny * off);
                const h = bd.hash(x, y, salt);
                if (h < 0.8 - 0.25 * @as(f32, @floatFromInt(r))) p.dab(x, y, leaf, tone + (h - 0.4) * 0.3);
            }
        }
    }
}

/// Leaves in a ragged heap, with the gaps a real crown has: clumps, and nothing between them.
fn foliage(p: *Painter, cx: f32, cy: f32, rx: f32, ry: f32, m: *const Mat, tone: bd.Tone, density: f32, salt: u32, cover: ?Ramp) void {
    var y = fi(cy - ry * 1.35);
    while (y <= fi(cy + ry * 1.35)) : (y += 1) {
        var x = fi(cx - rx * 1.35);
        while (x <= fi(cx + rx * 1.35)) : (x += 1) {
            const fx = ff(x) + 0.5;
            const fy = ff(y) + 0.5;
            const dx = (fx - cx) / rx;
            const dy = (fy - cy) / ry;
            const edge = 1 + 0.32 * (bd.noise(fx, fy, 6, salt) * 2 - 1);
            const d = (dx * dx + dy * dy) / (edge * edge);
            if (d >= 1) continue;
            const clump = bd.noise(fx, fy, 3.4, salt + 2);
            if (clump < 0.2 + d * 0.34 or bd.hash(x, y, salt + 1) > density * (1.1 - d * d * 0.8)) {
                // A pale bough seen through a gap in dark leaves would come in front of them.
                if (cover) |r| {
                    if (p.inside(x, y) and p.ramps[@as(usize, @intCast(y)) * W + @as(usize, @intCast(x))].first == r.first) p.cell(x, y, m, tone.at(fx, fy) - 0.2);
                }
                continue;
            }
            p.cell(x, y, m, tone.at(fx, fy) + (clump - 0.5) * 0.5);
        }
    }
}

/// Something thin laid over what is there: some of the cells, more of them towards the middle,
/// taken for a soft splat of the veil's colour. Their neighbours mix with it.
fn veil(p: *Painter, cx: f32, cy: f32, rx: f32, ry: f32, ramp: Ramp, lift: f32, splat: u8, density: f32, salt: u32) void {
    var y = fi(cy - ry);
    while (y <= fi(cy + ry)) : (y += 1) {
        var x = fi(cx - rx);
        while (x <= fi(cx + rx)) : (x += 1) {
            const dx = (ff(x) + 0.5 - cx) / rx;
            const dy = (ff(y) + 0.5 - cy) / ry;
            const d = dx * dx + dy * dy;
            if (d >= 1 or bd.hash(x, y, salt) > density * (1 - d)) continue;
            const t = ((1 - d) * 0.7 + bd.noise(ff(x), ff(y), 4, salt + 1) * 0.5) * lift;
            p.put(x, y, ramp.at(@intFromFloat(sat(t) * @as(f32, @floatFromInt(ramp.len - 1)) + 0.5)), splat);
        }
    }
}

/// Fallen leaves: most cells a leaf, the rest the dark between them.
fn strew(p: *Painter, x: i32, y: i32, leaf: *const Mat, under: *const Mat, tone: f32, cover: f32) void {
    if (bd.hash(x, y, 57) < cover) p.dab(x, y, leaf, tone) else p.dab(x, y, under, tone - 0.3);
}

/// Bracken: each frond a stem that arches over, with a pinna either side of it at every step,
/// long ones at first and shorter towards the tip.
const Fern = struct {
    ramp: Ramp,
    /// Pinnae of three lengths, each turned eight ways over half a turn.
    sizes: [3]bd.Set,

    fn way(dx: f32, dy: f32) usize {
        const turn = std.math.atan2(dx, -dy) * 180.0 / std.math.pi;
        return @as(usize, @intFromFloat(@round(@mod(turn, 180.0) / 22.5))) % 8;
    }

    /// From `x, y`, heading `angle` degrees off upright and bending by `bend` more on the way.
    fn frond(f: *const Fern, p: *Painter, x: f32, y: f32, angle: f32, bend: f32, len: f32, big: usize, tone: f32, salt: u32) void {
        var px = x;
        var py = y;
        var i: f32 = 0;
        while (i < len) : (i += 1.1) {
            const u = i / len;
            const a = (angle + bend * u * u) * std.math.pi / 180.0;
            const dx = @sin(a);
            const dy = -@cos(a);
            px += dx * 1.1;
            py += dy * 1.1;
            const size: usize = if (u > 0.82) 0 else if (u > 0.5) @max(big, 1) - 1 else big;
            const reach: f32 = ([3]f32{ 1.0, 1.5, 2.4 })[size];
            const t = tone + (u - 0.5) * 0.3;
            for ([_]f32{ -1, 1 }) |side| {
                // A pinna leaves the stem square on, leaning a little towards the tip.
                const qx = -dy * side * 0.9 + dx * 0.45;
                const qy = dx * side * 0.9 + dy * 0.45;
                const cx = fi(px + qx * reach);
                const cy = fi(py + qy * reach);
                if (!p.inside(cx, cy)) continue;
                const h = bd.hash(cx, cy, salt);
                p.put(cx, cy, f.ramp.at(@intFromFloat(sat(t + (h - 0.5) * 0.3 + side * 0.08) * @as(f32, @floatFromInt(f.ramp.len - 1)) + 0.5)), f.sizes[size].ids[way(qx, qy)]);
                mark(p, cx, cy, near_tag);
            }
        }
    }

    /// A clump: fronds fanning out from one foot.
    fn clump(f: *const Fern, p: *Painter, x: f32, y: f32, n: usize, len: f32, big: usize, tone: f32, salt: u32) void {
        for (0..n) |i| {
            const ii: i32 = @intCast(i);
            const spread = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(n)) * 2 - 1;
            const a = spread * 62 + (bd.hash(ii, 1, salt) - 0.5) * 16;
            f.frond(p, x + spread * 1.5, y, a, a * 0.9, len * (0.7 + 0.5 * bd.hash(ii, 2, salt)), big, tone - @abs(spread) * 0.12 + (bd.hash(ii, 3, salt) - 0.5) * 0.2, salt + @as(u32, @intCast(i)));
        }
    }
};

const Tree = struct { x: f32, y: f32, s: f32, t: f32, d: f32, lean: f32, left: bool };

fn make(gpa: std.mem.Allocator) !glow.Document {
    var doc = try bd.newSceneSized(gpa, W, H, 8, "#120b10");
    errdefer doc.deinit();
    doc.bloom = 0.5;
    var p = Painter.init(&doc);
    const k = try Kit.init(&p, true);
    p.sun = light;

    // ---- colours: every ramp runs from its shadow to its light ----
    const mist = try p.ramp(&.{ "#3c3a52", "#5a5870", "#7e7c86", "#a09c8e", "#b8ae8e", "#cec294", "#dfd09c", "#ecdca6", "#f6e8b4", "#fcf2c8", "#fffbe0" });
    const wood0 = try p.ramp(&.{ "#b4b09c", "#cbc4a2", "#e2d8ac" });
    const wood1 = try p.ramp(&.{ "#7c7a8c", "#96929a", "#b6ae9e", "#dccf9f" });
    const wood2 = try p.ramp(&.{ "#605e78", "#777288", "#948c98", "#b8aa98", "#ecd8a0" });
    const bark = try p.ramp(&.{ "#17131d", "#29232f", "#3d3644", "#56505e", "#726d78", "#928d92", "#b4a48c", "#d8b06c", "#f8d484" });
    const moss = try p.ramp(&.{ "#0e1a14", "#16301c", "#264a22", "#40682a", "#688a30", "#a0b040", "#dcd860" });
    const copper = try p.ramp(&.{ "#1c0e14", "#3a1814", "#602414", "#8c3a16", "#b85a1c", "#dc8428", "#f4b040", "#ffdc70" });
    const gold = try p.ramp(&.{ "#7a5418", "#b07c1e", "#dca82e", "#f8d04c", "#fff098" });
    const hazel = try p.ramp(&.{ "#8a7a60", "#ac9466", "#ceb46e", "#ecd688" });
    const duff = try p.ramp(&.{ "#6c5a5c", "#8c6c58", "#b08458", "#d0a468", "#ecd08c" });
    const earth = try p.ramp(&.{ "#140e14", "#281a1a", "#40291f", "#5e3e28", "#80583a", "#a67c52", "#d0a878" });
    const granite = try p.ramp(&.{ "#1c1a26", "#33303e", "#504c58", "#74707a", "#9c98a0", "#c8c4c0", "#f0e8d8" });
    const fern = try p.ramp(&.{ "#2a1410", "#52260f", "#844014", "#b4661c", "#dc9630", "#f6c858" });
    const holly = try p.ramp(&.{ "#06140e", "#0c2a18", "#184826", "#2c6e36", "#6cb060" });
    const berry = try p.ramp(&.{ "#b01826", "#ff5a4a" });
    const hide = try p.ramp(&.{ "#2c1a16", "#5c3a22", "#946638", "#f4ead0" });
    const cep = try p.ramp(&.{ "#2c140c", "#58280f", "#8a4a1c", "#b87834", "#dca85c" });
    const jay = try p.ramp(&.{ "#b07c62", "#dca888", "#2c6cd8", "#8cc4ff" });
    const dark = try p.ramp(&.{ "#08060c", "#120e18" });
    const water = try p.ramp(&.{ "#e4f6ff", "#a4cce8", "#6c9ccc", "#b8def4" });
    try doc.cycles.append(gpa, .{ .from = water.first, .to = water.first + water.len - 1, .ms = 130, .mode = .forward, .smooth = true });
    // A leaf on its way down: one entry is the leaf, the others nothing at all.
    const fall = try p.ramp(&.{ "#f6a030", "#f6a03000", "#e0702000", "#e0702000", "#e07020", "#e0702000", "#f6a03000", "#f6a03000" });
    try doc.cycles.append(gpa, .{ .from = fall.first, .to = fall.first + fall.len - 1, .ms = 230, .mode = .forward, .smooth = true });
    const mote = try p.ramp(&.{ "#fffad0", "#fff2a8b0", "#ffe89050", "#ffe89000" });
    try doc.cycles.append(gpa, .{ .from = mote.first, .to = mote.first + mote.len - 1, .ms = 520, .mode = .pingpong, .smooth = true });

    // ---- splats of this scene's own ----
    const stroke = try p.turned(.{ .name = "bark", .shape = bd.squircle, .size = 0.62, .stretch = 2.1, .core = 0.55, .power = 1.3, .glow = 0, .body = 1, .weight = 3 }, 8, 0, 157.5);
    const far_stroke = try p.add(.{ .name = "far bark", .shape = bd.disc, .size = 0.95, .stretch = 1.7, .core = 0.4, .power = 1.5, .glow = 0, .body = 1 });
    const moss_dot = try p.add(.{ .name = "moss", .shape = bd.disc, .size = 0.85, .core = 0.35, .power = 1.4, .glow = 0, .body = 1, .weight = 3 });
    const lit_leaf = try p.turned(.{ .name = "lit leaf", .shape = k.leaf_shape, .size = 1.6, .core = 0.5, .power = 1.4, .glow = 0.14, .body = 1, .dx = 0.5, .dy = 0.5 }, 8, -80, 80);
    const big_leaf = try p.turned(.{ .name = "big leaf", .shape = k.leaf_shape, .size = 1.9, .core = 0.5, .power = 1.4, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 }, 8, -80, 80);
    const fall_leaf = try p.turned(.{ .name = "falling leaf", .shape = k.leaf_shape, .size = 1.45, .core = 0.5, .power = 1.3, .glow = 0.12, .body = 1, .weight = 6 }, 4, -70, 70);
    const mote_dot = try p.add(.{ .name = "mote", .shape = bd.disc, .size = 0.36, .core = 0.4, .power = 1.4, .glow = 1.3, .body = 1, .weight = 8 });
    const fern_f: Fern = .{ .ramp = fern, .sizes = .{
        try p.turned(.{ .name = "pinna", .shape = k.leaf_shape, .size = 0.42, .stretch = 2.3, .core = 0.5, .power = 1.3, .glow = 0, .body = 1, .weight = 4 }, 8, 0, 157.5),
        try p.turned(.{ .name = "long pinna", .shape = k.leaf_shape, .size = 0.46, .stretch = 3.6, .core = 0.5, .power = 1.3, .glow = 0, .body = 1, .weight = 4 }, 8, 0, 157.5),
        try p.turned(.{ .name = "great pinna", .shape = k.leaf_shape, .size = 0.62, .stretch = 4.6, .core = 0.55, .power = 1.3, .glow = 0, .body = 1, .weight = 5 }, 8, 0, 157.5),
    } };
    const prickle = try p.turned(.{ .name = "holly leaf", .shape = bd.star, .size = 1.0, .core = 0.6, .power = 1.2, .glow = 0, .body = 1 }, 3, 0, 48);
    const bead = try p.add(.{ .name = "berry", .shape = bd.disc, .size = 0.45, .core = 0.6, .power = 1.3, .glow = 0.2, .body = 1, .weight = 14 });
    const scar = try p.add(.{ .name = "scar", .shape = bd.disc, .size = 0.6, .stretch = 0.6, .core = 0.4, .power = 1.3, .glow = 0, .body = 1, .weight = 4 });
    const dot = try p.add(.{ .name = "dot", .shape = bd.squircle, .size = 0.6, .core = 0.7, .power = 1.2, .glow = 0, .body = 1, .weight = 8 });
    const drop = try p.add(.{ .name = "trickle", .shape = bd.disc, .size = 0.6, .stretch = 2.4, .core = 0.2, .power = 1.4, .glow = 0.3, .body = 1, .weight = 4 });
    const sun_dot = try p.add(.{ .name = "sun", .shape = bd.disc, .size = 1.3, .core = 0.4, .power = 1.5, .glow = 0.5, .body = 1, .weight = 3 });

    // ---- woods, nearest last ----
    const haze_wood: Wood = .{ .bark = wood0, .set = .one(far_stroke), .base = 0.4, .round = 0.3, .rim = 0.2, .knobby = 0, .lit = 1, .tag = far_tag, .salt = 1 };
    const far_wood: Wood = .{ .bark = wood1, .set = .one(far_stroke), .base = 0.34, .round = 0.3, .rim = 0.3, .knobby = 0.05, .lit = 1, .tag = far_tag, .salt = 2 };
    const mid_wood: Wood = .{ .bark = wood2, .set = stroke, .base = 0.26, .round = 0.24, .rim = 0.5, .knobby = 0.06, .lit = 0.7, .tag = far_tag, .salt = 3 };
    const old_wood: Wood = .{ .bark = bark, .set = stroke, .moss = moss, .moss_splat = moss_dot, .base = 0.34, .round = 0.27, .rim = 0.6, .mossy = 0.36, .knobby = 0.14, .lit = 0.25, .tag = near_tag, .salt = 4 };
    var back_wood = old_wood; // the queules further up the path: the same wood, a tone nearer the mist
    back_wood.base = 0.42;
    back_wood.rim = 0.5;
    back_wood.mossy = 0.42;
    back_wood.knobby = 0.1;
    back_wood.salt = 5;
    var root_wood = old_wood;
    root_wood.knobby = 0.2;
    root_wood.base = 0.24;
    root_wood.rim = 0.3;
    root_wood.mossy = 0.44;
    root_wood.salt = 6;
    var black_wood = old_wood; // against the light, nearest of all
    black_wood.base = 0.17;
    black_wood.round = 0.1;
    black_wood.rim = 0.66;
    black_wood.mossy = 0.3;
    black_wood.lit = 0;
    black_wood.salt = 7;

    // ---- the air: pale gold where the path comes out, greyer and bluer away from it ----
    p.light(sun_x, sun_y, 90, 0.4);
    var mist_m = k.haze(mist);
    mist_m.tag = mist_tag;
    mist_m.lit = 1;
    mist_m.cloud = 0.2;
    mist_m.cloud_scale = 16;
    mist_m.dither = .noise;
    {
        var y: i32 = 0;
        while (y < 126) : (y += 1) {
            var x: i32 = 0;
            while (x < W) : (x += 1) {
                const dx = (ff(x) + 0.5 - 138) / 130;
                const dy = (ff(y) + 0.5 - 100) / 105;
                p.cell(x, y, &mist_m, 0.96 - 0.6 * std.math.pow(f32, @sqrt(dx * dx + dy * dy), 0.8));
            }
        }
    }
    // The sun itself, low, behind the crowns.
    const sun_m: Mat = .{ .ramp = mist, .set = .one(sun_dot), .lit = 0, .dither = .noise, .tag = mist_tag };
    p.ellipse(sun_x, sun_y, 6, 6, &sun_m, .{ .rad = .{ sun_x, sun_y, 6, 1.0, 0.86 } });

    // Crowns far off, hardly more than a warmer mist.
    const hazel_m: Mat = .{ .ramp = hazel, .set = .one(k.soft), .grain = 0.2, .dither = .noise, .lit = 1, .tag = far_tag, .salt = 21 };
    for ([_][4]f32{ .{ 40, 56, 46, 30 }, .{ 110, 36, 40, 26 }, .{ 182, 58, 44, 28 }, .{ 238, 84, 30, 24 }, .{ 70, 92, 30, 12 }, .{ 202, 98, 34, 10 }, .{ 130, 14, 60, 18 }, .{ 14, 98, 24, 14 } }, 0..) |c, i| {
        foliage(&p, c[0], c[1], c[2], c[3], &hazel_m, .{ .flat = 0.5 }, 1.0, 400 + @as(u32, @intCast(i)) * 7, null);
    }

    // ---- the ground: the path, a bank either side of it, and the level floor behind each lip ----
    const litter_near: Mat = .{ .ramp = copper, .set = k.leaf, .grain = 0.36, .cloud = 0.3, .cloud_scale = 9, .dither = .noise, .lit = 0.9, .tag = ground_tag, .salt = 31 };
    var litter_mid = litter_near;
    litter_mid.grain = 0.3;
    const under: Mat = .{ .ramp = copper, .set = .one(k.tile), .grain = 0.2, .dither = .noise, .lit = 0.9, .tag = ground_tag, .salt = 33 };
    const litter_far: Mat = .{ .ramp = duff, .set = .one(k.tile), .grain = 0.34, .cloud = 0.2, .cloud_scale = 7, .dither = .noise, .lit = 1, .tag = ground_tag, .salt = 32 };
    var earth_m = k.smooth(earth);
    earth_m.grain = 0.2;
    earth_m.cloud = 0.3;
    earth_m.cloud_scale = 6;
    earth_m.dither = .noise;
    earth_m.tag = ground_tag;
    var turf = k.grass(moss);
    turf.tag = ground_tag;
    turf.grain = 0.3;
    var sward: Mat = .{ .ramp = moss, .set = .one(moss_dot), .grain = 0.5, .cloud = 0.4, .cloud_scale = 4, .dither = .noise, .lit = 0.8, .tag = ground_tag, .salt = 34 };
    sward.set = .one(try p.add(.{ .name = "sward", .shape = bd.disc, .size = 0.95, .core = 0.35, .power = 1.4, .glow = 0, .body = 1 }));
    p.light_count = 0;
    {
        var y: i32 = 108;
        while (y < H) : (y += 1) {
            var x: i32 = 0;
            while (x < W) : (x += 1) {
                const fx = ff(x) + 0.5;
                const fy = ff(y) + 0.5;
                const t = tOf(fy);
                if (t >= 0 and @abs(fx - centre(t)) <= half(t)) {
                    // The path: worn to earth down the middle, two ruts, leaves drifted to its
                    // edges, and the shade of each bank lying along its foot.
                    const u = (fx - centre(t)) / half(t);
                    const au = @abs(u);
                    const far = 1 - sat(t / 0.16);
                    const rut = @exp(-std.math.pow(f32, (au - 0.36) / 0.08, 2));
                    const leafy = sat((au - 0.42) * 2.4) + 0.12 + 0.5 * (bd.noise(fx, fy * 1.6, 9, 50) - 0.5);
                    const shade = 0.22 * sat((u - 0.4) / 0.6) + 0.26 * step(0.84, 1.0, au);
                    const tone = lerp(0.62, 0.42, sat(t * 1.2)) - shade + far * 0.32;
                    if (far > 0.5) {
                        p.dab(x, y, &litter_far, tone);
                    } else if (bd.hash(x, y, 51) < leafy) {
                        strew(&p, x, y, if (t > 0.45) &litter_near else &litter_mid, &under, tone, 0.62);
                    } else {
                        p.dab(x, y, &earth_m, tone - rut * 0.16 + (bd.noise(fx * 0.5, fy * 2, 3, 53) - 0.5) * 0.14);
                    }
                    continue;
                }
                const left = fx < centre(@max(t, 0));
                const fc = face(left, fx, fy);
                if (fc.v >= 0 and fc.v <= 1.02) {
                    const far = 1 - sat(fc.t / 0.18);
                    // The lip catches the light and overhangs; under it the bank is in its shade.
                    const brow = fc.v < 0.02 + 0.12 * bd.noise(fx, fy, 5, 47) and bd.noise(fc.t * 26, 0.5, 1, 49) > 0.34;
                    const hang = 0.24 * step(0.07, 0.12, fc.v) * step(0.42, 0.12, fc.v);
                    if (far > 0.5) {
                        p.dab(x, y, &litter_far, 0.6 - 0.3 * fc.v + far * 0.3);
                    } else if (brow) {
                        p.cell(x, y, &turf, (if (left) @as(f32, 0.44) else 0.4) + (bd.noise(fx, fy, 6, 48) - 0.5) * 0.4);
                    } else if (left) {
                        // The left bank faces the sun: bare earth in beds, roots and leaves caught on it.
                        const bed = @mod(fc.v * 6 + bd.noise(fx, fy, 12, 40) * 2.4, 1);
                        const tone = 0.56 - 0.26 * fc.v + (0.5 - bed) * 0.26 - hang + far * 0.25;
                        if (bd.hash(x, y, 41) < 0.2 + 0.5 * (bd.noise(fx, fy, 10, 42) - 0.45) + 0.4 * step(0.72, 1, fc.v)) {
                            strew(&p, x, y, if (fc.t > 0.5) &litter_near else &litter_mid, &under, tone + 0.04, 0.7);
                        } else p.dab(x, y, &earth_m, tone);
                    } else {
                        // The right one is what is left of the rampart: mossed over, and in shade.
                        const tone = 0.42 - 0.2 * fc.v - hang * 0.8 + far * 0.3 + (bd.noise(fx, fy, 11, 43) - 0.5) * 0.3;
                        const h = bd.hash(x, y, 44);
                        if (h < 0.14 + 0.4 * (bd.noise(fx, fy, 8, 45) - 0.45) + 0.3 * step(0.8, 1, fc.v)) {
                            strew(&p, x, y, if (fc.t > 0.5) &litter_near else &litter_mid, &under, tone + 0.1, 0.7);
                        } else if (h > 0.72) {
                            p.cell(x, y, &turf, tone + 0.05);
                        } else p.dab(x, y, &sward, tone);
                    }
                } else if (fc.v < 0) {
                    const tp = floorDepth(left, fy);
                    if (tp < 0) continue;
                    const far = 1 - sat(tp / 0.2);
                    const tone = lerp(0.56, 0.46, sat(tp)) + far * 0.3;
                    if (far > 0.4) {
                        p.dab(x, y, &litter_far, tone);
                    } else if (!left and bd.noise(fx, fy, 9, 46) > 0.58) {
                        p.dab(x, y, &sward, tone - 0.1);
                    } else strew(&p, x, y, if (tp > 0.34) &litter_near else &litter_mid, &under, tone, 0.56);
                }
            }
        }
    }
    // Mist lying where the ground goes out of sight.
    veil(&p, 128, 111, 150, 5, mist, 0.9, k.soft, 0.5, 300);

    // ---- the straight beeches behind, plane after plane ----
    var trees: [48]Tree = undefined;
    var count: usize = 0;
    for (0..48) |i| {
        const ii: i32 = @intCast(i);
        const left = i % 2 == 0;
        const t = 0.012 + std.math.pow(f32, bd.hash(ii, 1, 200), 1.5) * 0.31;
        const s = half(t) / 1.5;
        const off = 0.25 + bd.hash(ii, 2, 201) * (132 / s);
        const at = lip(left, t);
        const x = if (left) at[0] - off * s else at[0] + off * s;
        if (x < -6 or x > W + 6) continue;
        if (t > 0.1 and ((x > 82 and x < 128) or (x > 144 and x < 194))) continue;
        // Nor may one stand where its foot would show under the great arm on the left.
        if (left and x < 94 and at[1] > 120) continue;
        trees[count] = .{ .x = x, .y = at[1], .s = s, .t = t, .d = 0.3 + 0.36 * bd.hash(ii, 3, 202), .lean = (bd.hash(ii, 4, 203) - 0.5) * 16, .left = left };
        count += 1;
    }
    std.mem.sort(Tree, trees[0..count], {}, struct {
        fn less(_: void, a: Tree, b: Tree) bool {
            return a.t < b.t;
        }
    }.less);
    for (trees[0..count], 0..) |tr, i| {
        const ii: i32 = @intCast(i);
        const wd: *const Wood = if (tr.t < 0.055) &haze_wood else if (tr.t < 0.13) &far_wood else &mid_wood;
        const w = @max(tr.d * tr.s, 1.3);
        const trunk = [_][3]f32{ .{ tr.x, tr.y + 1, w * 1.5 }, .{ tr.x + tr.lean * 0.08, tr.y - w * 1.6, w }, .{ tr.x + tr.lean * 0.5, tr.y * 0.45, w * 0.8 }, .{ tr.x + tr.lean, -4, w * 0.6 } };
        // Two boughs, going up and out.
        const h1 = tr.y * (0.3 + 0.3 * bd.hash(ii, 5, 204));
        const h2 = tr.y * (0.5 + 0.3 * bd.hash(ii, 6, 205));
        const reach = 10 + w * 4;
        const side: f32 = if (bd.hash(ii, 7, 206) < 0.5) -1 else 1;
        const b1 = [_][3]f32{ .{ tr.x + tr.lean * 0.4, tr.y - h1, w * 0.34 }, .{ tr.x + side * reach * 0.6, tr.y - h1 - reach * 0.8, w * 0.22 }, .{ tr.x + side * reach, tr.y - h1 - reach * 2, 1.1 } };
        const b2 = [_][3]f32{ .{ tr.x + tr.lean * 0.6, tr.y - h2, w * 0.3 }, .{ tr.x - side * reach * 0.5, tr.y - h2 - reach * 0.7, w * 0.2 }, .{ tr.x - side * reach * 0.8, tr.y - h2 - reach * 1.8, 1.1 } };
        grow(&p, wd, &.{ &b1, &b2, &trunk });
    }

    // Crowns among them, the sun coming through every leaf.
    p.light(sun_x, sun_y, 110, 0.5);
    const gold_m: Mat = .{ .ramp = gold, .set = lit_leaf, .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = k.soft, .filler_tone = -0.16, .jitter = 0.4, .cloud = 0.3, .cloud_scale = 6, .dither = .noise, .lit = 1, .tag = far_tag, .salt = 22 };
    var copper_m = gold_m;
    copper_m.ramp = copper;
    copper_m.salt = 23;
    for ([_][4]f32{ .{ 58, 42, 30, 20 }, .{ 96, 26, 26, 18 }, .{ 152, 34, 28, 20 }, .{ 196, 50, 30, 18 }, .{ 232, 40, 26, 22 }, .{ 18, 34, 26, 24 }, .{ 122, 60, 18, 10 }, .{ 170, 76, 16, 8 }, .{ 84, 70, 16, 9 }, .{ 244, 96, 16, 10 }, .{ 126, 12, 30, 12 }, .{ 180, 16, 24, 12 }, .{ 40, 78, 18, 10 }, .{ 214, 82, 16, 9 }, .{ 70, 12, 26, 12 } }, 0..) |c, i| {
        const m = if (i % 4 == 2) &copper_m else &gold_m;
        foliage(&p, c[0], c[1], c[2], c[3], m, .{ .rad = .{ sun_x, sun_y, 190, if (i % 4 == 2) 0.75 else 0.8, 0.25 } }, 1.0, 430 + @as(u32, @intCast(i)) * 7, null);
    }
    p.light_count = 0;

    // ---- a roe deer on the crest, stopped ----
    p.sprite(141, 108, &.{
        ".......e.e",
        ".......hh.",
        "......hhhw",
        "......hh..",
        ".bbbbbbh..",
        "wbbbbbbb..",
        ".bbbbbbb..",
        ".l.l..l.l.",
        ".l.l..l.l.",
        ".l.l..l.l.",
    }, &.{ .{ .ch = 'b', .color = hide.at(1), .splat = dot }, .{ .ch = 'h', .color = hide.at(1), .splat = dot }, .{ .ch = 'e', .color = hide.at(0), .splat = dot }, .{ .ch = 'l', .color = hide.at(0), .splat = dot }, .{ .ch = 'w', .color = hide.at(3), .splat = dot } });

    // ---- the queules further up: a small one that forks twice, and one leaning over the way ----
    const fork = [_][]const [3]f32{
        &.{ .{ 104, 90, 5 }, .{ 95, 88, 4 }, .{ 90, 77, 3 }, .{ 91, 56, 2.2 }, .{ 88, 36, 1.8 } },
        &.{ .{ 112, 106, 7 }, .{ 104, 90, 5.4 }, .{ 102, 64, 3.8 }, .{ 105, 36, 2.8 }, .{ 102, 8, 2.2 } },
        &.{ .{ 112, 106, 6.4 }, .{ 120, 93, 4.8 }, .{ 119, 70, 3.6 }, .{ 123, 44, 2.6 }, .{ 120, 14, 2 } },
        &.{ .{ 114, 128, 12 }, .{ 108, 117, 9 }, .{ 112, 106, 8 } },
        &.{.{ 111, 106, 11.5 }},
        &.{.{ 104, 90, 7.5 }},
    };
    grow(&p, &back_wood, &fork);
    const leaner = [_][]const [3]f32{
        &.{ .{ 168, 108, 5 }, .{ 166, 84, 4 }, .{ 169, 56, 3 }, .{ 166, 30, 2.5 }, .{ 168, 4, 2 } },
        &.{ .{ 153, 103, 3.8 }, .{ 150, 84, 2.8 }, .{ 153, 62, 2.2 }, .{ 151, 42, 1.8 } },
        &.{ .{ 176, 117, 4.4 }, .{ 184, 98, 3.2 }, .{ 186, 72, 2.4 }, .{ 183, 48, 2 } },
        &.{ .{ 170, 111, 7.5 }, .{ 160, 105, 5.6 }, .{ 151, 103, 4.2 } },
        &.{ .{ 169, 133, 12 }, .{ 173, 121, 8.5 }, .{ 170, 111, 7.6 } },
        &.{.{ 170, 112, 11.5 }},
        &.{.{ 152, 103, 6.4 }},
    };
    grow(&p, &back_wood, &leaner);

    // ---- what grows on the floor behind the left lip: holly, bracken ----
    var holly_m: Mat = .{ .ramp = holly, .set = prickle, .grain = 0.4, .cloud = 0.4, .cloud_scale = 4, .dither = .noise, .lit = 0.4, .tag = near_tag, .bevel = 0.4, .bevel_width = 2, .salt = 61 };
    p.gainBlob(28, 164, 20, 5, -0.3);
    p.blob(27, 152, 15, 11, 0.22, &holly_m, .{ .rad = .{ 34, 144, 24, 0.75, 0.18 } });
    holly_m.bevel = 0.3;
    p.blob(212, 150, 9, 7, 0.22, &holly_m, .{ .rad = .{ 217, 145, 15, 0.7, 0.2 } });
    for (0..22) |i| {
        const ii: i32 = @intCast(i);
        const bx = fi(27 + (bd.hash(ii, 1, 62) - 0.5) * 26);
        const by = fi(152 + (bd.hash(ii, 2, 63) - 0.5) * 18);
        if (p.tagAt(bx, by) == near_tag) p.put(bx, by, berry.at(i % 2), bead);
    }
    const tuft: Mat = .{ .ramp = fern, .set = k.blade, .grain = 0.5, .dither = .noise, .lit = 0.6, .tag = near_tag, .bevel = 0.3, .bevel_width = 1.5, .salt = 66 };
    for ([_][4]f32{ .{ 96, 131, 5, 7 }, .{ 12, 182, 7, 13 }, .{ 198, 140, 5, 8 }, .{ 242, 166, 7, 13 }, .{ 228, 136, 5, 7 }, .{ 50, 144, 5, 8 }, .{ 130, 121, 3, 4 } }, 0..) |c, i| {
        p.gainBlob(c[0], c[1], c[3] * 1.2, c[3] * 0.4, -0.3);
        if (c[3] > 10) {
            fern_f.clump(&p, c[0], c[1], @intFromFloat(c[2]), c[3], 1, 0.62, 700 + @as(u32, @intCast(i)) * 11);
        } else p.blob(c[0], c[1] - c[3] * 0.3, c[3] * 0.8, c[3] * 0.42, 0.3, &tuft, .{ .rad = .{ c[0] + c[3] * 0.5, c[1] - c[3] * 0.7, c[3] * 1.6, 0.8, 0.3 } });
    }

    // ---- stones of the rampart showing through the right bank, and the spring that comes out of them ----
    var block_m = k.smooth(granite);
    block_m.tag = near_tag;
    block_m.bevel = 0.3;
    block_m.bevel_width = 1.3;
    block_m.grain = 0.14;
    block_m.lit = 0.5;
    var moss_m: Mat = .{ .ramp = moss, .set = .one(moss_dot), .grain = 0.3, .cloud = 0.4, .cloud_scale = 4, .dither = .noise, .lit = 0.5, .tag = near_tag, .salt = 65 };
    var joint = k.smooth(dark);
    joint.lit = 0;
    joint.grain = 0;
    joint.tag = near_tag;
    // Three courses of dry stone, the top one half gone, sagging a little as they come towards us.
    for ([_][3]i32{ .{ 186, 207, 0 }, .{ 179, 214, 1 }, .{ 177, 212, 2 } }) |c| {
        var x = c[0];
        while (x < c[1]) : (x += 1) {
            const y0 = 179 + c[2] * 5 + @as(i32, @intFromFloat(@round(ff(x - 176) * 0.2)));
            const run = x - 170 + c[2] * 4 + @as(i32, @intFromFloat(bd.hash(@divFloor(x + c[2] * 4, 9), c[2], 70) * 2));
            const stone = @divFloor(run, 9);
            const tone = 0.5 + (bd.hash(stone, c[2], 71) - 0.5) * 0.26 - ff(c[2]) * 0.05;
            var j: i32 = 0;
            while (j < 5) : (j += 1) {
                if (j == 4 or @mod(run, 9) == 0) {
                    p.dab(x, y0 + j, &joint, 0.3);
                } else p.dab(x, y0 + j, &block_m, tone + @as(f32, if (j == 0) 0.22 else if (j == 3) -0.14 else 0) + @as(f32, if (@mod(run, 9) == 8) 0.1 else 0));
            }
        }
    }
    // Moss along its top and down its joints, and the bank's leaves banked up against its foot.
    for ([_][4]f32{ .{ 183, 184, 5, 2.4 }, .{ 190, 181, 4, 2 }, .{ 198, 183, 5, 2.2 }, .{ 206, 185, 4, 2.4 }, .{ 212, 191, 3.4, 2.6 }, .{ 178, 190, 3, 3.4 }, .{ 201, 190, 2, 2.6 }, .{ 185, 193, 1.8, 2.2 } }) |m| {
        p.blob(m[0], m[1], m[2], m[3], 0.4, &moss_m, .{ .rad = .{ m[0] + 2, m[1] - 2, m[2] * 1.6, 0.66, 0.34 } });
    }
    {
        var x: i32 = 176;
        while (x < 214) : (x += 1) {
            const base = 194 + @as(i32, @intFromFloat(@round(ff(x - 176) * 0.2)));
            var j: i32 = -1;
            while (j < 3) : (j += 1) {
                if (bd.hash(x, j, 72) < 0.62 - 0.2 * ff(j)) p.dab(x, base + j, &litter_near, 0.5 + bd.hash(x, j, 73) * 0.2);
            }
        }
    }
    // The spout in the middle course, the trickle, and the trough it has filled for two thousand years.
    p.rect(190, 189, 195, 191, &block_m, .{ .lin = .{ 190, 0, 0.7, 195, 0, 0.92 } });
    p.rect(191, 191, 194, 192, &joint, .{ .flat = 0.1 });
    p.gainBlob(190, 208, 16, 4, -0.3);
    p.rect(180, 199, 201, 201, &block_m, .{ .flat = 0.92 });
    p.rect(180, 201, 201, 207, &block_m, .{ .lin = .{ 180, 0, 0.44, 201, 0, 0.7 } });
    p.rect(180, 207, 201, 208, &joint, .{ .flat = 0.2 });
    {
        var wx: i32 = 182;
        while (wx < 199) : (wx += 1) p.put(wx, 200, water.first + @as(u8, @intCast(@mod(@divFloor(wx, 2), 4))), k.dash);
        var wy: i32 = 192;
        while (wy < 200) : (wy += 1) p.put(192, wy, water.first + @as(u8, @intCast(@mod(wy, 4))), drop);
    }
    p.blob(182, 206, 4, 2, 0.3, &moss_m, .{ .flat = 0.5 });
    p.blob(199, 204, 3, 3, 0.3, &moss_m, .{ .flat = 0.45 });

    // ---- boulders, each with its cap of moss ----
    var rock_m = k.smooth(granite);
    rock_m.tag = near_tag;
    rock_m.bevel = 0.34;
    rock_m.bevel_width = 1.8;
    rock_m.grain = 0.18;
    rock_m.cloud = 0.2;
    rock_m.cloud_scale = 4;
    rock_m.lit = 0.5;
    for ([_][4]f32{ .{ 104, 216, 12, 7.5 }, .{ 176, 236, 14, 9 }, .{ 112, 151, 5, 3.4 }, .{ 150, 176, 6, 4 } }) |r| {
        p.gainBlob(r[0] - r[2] * 0.7, r[1] + r[3] * 0.9, r[2] * 1.4, r[3] * 0.8, -0.34);
        p.blob(r[0], r[1], r[2], r[3], 0.1, &rock_m, .{ .rad = .{ r[0] + r[2] * 0.6, r[1] - r[3] * 0.7, r[2] * 2, 0.86, 0.2 } });
        p.blob(r[0] - r[2] * 0.25, r[1] - r[3] * 0.55, r[2] * 0.7, r[3] * 0.42, 0.3, &moss_m, .{ .rad = .{ r[0] + r[2] * 0.3, r[1] - r[3], r[2] * 1.4, 0.8, 0.3 } });
    }

    // A root right across the way, worn pale by everything that has stepped on it.
    var worn_wood = root_wood;
    worn_wood.base = 0.44;
    worn_wood.mossy = 0.9;
    const worn = [_][]const [3]f32{
        &.{ .{ 216, 258, 7 }, .{ 190, 250, 6 }, .{ 160, 251, 5 }, .{ 132, 246, 4 }, .{ 106, 249, 3 } },
        &.{ .{ 160, 251, 4 }, .{ 148, 258, 3 } },
    };
    p.gainPoly(&.{ .{ 216, 256 }, .{ 106, 250 }, .{ 106, 254 }, .{ 216, 256 } }, -0.3);
    grow(&p, &worn_wood, &worn);

    // ---- the two great queules ----
    // On the left lip: a trunk that climbs to an elbow, an arm laid along the hedge line, three
    // stems standing on it, and the stub of a fourth.
    const roots_left = [_][]const [3]f32{
        &.{ .{ 72, 166, 13 }, .{ 79, 176, 8 }, .{ 86, 184, 5 }, .{ 93, 189, 2.6 } },
        &.{ .{ 60, 168, 13 }, .{ 57, 180, 8 }, .{ 59, 190, 5 }, .{ 57, 198, 2.6 } },
        &.{ .{ 80, 160, 10 }, .{ 89, 166, 6 }, .{ 96, 173, 3 } },
        &.{ .{ 67, 172, 9 }, .{ 68, 184, 5 }, .{ 71, 193, 2.4 } },
    };
    p.gainBlob(64, 180, 26, 12, -0.26);
    // They lie on the bank and follow it down: a shade beside each, leaves heaped above it.
    for (roots_left) |r| rootShade(&p, r);
    grow(&p, &root_wood, &roots_left);
    for (roots_left, 0..) |r, i| heap(&p, r, &litter_near, 0.6, 740 + @as(u32, @intCast(i)));
    for (roots_left, 0..) |r, i| bury(&p, r, &litter_near, 0.56, 750 + @as(u32, @intCast(i)));
    const candelabra = [_][]const [3]f32{
        &.{ .{ 60, 124, 12 }, .{ 64, 94, 9.5 }, .{ 60, 56, 8 }, .{ 66, 16, 6.5 }, .{ 64, -6, 6 } },
        &.{ .{ 36, 119, 11 }, .{ 30, 88, 8.5 }, .{ 34, 50, 7 }, .{ 28, 10, 5.5 }, .{ 30, -6, 5 } },
        &.{ .{ 14, 121, 10 }, .{ 6, 96, 7.5 }, .{ 8, 60, 6 }, .{ 0, 24, 5 } },
        &.{ .{ 74, 128, 11 }, .{ 86, 119, 7.5 }, .{ 91, 113, 5 } },
        &.{ .{ 70, 130, 21 }, .{ 56, 122, 17 }, .{ 34, 119, 15 }, .{ 14, 121, 13 } },
        &.{ .{ 66, 164, 31 }, .{ 64, 146, 24 }, .{ 70, 130, 21 } },
        &.{.{ 66, 167, 37 }},
        &.{.{ 70, 131, 27 }},
        &.{.{ 60, 123, 17 }},
        &.{.{ 36, 120, 16.5 }},
        &.{.{ 14, 121, 15 }},
    };
    grow(&p, &old_wood, &candelabra);
    // Leaves drifted against its foot.
    {
        var y: i32 = 178;
        while (y < 190) : (y += 1) {
            var x: i32 = 44;
            while (x < 90) : (x += 1) {
                const dx = (ff(x) - 66) / 22;
                const dy = (ff(y) - 185) / 5.5;
                const d = dx * dx + dy * dy;
                if (d < 1 and p.tagAt(x, y) == near_tag and bd.hash(x, y, 780) < (1 - d) * 1.3 + 0.2) p.dab(x, y, &litter_near, 0.5 + bd.hash(x, y, 781) * 0.2);
            }
        }
    }
    // On the right one that lies along its lip like a beast asleep, its head over the bank.
    const roots_right = [_][]const [3]f32{
        &.{ .{ 240, 200, 22 }, .{ 232, 212, 13 }, .{ 224, 221, 7.5 }, .{ 215, 227, 3.6 } },
        &.{ .{ 250, 206, 20 }, .{ 248, 220, 12 }, .{ 243, 231, 6.5 }, .{ 240, 239, 3 } },
        &.{ .{ 226, 191, 15 }, .{ 217, 200, 9 }, .{ 211, 207, 5 }, .{ 207, 212, 2.6 } },
    };
    // It is no fallen log: where it leaves the bank it flares into roots that grip the slope
    // and the old stones.
    p.gainBlob(230, 220, 30, 12, -0.3);
    for (roots_right) |r| rootShade(&p, r);
    grow(&p, &root_wood, &roots_right);
    for (roots_right, 0..) |r, i| heap(&p, r, &litter_near, 0.52, 760 + @as(u32, @intCast(i)));
    for (roots_right, 0..) |r, i| bury(&p, r, &litter_near, 0.5, 770 + @as(u32, @intCast(i)));
    const beast = [_][]const [3]f32{
        &.{ .{ 232, 176, 16 }, .{ 236, 140, 12 }, .{ 232, 90, 9.5 }, .{ 238, 40, 8 }, .{ 234, -6, 7 } },
        &.{ .{ 210, 160, 13 }, .{ 204, 120, 10 }, .{ 207, 70, 7.5 }, .{ 199, 22, 6 }, .{ 201, -6, 5.5 } },
        &.{ .{ 192, 148, 8 }, .{ 186, 118, 6 }, .{ 189, 84, 4.6 }, .{ 183, 52, 3.6 }, .{ 187, 22, 3 } },
        &.{ .{ 186, 148, 10 }, .{ 174, 137, 6.5 }, .{ 168, 132, 3.6 } },
        &.{ .{ 250, 200, 40 }, .{ 230, 181, 34 }, .{ 211, 167, 30 }, .{ 196, 158, 26 } },
        &.{.{ 246, 200, 45 }},
        &.{.{ 192, 156, 31 }},
        &.{.{ 232, 175, 22 }},
        &.{.{ 210, 161, 19 }},
    };
    grow(&p, &old_wood, &beast);
    // Both are alive: twigs on their stems, and on each twig a spray of leaves with the sun in it.
    const twigs = [_][]const [3]f32{
        &.{ .{ 236, 124, 4 }, .{ 246, 112, 2.6 }, .{ 252, 104, 1.6 } },
        &.{ .{ 205, 110, 3.6 }, .{ 195, 100, 2.4 }, .{ 190, 92, 1.5 } },
        &.{ .{ 187, 100, 2.6 }, .{ 179, 92, 1.6 }, .{ 176, 86, 1.2 } },
        &.{ .{ 233, 78, 3.4 }, .{ 222, 66, 2.2 }, .{ 218, 58, 1.4 } },
        &.{ .{ 201, 152, 3 }, .{ 197, 141, 2 }, .{ 195, 133, 1.3 } },
        &.{ .{ 63, 90, 3.6 }, .{ 74, 80, 2.4 }, .{ 80, 72, 1.5 } },
        &.{ .{ 31, 84, 3.4 }, .{ 20, 74, 2.2 }, .{ 15, 66, 1.4 } },
        &.{ .{ 24, 114, 2.6 }, .{ 22, 104, 1.6 } },
    };
    grow(&p, &old_wood, &twigs);
    var sprig = gold_m;
    sprig.tag = near_tag;
    sprig.lit = 0.5;
    sprig.salt = 24;
    for ([_][4]f32{ .{ 251, 102, 9, 6 }, .{ 189, 91, 8, 5.5 }, .{ 175, 85, 6, 4.5 }, .{ 217, 57, 8, 5.5 }, .{ 194, 131, 5, 4 }, .{ 81, 71, 8, 5.5 }, .{ 14, 65, 7, 5 }, .{ 22, 102, 5, 3.6 } }, 0..) |c, i| {
        foliage(&p, c[0], c[1], c[2], c[3], &sprig, .{ .rad = .{ c[0] + c[2] * 0.5, c[1] - c[3] * 0.5, c[2] * 2, 0.95, 0.6 } }, 1.0, 960 + @as(u32, @intCast(i)) * 5, null);
    }
    // Hollows and the scars of lost boughs: what makes them faces.
    var hollow = k.smooth(dark);
    hollow.lit = 0;
    hollow.tag = near_tag;
    hollow.grain = 0;
    p.ellipse(187, 155, 3.2, 4.2, &hollow, .{ .flat = 0.2 });
    p.ellipse(69, 137, 3, 4.4, &hollow, .{ .flat = 0.2 });
    p.ellipse(92, 113, 1.6, 1.6, &hollow, .{ .flat = 0.6 });
    p.ellipse(168, 132, 1.3, 1.3, &hollow, .{ .flat = 0.6 });
    for ([_][2]i32{ .{ 62, 80 }, .{ 32, 70 }, .{ 234, 120 }, .{ 205, 96 }, .{ 233, 64 }, .{ 61, 40 }, .{ 222, 176 }, .{ 44, 122 }, .{ 240, 186 } }) |s| {
        p.sprite(s[0] - 2, s[1] - 1, &.{ "d...d", ".ddd." }, &.{.{ .ch = 'd', .color = bark.at(0), .splat = scar }});
    }

    // Ceps at the foot of the left bank, and a jay on the arm above them.
    const cep_keys = [_]bd.Key{ .{ .ch = 'c', .color = cep.at(0), .splat = dot }, .{ .ch = 'C', .color = cep.at(2), .splat = dot }, .{ .ch = 'h', .color = cep.at(4), .splat = dot }, .{ .ch = 's', .color = hide.at(3), .splat = dot }, .{ .ch = 't', .color = hide.at(2), .splat = dot } };
    p.gainBlob(84, 201, 9, 2.4, -0.34);
    p.sprite(80, 191, &.{
        "..cCCh..",
        ".cCCCChh",
        "cCCCCCCh",
        ".cc..cc.",
        "..tsss..",
        "..tsss..",
        ".ttssss.",
        ".ttssss.",
    }, &cep_keys);
    p.gainBlob(96, 204, 6, 2, -0.34);
    p.sprite(93, 197, &.{
        ".cCCh.",
        "cCCCCh",
        ".c..c.",
        ".tsss.",
        ".tsss.",
    }, &cep_keys);
    p.sprite(73, 200, &.{
        ".cCh.",
        "cCCCh",
        ".tss.",
        ".tss.",
    }, &cep_keys);
    p.sprite(37, 103, &.{
        "..........pppp..",
        ".........pPPPkq.",
        "........ppPPwk..",
        "...pppppppPPp...",
        "..bBbpppPPPPp...",
        ".wBbBwppPPPp....",
        "kkkwwpppPp......",
        "kkk....l..l.....",
    }, &.{ .{ .ch = 'p', .color = jay.at(0), .splat = dot }, .{ .ch = 'P', .color = jay.at(1), .splat = dot }, .{ .ch = 'b', .color = jay.at(2), .splat = dot }, .{ .ch = 'B', .color = jay.at(3), .splat = dot }, .{ .ch = 'k', .color = dark.at(0), .splat = dot }, .{ .ch = 'q', .color = dark.at(1), .splat = dot }, .{ .ch = 'w', .color = hide.at(3), .splat = dot }, .{ .ch = 'l', .color = hide.at(0), .splat = dot } });

    // ---- light and shade over all of it ----
    // Three shafts from the sun, down through the mist and across the path.
    const shafts = [_][4][2]f32{
        .{ .{ 196, 26 }, .{ 208, 18 }, .{ 110, 214 }, .{ 70, 196 } },
        .{ .{ 206, 34 }, .{ 216, 30 }, .{ 168, 236 }, .{ 134, 226 } },
        .{ .{ 190, 16 }, .{ 198, 10 }, .{ 50, 150 }, .{ 26, 132 } },
        .{ .{ 214, 40 }, .{ 222, 38 }, .{ 214, 250 }, .{ 192, 246 } },
    };
    for (shafts, 0..) |s, i| p.gainPoly(&s, if (i == 0) 0.32 else 0.24);
    // Where they land, and the long shadows of the stems between them.
    for ([_][5]f32{ .{ 96, 200, 30, 11, 0.3 }, .{ 150, 228, 30, 10, 0.3 }, .{ 124, 166, 16, 5, 0.26 }, .{ 136, 138, 8, 3, 0.24 }, .{ 44, 146, 12, 4, 0.2 }, .{ 136, 118, 12, 4, 0.3 }, .{ 120, 246, 40, 8, 0.12 } }) |g| p.gainBlob(g[0], g[1], g[2], g[3], g[4]);
    for ([_][4][2]f32{
        .{ .{ 200, 204 }, .{ 196, 212 }, .{ 96, 232 }, .{ 100, 222 } },
        .{ .{ 184, 180 }, .{ 182, 186 }, .{ 96, 184 }, .{ 98, 179 } },
        .{ .{ 172, 150 }, .{ 170, 154 }, .{ 120, 151 }, .{ 121, 148 } },
        .{ .{ 224, 240 }, .{ 220, 252 }, .{ 110, 256 }, .{ 116, 248 } },
    }) |s| p.gainPoly(&s, -0.2);
    for (0..26) |i| {
        const ii: i32 = @intCast(i);
        const dx = 20 + bd.hash(ii, 1, 330) * 200;
        const dy = 126 + bd.hash(ii, 2, 331) * 120;
        const r = 2.5 + bd.hash(ii, 3, 332) * 4;
        p.gainBlob(dx, dy, r * 1.8, r * 0.6, 0.26);
    }
    p.gainBlob(0, 256, 70, 40, -0.3);
    p.gainBlob(256, 256, 70, 44, -0.34);
    p.gainBlob(240, 120, 40, 60, -0.12);
    p.finish();
    // The shafts again as air: a few cells of the mist behind them taken a tone up.
    for (shafts[0..3], 0..) |s, n| {
        const area: bd.Shape = .{ .poly = &s };
        var y: i32 = 6;
        while (y < 150) : (y += 1) {
            var x: i32 = 20;
            while (x < 226) : (x += 1) {
                const tag = p.tagAt(x, y);
                if (tag != mist_tag and tag != far_tag) continue;
                if (!area.has(ff(x) + 0.5, ff(y) + 0.5) or bd.hash(x, y, 310 + @as(u32, @intCast(n))) > 0.3) continue;
                const here = p.colorAt(x, y);
                const up: u8 = if (here >= mist.first and here < mist.first + mist.len) @min(here + 2, mist.first + mist.len - 1) else mist.at(8);
                p.put(x, y, up, k.soft);
                mark(&p, x, y, tag);
            }
        }
    }

    // ---- what is nearest: a limb of the queule we stand under, bracken, the leaves overhead ----
    const near_limb = [_][]const [3]f32{
        &.{ .{ 30, 222, 8 }, .{ 27, 200, 5 }, .{ 30, 182, 3 }, .{ 27, 170, 2 } },
        &.{ .{ -12, 238, 32 }, .{ 20, 226, 28 }, .{ 52, 224, 22 }, .{ 76, 232, 16 }, .{ 92, 242, 9 }, .{ 96, 252, 5 } },
        &.{ .{ 70, 230, 9 }, .{ 80, 218, 5 }, .{ 84, 210, 2.4 } },
        &.{.{ 30, 225, 31 }},
    };
    grow(&p, &black_wood, &near_limb);
    for ([_][3]f32{ .{ 27, 172, 0 }, .{ 31, 180, 1 }, .{ 24, 178, 2 }, .{ 29, 166, 3 }, .{ 33, 173, 4 } }) |l| {
        p.put(fi(l[0]), fi(l[1]), gold.at(2 + @as(usize, @intFromFloat(l[2])) % 3), lit_leaf.ids[@as(usize, @intFromFloat(l[2])) + 1]);
    }
    // Bracken gone rust, in fronds as long as an arm.
    fern_f.clump(&p, 236, 262, 7, 40, 2, 0.4, 800);
    fern_f.clump(&p, 204, 262, 5, 26, 2, 0.3, 820);
    fern_f.clump(&p, 12, 262, 5, 22, 2, 0.26, 840);
    fern_f.clump(&p, 256, 236, 4, 30, 2, 0.46, 860);
    // The crowns overhead, dark against the light, their lowest leaves lit through.
    p.sun = .{ -0.25, 0.95 };
    const canopy: Mat = .{ .ramp = copper, .set = big_leaf, .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = k.tile, .filler_tone = -0.2, .jitter = 0.34, .cloud = 0.4, .cloud_scale = 7, .dither = .noise, .lit = 0, .bevel = 0.5, .bevel_width = 2.6, .tag = near_tag, .salt = 7 };
    const twig = [_][]const [3]f32{
        &.{ .{ 30, -4, 5 }, .{ 44, 14, 3.4 }, .{ 62, 24, 2.2 }, .{ 78, 28, 1.4 } },
        &.{ .{ 44, 14, 2.6 }, .{ 46, 30, 1.8 }, .{ 52, 40, 1.2 } },
        &.{ .{ 256, 20, 5 }, .{ 236, 34, 3.4 }, .{ 222, 52, 2.2 }, .{ 216, 66, 1.4 } },
        &.{ .{ 236, 34, 2.4 }, .{ 222, 36, 1.6 }, .{ 210, 42, 1.2 } },
        &.{ .{ 140, -4, 3.6 }, .{ 132, 10, 2.4 }, .{ 136, 22, 1.4 } },
    };
    grow(&p, &black_wood, &twig);
    for ([_][4]f32{ .{ 22, 2, 44, 14 }, .{ 84, -4, 36, 10 }, .{ 150, -4, 36, 9 }, .{ 246, 4, 32, 20 }, .{ -4, 44, 12, 26 }, .{ 260, 60, 10, 24 } }) |c| {
        p.blob(c[0], c[1], c[2], c[3], 0.34, &canopy, .{ .rad = .{ sun_x, sun_y + 10, 200, 0.46, 0.12 } });
    }
    var spray = canopy;
    spray.bevel = 0.3;
    for ([_][4]f32{ .{ 64, 24, 16, 9 }, .{ 50, 40, 9, 6 }, .{ 80, 30, 9, 5 }, .{ 220, 54, 14, 10 }, .{ 210, 42, 9, 5 }, .{ 136, 20, 10, 6 }, .{ 110, 8, 16, 7 }, .{ 184, 8, 14, 7 }, .{ 10, 26, 14, 9 }, .{ 244, 34, 12, 8 } }, 0..) |c, i| {
        foliage(&p, c[0], c[1], c[2], c[3], &spray, .{ .rad = .{ sun_x, sun_y + 10, 200, 0.6, 0.2 } }, 1.0, 900 + @as(u32, @intCast(i)) * 5, wood2);
    }
    p.sun = light;

    // ---- what moves: leaves coming down through the light, dust in the shafts ----
    for ([_][3]i32{ .{ 128, 30, 13 }, .{ 164, 62, 12 }, .{ 100, 60, 11 }, .{ 144, 82, 10 }, .{ 78, 100, 9 }, .{ 190, 88, 10 }, .{ 118, 12, 12 }, .{ 152, 54, 14 }, .{ 134, 70, 12 }, .{ 226, 70, 12 }, .{ 56, 76, 12 } }, 0..) |tr, n| {
        var i: i32 = 0;
        while (i < tr[2]) : (i += 1) {
            const x = tr[0] - @divFloor(i * 2, 3) + @as(i32, @intFromFloat(@sin(ff(i) * 0.9 + ff(@intCast(n))) * 1.6));
            const y = tr[1] + i * 2;
            if (p.tagAt(x, y) != mist_tag) continue;
            p.put(x, y, fall.first + @as(u8, @intCast(@mod(i + @as(i32, @intCast(n)) * 3, 8))), fall_leaf.ids[@intCast(@mod(i + @as(i32, @intCast(n)), 4))]);
        }
    }
    for (0..70) |i| {
        const ii: i32 = @intCast(i);
        const s = shafts[i % 3];
        const a = bd.hash(ii, 1, 600);
        const b = bd.hash(ii, 2, 601);
        const top = [2]f32{ lerp(s[0][0], s[1][0], b), lerp(s[0][1], s[1][1], b) };
        const bottom = [2]f32{ lerp(s[3][0], s[2][0], b), lerp(s[3][1], s[2][1], b) };
        const x = fi(lerp(top[0], bottom[0], 0.1 + a * 0.6));
        const y = fi(lerp(top[1], bottom[1], 0.1 + a * 0.6));
        if (p.tagAt(x, y) != mist_tag) continue;
        p.put(x, y, mote.first + @as(u8, @intCast(i % 4)), mote_dot);
    }
    return doc;
}

pub fn main(init: std.process.Init) !void {
    try bd.emit(init, "beuvray-queules", make);
}
