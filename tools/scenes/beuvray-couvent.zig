//! `samples/backdrops/beuvray-couvent.glow` (`zig build scene-beuvray-couvent`): the convent of the
//! Cordeliers on Mont Beuvray, in the Morvan, as it may have stood about 1450, on an afternoon
//! late in October. 256 cells a side.
//!
//! Nothing of it is left above the ground of the Pâture du Couvent, and no picture of it is known:
//! this is what a small house of grey friars could have been up there. A long plain church of
//! granite rubble with a flat east end, one traceried window in it, and a shingled flèche for a
//! bell; a cloister on its south side, open towards us over a low wall; two ranges under tile and
//! chestnut shingle, limewash coming off their walls; a kitchen and its chimney; a walled garden
//! with its beds, hives and apple trees; the beech wood all round, and the blue ridges beyond.
//!
//! The buildings are drawn in an oblique projection (`at`): what faces us is square on, what
//! faces south runs away up and to the left. The sun is low behind the left of the picture, so
//! the faces towards us are in shade, those towards the south and the roofs above them are lit,
//! and every shadow falls to the right and a little towards us (`cast`).

const std = @import("std");
const glow = @import("glow");
const bd = @import("backdrops");
const Painter = bd.Painter;
const Mat = bd.Mat;
const Ramp = bd.Ramp;
const Kit = bd.Kit;
const Tone = bd.Tone;

const W = 256;
const H = 256;
const sun_x = 30.0;
const sun_y = 48.0;

// Tags: what a later pass needs to know about a cell.
const far_tag = 1;
const grass_tag = 3;
const tree_tag = 5;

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

/// Where a point of the convent's ground plan stands in the picture: `u` cells across (north is
/// to the right), `t` cells away from us (west), `h` cells up.
fn at(u: f32, t: f32, h: f32) [2]f32 {
    return .{ 12 + u - 0.5 * t, 180 - 0.3 * t - h };
}

/// Where the shadow of something `h` cells above the ground point `pt` falls.
fn cast(pt: [2]f32, h: f32) [2]f32 {
    return .{ pt[0] + 1.0 * h, pt[1] + 0.32 * h };
}

/// A line through a few points, read by its x: a skyline, the foot of the wood.
const Ridge = struct {
    pts: []const [2]f32,
    rough: f32 = 0,
    salt: u32 = 0,

    fn top(r: Ridge, x: f32) f32 {
        var y: f32 = r.pts[r.pts.len - 1][1];
        if (x <= r.pts[0][0]) {
            y = r.pts[0][1];
        } else {
            for (r.pts[0 .. r.pts.len - 1], r.pts[1..]) |a, b| {
                if (x >= a[0] and x < b[0]) {
                    y = lerp(a[1], b[1], (x - a[0]) / (b[0] - a[0]));
                    break;
                }
            }
        }
        if (r.rough == 0) return y;
        return y + r.rough * ((bd.noise(x, 0.5, 9, r.salt) - 0.5) * 2 + (bd.noise(x, 0.5, 3, r.salt + 1) - 0.5));
    }
};

/// A far ridge: its slopes that fall towards the sun, on the left, are lit.
fn hills(p: *Painter, r: Ridge, y_base: i32, m: *const Mat, lit: f32, shade: f32, foot: f32, fade: f32) void {
    var x: i32 = 0;
    while (x < W) : (x += 1) {
        const fx = ff(x) + 0.5;
        const t = r.top(fx);
        var y: i32 = @max(fi(t), 0);
        while (y < y_base) : (y += 1) {
            const fy = ff(y) + 0.5;
            const depth = fy - t;
            const xs = fx - depth * 0.45;
            const fall = r.top(xs - 2.5) - r.top(xs + 2.5);
            const face = sat(0.5 + fall * 0.3 + (bd.noise(fx, fy, 8, r.salt + 9) - 0.5) * 0.24);
            const k = sat(depth / fade);
            p.dab(x, y, m, lerp(lerp(shade, lit, face), foot, k * k));
        }
    }
}

/// A bar of cloud, lit from the left and from under.
fn cloudBar(p: *Painter, cx: f32, cy: f32, w: f32, h: f32, m: *const Mat) void {
    const n: usize = @intFromFloat(@max(w / (h * 2.2), 2));
    const tone: Tone = .{ .lin = .{ cx + w / 2, cy - h * 1.5, 0.2, cx - w / 2, cy + h * 0.6, 0.98 } };
    for (0..n) |i| {
        const u = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(n));
        const bump = 0.5 + 0.7 * bd.hash(@intCast(i), fi(cx), 5);
        const rh = h * bump * (1 - 0.5 * @abs(2 * u - 1));
        p.blob(cx - w / 2 + w * u, cy - rh * 0.6, w / @as(f32, @floatFromInt(n)) * 0.95, rh, 0.3, m, tone);
    }
    p.blob(cx, cy, w / 2, h * 0.3, 0.2, m, tone);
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

/// The cells a shape may touch, kept to the picture.
fn span(area: bd.Shape) [4]i32 {
    const b = area.box();
    return .{ @max(fi(b[0]), 0), @max(fi(b[1]), 0), @min(fi(b[2]) + 1, W), @min(fi(b[3]) + 1, H) };
}

/// A wall whose limewash has come off in places: where the patches fall, the rubble under it.
fn patched(p: *Painter, pts: []const [2]f32, lime: *const Mat, rubble: *const Mat, tone: Tone, bare: f32, salt: u32) void {
    const area: bd.Shape = .{ .poly = pts };
    const b = span(area);
    var y = b[1];
    while (y < b[3]) : (y += 1) {
        var x = b[0];
        while (x < b[2]) : (x += 1) {
            const fx = ff(x) + 0.5;
            const fy = ff(y) + 0.5;
            if (!area.has(fx, fy)) continue;
            const n = bd.noise(fx, fy, 9, salt) * 0.65 + bd.noise(fx, fy, 3.5, salt + 1) * 0.35;
            if (n < bare) p.cell(x, y, rubble, tone.at(fx, fy) - 0.1) else p.cell(x, y, lime, tone.at(fx, fy));
        }
    }
}

/// The bole of an old beech: smooth and silver-grey, turning dark towards the side away from
/// the sun, a warm rim where the sun catches its left edge, moss on its foot. Its outline
/// wanders a little.
fn bole(p: *Painter, area: bd.Shape, bark_m: *const Mat, moss: *const Mat, moss_line: f32, salt: u32) void {
    const b = span(area);
    var y = b[1];
    while (y < b[3]) : (y += 1) {
        var x = b[0];
        while (x < b[2]) : (x += 1) {
            const fy = ff(y) + 0.5;
            const fx = ff(x) + 0.5 + (bd.noise(1.5, fy, 9, salt) - 0.5) * 3.4;
            if (!area.has(fx, fy)) continue;
            // How far in from either edge.
            var dl: f32 = 18;
            var dr: f32 = 18;
            var s: f32 = 1;
            while (s < 18) : (s += 1) {
                if (dl == 18 and !area.has(fx - s, fy)) dl = s;
                if (dr == 18 and !area.has(fx + s, fy)) dr = s;
            }
            const across = dl / (dl + dr);
            const rim: f32 = if (dl <= 1) 0.4 else if (dl <= 2) 0.26 else if (dl <= 3) 0.1 else 0;
            const streak = (bd.noise(fx, fy * 0.14, 2.2, salt + 1) - 0.5) * 0.08;
            const ring = (bd.noise(fx * 0.3, fy, 2.4, salt + 2) - 0.5) * 0.1;
            const mossy = fy > moss_line and bd.noise(fx, fy, 6, salt + 3) + (fy - moss_line) * 0.006 > 0.76;
            if (mossy) p.dab(x, y, moss, 0.3 + (1 - across) * 0.3) else p.dab(x, y, bark_m, lerp(0.7, 0.2, std.math.pow(f32, across, 0.75)) + rim + streak + ring);
            p.tag[@as(usize, @intCast(y)) * W + @as(usize, @intCast(x))] = tree_tag;
        }
    }
}

fn quad(p: *Painter, a: [2]f32, b: [2]f32, c: [2]f32, d: [2]f32, m: *const Mat, tone: Tone) void {
    p.poly(&.{ a, b, c, d }, m, tone);
}

/// What the garden beds are planted with.
const Garden = struct {
    soil: Mat,
    veg: Ramp,
    earth: Ramp,
    straw: Ramp,
    wood: Ramp,
    bits: Ramp,
    head: u8,
    gourd: u8,
    bud: u8,
    tile: u8,
    pix: u8,
    blade: bd.Set,
    leaf: bd.Set,

    /// One bed, on the ground plan: its rows run away from us, four cells apart.
    fn bed(g: *const Garden, p: *Painter, ua: f32, ub: f32, t0: f32, t1: f32, crop: u8, salt: u32) void {
        quad(p, at(ua, t0, 0), at(ub, t0, 0), at(ub, t1, 0), at(ua, t1, 0), &g.soil, .{ .lin = .{ 0, 184, 0.5, 0, 214, 0.36 } });
        var u = ua + 2.5;
        while (u < ub - 1) : (u += 4) {
            var t = t0 + 2;
            while (t < t1 - 1.5) : (t += 3.4) {
                const pt = at(u, t, 0);
                const x = fi(pt[0]);
                const y = fi(pt[1]);
                const h = bd.hash(x, y, salt);
                switch (crop) {
                    // Cabbages, one head to a cell.
                    0 => p.put(x, y, g.veg.at(3 + @as(usize, @intFromFloat(h * 2.9))), g.head),
                    // Leeks.
                    1 => p.put(x, y, g.veg.at(2 + @as(usize, @intFromFloat(h * 2.9))), g.blade.pick(bd.hash(x, y, salt + 1))),
                    // Pumpkins among their leaves.
                    2 => if (h < 0.16) p.put(x, y, g.bits.at(2), g.gourd) else if (h < 0.75) p.put(x, y, g.veg.at(1 + @as(usize, @intFromFloat(h * 3))), g.leaf.pick(bd.hash(x, y, salt + 1))),
                    // Herbs, some of them still in flower.
                    3 => if (h < 0.22) p.put(x, y, g.bits.at(if (h < 0.11) 5 else 6), g.bud) else p.put(x, y, g.veg.at(2 + @as(usize, @intFromFloat(h * 3.4))), g.tile),
                    // Dug over for the winter: the ridges of the spade.
                    4 => p.put(x, y, g.earth.at(3 + @as(usize, @intFromFloat(h * 1.9))), g.tile),
                    // Bean poles, the vines dried on them.
                    else => if (h < 0.34) {
                        p.put(x, y, g.wood.at(3), g.pix);
                        p.put(x, y - 1, g.straw.at(2), g.pix);
                        p.put(x, y - 2, g.wood.at(3), g.pix);
                        p.put(x, y - 3, g.wood.at(4), g.pix);
                    } else if (h < 0.6) p.put(x, y, g.straw.at(1 + @as(usize, @intFromFloat(h * 2))), g.tile),
                }
            }
        }
    }
};

fn make(gpa: std.mem.Allocator) !glow.Document {
    var doc = try bd.newSceneSized(gpa, W, H, 8, "#0b0810");
    errdefer doc.deinit();
    doc.bloom = 0.5;
    var p = Painter.init(&doc);
    const k = try Kit.init(&p, true);
    p.sun = .{ -0.85, -0.5 };

    // ---- colours: every ramp runs from its shadow, cool, to its light, warm ----
    const sky = try p.ramp(&.{ "#3c68a8", "#5482bc", "#789ecc", "#a2bad4", "#ccd0cc", "#ecdcb4", "#ffe8a8", "#fff6d2" });
    const cloud = try p.ramp(&.{ "#8088b0", "#a8a0b8", "#dcb8a4", "#ffd89c", "#fff4d8" });
    const sunr = try p.ramp(&.{ "#ffd878", "#fff0b0", "#fffdf0" });
    const ridge = try p.ramp(&.{ "#3c5688", "#5272a4", "#6e8eba", "#92aaca", "#b8c6d2", "#dcd8cc" });
    const hill = try p.ramp(&.{ "#283a5e", "#3a5072", "#526880", "#74807a", "#a4986c", "#d0b870" });
    const copper = try p.ramp(&.{ "#1c0c12", "#3a1410", "#662410", "#9c4014", "#cc6a1c", "#f0a030", "#ffd468" });
    const gold = try p.ramp(&.{ "#1e160a", "#42300c", "#745210", "#ac8018", "#deb02c", "#ffe060", "#fff8a8" });
    const green = try p.ramp(&.{ "#0c1812", "#162e1a", "#2a4c20", "#4a702a", "#7a9836", "#b8c050" });
    const bark = try p.ramp(&.{ "#121018", "#24222c", "#3e3c48", "#62626a", "#929088", "#d8c8a0", "#ffe6b0" });
    const stone = try p.ramp(&.{ "#1a1626", "#2e2a40", "#4a4458", "#6e6470", "#988a84", "#c8b498", "#f0dcb0", "#fff2d0" });
    const lime = try p.ramp(&.{ "#35324c", "#57546c", "#84808e", "#b4aaa6", "#e2d4ba", "#fff2d4" });
    const shingle = try p.ramp(&.{ "#18121c", "#2c2028", "#463038", "#6a4a40", "#96704c", "#c89c60", "#f0cc88" });
    const tile = try p.ramp(&.{ "#221018", "#42181c", "#6e2a22", "#9c4628", "#c86c34", "#f0a050" });
    const turf = try p.ramp(&.{ "#0c1a28", "#14323e", "#1e4e3e", "#3c6c36", "#7a923a", "#baae46", "#f0d86c" });
    const sere = try p.ramp(&.{ "#1c1a14", "#3a3018", "#66521e", "#96802c", "#c8ac44", "#f0d870" });
    const earth = try p.ramp(&.{ "#1c1218", "#382218", "#5c3a22", "#8a5e36", "#bc8c54", "#ecc484" });
    const veg = try p.ramp(&.{ "#0e2420", "#1a4030", "#2c6444", "#4c8c58", "#84b46c", "#c4dc90" });
    const wood = try p.ramp(&.{ "#170c10", "#341a14", "#5e3018", "#925226", "#cc8840", "#ffcc80" });
    const warm = try p.ramp(&.{ "#40180c", "#903c10", "#dc7820", "#ffc04c", "#fff2a8" });
    const dark = try p.ramp(&.{ "#06050c", "#0e0a18", "#1a1428" });
    const habit = try p.ramp(&.{ "#1c1a24", "#38363e", "#5a585e", "#8c8880", "#c4bca8" });
    const straw = try p.ramp(&.{ "#3c2810", "#6c4c18", "#a47c28", "#d8b048", "#fce488" });
    const mist = try p.ramp(&.{ "#5c4c3c", "#80694a", "#a8895c", "#d0b078", "#f4dca0" });
    // skin, rope, pumpkin, apple, glass blue, flower violet, flower yellow, glass red
    const bits = try p.ramp(&.{ "#e8b088", "#f4ecd0", "#f08420", "#e03424", "#2c4ca0", "#a060d0", "#ffe060", "#a02030" });
    const smoke = try p.ramp(&.{ "#ecd4a4", "#d8c098", "#c4ac8c", "#d4bc94" });
    try doc.cycles.append(gpa, .{ .from = smoke.first, .to = smoke.first + smoke.len - 1, .ms = 260, .mode = .forward, .smooth = true });
    const candle = try p.ramp(&.{ "#ff9c30", "#ffc050", "#ffe488", "#ffb040" });
    try doc.cycles.append(gpa, .{ .from = candle.first, .to = candle.first + candle.len - 1, .ms = 170, .mode = .pingpong, .smooth = true });
    const flut = try p.ramp(&.{ "#ffe070", "#f0a030", "#b85418", "#e88c28" });
    try doc.cycles.append(gpa, .{ .from = flut.first, .to = flut.first + flut.len - 1, .ms = 230, .mode = .forward, .smooth = true });

    // ---- splats of this scene's own ----
    const sun_dot = try p.add(.{ .name = "sun", .shape = bd.disc, .size = 1.2, .core = 0.5, .power = 1.5, .glow = 0.5, .body = 1, .weight = 6 });
    const aura = try p.add(.{ .name = "aura", .shape = bd.disc, .size = 15, .core = 0, .power = 2.6, .glow = 0.34, .body = 0 });
    const ink = try p.add(.{ .name = "ink", .shape = bd.square, .size = 0.54, .core = 0.92, .power = 1.0, .glow = 0, .body = 1, .weight = 60 });
    const crag_shape = try p.shape("crag", &.{ .{ .x = -1, .y = -0.5 }, .{ .x = -0.2, .y = -1 }, .{ .x = 0.9, .y = -0.6 }, .{ .x = 1, .y = 0.4 }, .{ .x = 0.3, .y = 1 }, .{ .x = -0.8, .y = 0.7 } }, 0.1);
    const crag = try p.turned(.{ .name = "crag", .shape = crag_shape, .size = 1.75, .stretch = 0.8, .core = 0.78, .power = 1.2, .glow = 0, .body = 1, .dy = 0.5 }, 4, -24, 24);
    const big_leaf = try p.turned(.{ .name = "big leaf", .shape = k.leaf_shape, .size = 1.9, .core = 0.5, .power = 1.4, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 }, 8, -80, 80);
    const wisp = try p.add(.{ .name = "wisp", .shape = bd.disc, .size = 1.5, .core = 0.2, .power = 1.6, .glow = 0.06, .body = 0.8 });
    const head = try p.add(.{ .name = "cabbage", .shape = bd.disc, .size = 0.78, .core = 0.5, .power = 1.3, .glow = 0, .body = 1, .weight = 5 });
    const gourd = try p.add(.{ .name = "pumpkin", .shape = bd.disc, .size = 0.8, .stretch = 0.8, .core = 0.6, .power = 1.3, .glow = 0.12, .body = 1, .weight = 12 });
    const bud = try p.add(.{ .name = "bud", .shape = bd.disc, .size = 0.45, .core = 0.6, .power = 1.3, .glow = 0.2, .body = 1, .weight = 12 });
    const flake = try p.turned(.{ .name = "falling leaf", .shape = k.leaf_shape, .size = 0.8, .core = 0.5, .power = 1.3, .glow = 0.22, .body = 1, .weight = 14 }, 4, -70, 70);
    const litter = try p.turned(.{ .name = "fallen leaf", .shape = k.leaf_shape, .size = 0.8, .core = 0.5, .power = 1.3, .glow = 0, .body = 1, .weight = 6 }, 4, -80, 80);
    const frond = try p.turned(.{ .name = "frond", .shape = k.leaf_shape, .size = 0.9, .stretch = 3.0, .core = 0.45, .power = 1.3, .glow = 0, .body = 1, .dy = -0.8, .weight = 2 }, 5, -52, 52);
    const wing_shape = try p.shape("wings", &.{ .{ .x = 0, .y = -0.25 }, .{ .x = 1, .y = -0.7 }, .{ .x = 0.85, .y = -0.35 }, .{ .x = 0, .y = 0.35 }, .{ .x = -0.85, .y = -0.35 }, .{ .x = -1, .y = -0.7 } }, 0.2);
    const rook = try p.turned(.{ .name = "rook", .shape = wing_shape, .size = 1.3, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 60 }, 3, -16, 16);
    const crocus = try p.add(.{ .name = "crocus", .shape = bd.star, .size = 0.7, .core = 0.5, .power = 1.3, .glow = 0.2, .body = 1, .weight = 12 });
    const crane = try p.turned(.{ .name = "crane", .shape = wing_shape, .size = 0.9, .core = 0.8, .power = 1.2, .glow = 0, .body = 1, .weight = 40 }, 2, -8, 8);
    var fine: bd.Set = .{ .n = k.blade.n };
    for (k.blade.ids[0..k.blade.n], 0..) |id, i| {
        var blade = doc.splats.items[id];
        blade.size = 0.85;
        blade.stretch = 1.3;
        fine.ids[i] = try p.add(blade);
    }

    // ---- surfaces ----
    const line_dark = k.flat(dark);
    var rubble = k.cobbles(stone);
    rubble.jitter = 0.16;
    rubble.fill = .all;
    rubble.filler = k.tile;
    rubble.filler_tone = -0.12;
    var cut = k.smooth(stone);
    cut.grain = 0.1;
    var lime_m = k.smooth(lime);
    lime_m.cloud = 0.16;
    lime_m.cloud_scale = 6;
    var shingle_m = k.shingles(shingle);
    shingle_m.cloud = 0.22;
    shingle_m.cloud_scale = 7;
    var tile_m = k.shingles(tile);
    tile_m.cloud = 0.2;
    tile_m.cloud_scale = 6;
    var ridge_cap = k.smooth(shingle);
    ridge_cap.lit = 0;
    var timber = k.smooth(wood);
    timber.lit = 0;
    const glass = k.panes(warm);

    // ---- the sky: strokes, paler and warmer towards the sun, and bars of cloud ----
    p.light(sun_x, sun_y, 120, 0.24);
    var sky_m = k.strokes(sky);
    sky_m.tag = far_tag;
    sky_m.lit = 1;
    p.rect(0, 0, W, 112, &sky_m, .{ .lin = .{ 250, 0, 0.0, 40, 104, 0.8 } });
    const cloud_m: Mat = .{ .ramp = cloud, .set = .one(k.soft), .lit = 1, .cloud = 0.2, .cloud_scale = 5, .dither = .noise, .tag = far_tag };
    for ([_][4]f32{ .{ 150, 30, 62, 4 }, .{ 92, 20, 40, 3 }, .{ 112, 52, 46, 2.4 }, .{ 72, 38, 30, 2 }, .{ 178, 56, 36, 2 }, .{ 30, 16, 36, 2.6 }, .{ 136, 44, 20, 1.6 } }) |c| {
        cloudBar(&p, c[0], c[1], c[2], c[3], &cloud_m);
    }
    p.light_count = 0;
    const sun_m: Mat = .{ .ramp = sunr, .set = .one(sun_dot), .lit = 0, .dither = .noise, .tag = far_tag };
    p.ellipse(sun_x, sun_y, 6, 6, &sun_m, .{ .rad = .{ sun_x, sun_y, 6, 1.0, 0.5 } });
    p.put(fi(sun_x), fi(sun_y) - 5, sunr.at(1), aura);
    p.put(fi(sun_x) - 6, fi(sun_y) + 2, sunr.at(0), aura);
    p.put(fi(sun_x) + 6, fi(sun_y) + 2, sunr.at(0), aura);

    // ---- the Morvan, far off: three ridges, each darker and nearer, haze in the folds ----
    p.light(sun_x, sun_y + 20, 120, 0.3);
    var ridge_m = k.smooth(ridge);
    ridge_m.tag = far_tag;
    ridge_m.lit = 0.6;
    ridge_m.grain = 0;
    ridge_m.dither = .none;
    hills(&p, .{ .pts = &.{ .{ 0, 70 }, .{ 40, 66 }, .{ 88, 62 }, .{ 124, 65 }, .{ 150, 61 }, .{ 190, 59 }, .{ 256, 64 } }, .rough = 1.2, .salt = 3 }, 100, &ridge_m, 0.94, 0.8, 0.96, 14);
    hills(&p, .{ .pts = &.{ .{ 0, 77 }, .{ 50, 72 }, .{ 100, 74 }, .{ 136, 69 }, .{ 170, 71 }, .{ 200, 74 }, .{ 256, 69 } }, .rough = 1.6, .salt = 13 }, 104, &ridge_m, 0.7, 0.5, 0.78, 12);
    var hill_m = k.smooth(hill);
    hill_m.tag = far_tag;
    hill_m.lit = 0.6;
    hill_m.dither = .noise;
    hills(&p, .{ .pts = &.{ .{ 0, 84 }, .{ 60, 79 }, .{ 106, 82 }, .{ 140, 76 }, .{ 176, 78 }, .{ 220, 81 }, .{ 256, 76 } }, .rough = 2, .salt = 23 }, 112, &hill_m, 0.8, 0.3, 0.56, 22);
    p.light_count = 0;

    // ---- the beech wood round the clearing ----
    // Its skyline dips in the middle, where the ground falls away behind the convent, and its
    // foot comes nearer on either side.
    const ring: Ridge = .{ .pts = &.{ .{ 0, 58 }, .{ 30, 62 }, .{ 58, 74 }, .{ 90, 83 }, .{ 130, 86 }, .{ 170, 84 }, .{ 200, 77 }, .{ 225, 64 }, .{ 256, 52 } }, .rough = 3, .salt = 41 };
    const foot: Ridge = .{ .pts = &.{ .{ 0, 143 }, .{ 24, 137 }, .{ 50, 131 }, .{ 120, 128 }, .{ 190, 130 }, .{ 215, 138 }, .{ 235, 150 }, .{ 256, 156 } } };
    p.light(sun_x, sun_y + 14, 120, 0.7);
    var copper_m = k.leaves(copper);
    copper_m.tag = far_tag;
    copper_m.bevel = 0.2;
    copper_m.bevel_width = 1.5;
    var gold_m = copper_m;
    gold_m.ramp = gold;
    gold_m.salt = 5;
    var green_m = copper_m;
    green_m.ramp = green;
    green_m.salt = 9;
    const leaf_mats = [3]*const Mat{ &copper_m, &gold_m, &green_m };
    {
        var x: i32 = 0;
        while (x < W) : (x += 1) {
            const fx = ff(x) + 0.5;
            const top = ring.top(fx);
            const base = foot.top(fx);
            var y: i32 = fi(top);
            while (ff(y) < base + 2) : (y += 1) {
                const fy = ff(y) + 0.5;
                const f = sat((fy - top) / (base - top));
                const n = bd.noise(fx, fy * 1.3, 10, 21);
                const which: usize = if (n < 0.44) 0 else if (n < 0.72) 1 else 2;
                p.cell(x, y, leaf_mats[which], 0.62 - f * f * 0.56 + (bd.noise(fx, fy, 5, 22) - 0.5) * 0.4);
            }
        }
    }
    // The trunks at its edge, grey and straight, lit down one side.
    var trunk_m = k.smooth(bark);
    trunk_m.tag = far_tag;
    trunk_m.lit = 0.3;
    for (0..40) |i| {
        const ii: i32 = @intCast(i);
        const x = bd.hash(ii, 1, 140) * 256;
        const side = 1 + 0.9 * @abs(x - 128) / 128;
        const base = foot.top(x) + 1;
        const h = (5 + bd.hash(ii, 2, 141) * 6) * side;
        const lean = (bd.hash(ii, 3, 142) - 0.5) * 3;
        p.line(x, base, x + lean, base - h, 0.6 + side * 0.4, &trunk_m, .{ .lin = .{ x, base, 0.2, x, base - h, 0.4 } });
    }
    // Crowns, row behind row, each lit from the upper left.
    for (0..3) |band| {
        for (0..30) |i| {
            const ii: i32 = @intCast(i);
            const bi: i32 = @intCast(band);
            const x = bd.hash(ii, bi, 150) * 268 - 6;
            const side = 1 + 0.9 * @abs(x - 128) / 128;
            const top = ring.top(x);
            const base = foot.top(x);
            const rx = (4.2 + 2.6 * bd.hash(ii, bi, 151)) * side;
            const ry = rx * 0.85;
            const cy = top + 2 + @max(base - top - 16 * side, 4) * (@as(f32, @floatFromInt(band)) + bd.hash(ii, bi, 152)) / 3.3;
            const h = bd.hash(ii, bi, 153);
            const which: usize = if (h < 0.46) 0 else if (h < 0.78) 1 else 2;
            p.blob(x, cy, rx, ry, 0.35, leaf_mats[which], .{ .rad = .{ x - rx * 0.7, cy - ry * 0.7, rx * 2.1, 0.86, 0.14 } });
        }
    }
    p.light_count = 0;
    // Mist where the wood meets the grass, and the sun coming through it in shafts.
    veil(&p, 128, 127, 140, 7, mist, 0.7, wisp, 0.5, 300);
    veil(&p, 40, 126, 48, 15, mist, 1.0, wisp, 0.46, 301);
    veil(&p, 232, 142, 30, 10, mist, 0.7, wisp, 0.44, 302);
    p.gainPoly(&.{ .{ sun_x + 4, sun_y + 6 }, .{ 62, 134 }, .{ 84, 132 } }, 0.24);
    p.gainPoly(&.{ .{ sun_x + 6, sun_y + 4 }, .{ 104, 130 }, .{ 124, 128 } }, 0.18);
    p.gainPoly(&.{ .{ sun_x, sun_y + 6 }, .{ 30, 140 }, .{ 46, 138 } }, 0.22);
    p.gainPoly(&.{ .{ sun_x + 6, sun_y + 2 }, .{ 150, 116 }, .{ 164, 112 } }, 0.12);
    p.finish();

    // ---- the clearing: grazed short, gone to straw in patches ----
    var grass = k.grass(turf);
    grass.tag = grass_tag;
    grass.grain = 0.2;
    grass.cloud = 0.3;
    grass.cloud_scale = 14;
    var tuft = grass;
    tuft.set = fine;
    var lawn = k.smooth(turf);
    lawn.tag = grass_tag;
    lawn.grain = 0.16;
    lawn.cloud = 0.3;
    lawn.cloud_scale = 14;
    lawn.dither = .noise;
    var sere_m = lawn;
    sere_m.ramp = sere;
    {
        var y: i32 = 124;
        while (y < H) : (y += 1) {
            var x: i32 = 0;
            while (x < W) : (x += 1) {
                const fx = ff(x) + 0.5;
                const fy = ff(y) + 0.5;
                if (fy < foot.top(fx)) continue;
                const near = fy > 226 + (bd.noise(fx, fy, 12, 71) - 0.5) * 10;
                const dry = bd.noise(fx, fy * 1.8, 12, 73) > 0.6 and (fx < 190 or fy > 192);
                const tone = lerp(0.84, 0.62, sat((fy - 128) / 128));
                if (near) p.cell(x, y, &grass, tone) else if (bd.hash(x, y, 74) < 0.1) p.cell(x, y, &tuft, tone + 0.1) else p.cell(x, y, if (dry) &sere_m else &lawn, tone);
            }
        }
    }

    // ---- the church: its south wall and the roof over it run away from us ----
    // Rubble, the limewash long gone from most of it; buttresses of cut stone, lancets between.
    patched(&p, &.{ at(150, 0, 0), at(150, 0, 30), at(150, 128, 30), at(150, 128, 0) }, &lime_m, &rubble, .{ .lin = .{ 162, 0, 0.92, 98, 0, 0.72 } }, 0.62, 400);
    quad(&p, at(150, 0, 30), at(150, 128, 30), at(150, 128, 27.4), at(150, 0, 27.4), &cut, .{ .flat = 0.34 });
    for ([_]f32{ 12, 36, 60, 84 }) |t| {
        const b = at(150, t, 0);
        const x = fi(b[0]);
        var y = fi(b[1] - 27);
        while (y < fi(b[1] - 18)) : (y += 1) {
            p.put(x, y, dark.at(1), ink);
            p.put(x - 1, y, dark.at(2), ink);
            p.put(x + 1, y, stone.at(7), k.pix);
        }
        p.put(x, fi(b[1] - 28), dark.at(1), ink);
        p.put(x + 1, fi(b[1] - 28), stone.at(6), k.pix);
        p.put(x - 1, fi(b[1] - 18), stone.at(7), k.pix);
        p.put(x, fi(b[1] - 18), stone.at(7), k.pix);
    }
    for ([_]f32{ 24, 48, 72, 96 }) |t| {
        // A buttress: its south face lit, its east face towards us in shade, and what it throws.
        quad(&p, at(147, t, 0), at(147, t, 25), at(147, t + 5, 26.5), at(147, t + 5, 0), &cut, .{ .flat = 0.96 });
        quad(&p, at(147, t, 0), at(147, t, 25), at(150, t, 27), at(150, t, 0), &cut, .{ .flat = 0.4 });
        p.gainPoly(&.{ at(150.5, t, 0), at(150.5, t, 22), at(150.5, t - 9, 12), at(150.5, t - 9, 0) }, -0.3);
    }
    var roof_lit = shingle_m;
    roof_lit.bevel = 0.2;
    quad(&p, at(148.6, -1.5, 29.4), at(167, -1.5, 54), at(167, 128, 54), at(148.6, 128, 29.4), &roof_lit, .{ .lin = .{ 162, 150, 0.96, 100, 96, 0.76 } });
    // Moss on the north-facing courses, and the ridge.
    for ([_][3]f32{ .{ 148, 132, 5 }, .{ 128, 118, 4 }, .{ 156, 140, 3 } }) |c| p.gainBlob(c[0], c[1], c[2] * 1.6, c[2], -0.16);
    p.line(at(167, -1.5, 54.4)[0], at(167, -1.5, 54.4)[1], at(167, 128, 54.4)[0], at(167, 128, 54.4)[1], 1.0, &ridge_cap, .{ .flat = 1.0 });

    // The flèche astride the ridge: a square of shingles with a louvre for the bell, and a spire.
    {
        const c = at(167, 34, 54);
        const cx = c[0];
        const cy = c[1];
        var fleche = k.smooth(shingle);
        fleche.lit = 0;
        fleche.grain = 0.12;
        p.poly(&.{ .{ cx - 3.5, cy + 2 }, .{ cx - 3.5, cy - 8 }, .{ cx + 3.5, cy - 8 }, .{ cx + 3.5, cy + 4 } }, &fleche, .{ .lin = .{ cx - 3.5, 0, 0.9, cx + 3.5, 0, 0.26 } });
        p.put(fi(cx - 2), fi(cy - 5), dark.at(1), ink);
        p.put(fi(cx - 2), fi(cy - 4), dark.at(1), ink);
        p.put(fi(cx + 1), fi(cy - 5), dark.at(0), ink);
        p.put(fi(cx + 1), fi(cy - 4), dark.at(0), ink);
        p.poly(&.{ .{ cx - 5, cy - 7.5 }, .{ cx + 5, cy - 7.5 }, .{ cx + 0.6, cy - 31 }, .{ cx - 0.6, cy - 31 } }, &fleche, .{ .lin = .{ cx - 2.2, 0, 0.98, cx + 1.6, 0, 0.2 } });
        p.rect(fi(cx), fi(cy) - 37, fi(cx) + 1, fi(cy) - 30, &line_dark, .{ .flat = 0.9 });
        p.rect(fi(cx) - 1, fi(cy) - 35, fi(cx) + 2, fi(cy) - 34, &line_dark, .{ .flat = 0.9 });
    }

    // ---- the west range, behind the cloister: the dorter over the chapter room ----
    patched(&p, &.{ at(46, 104, 0), at(46, 104, 26), at(150, 104, 26), at(150, 104, 0) }, &lime_m, &rubble, .{ .lin = .{ 0, 122, 0.5, 0, 149, 0.4 } }, 0.3, 410);
    {
        var wx: i32 = 60;
        while (wx < 108) : (wx += 7) {
            p.rect(wx, 125, wx + 2, 128, &line_dark, .{ .flat = 0.6 });
            p.rect(wx, 128, wx + 2, 129, &cut, .{ .flat = 0.7 });
        }
    }
    // Its roof slopes towards us: the same courses of shingle as the church, out of the sun but
    // for their upper edge.
    var roof_west = shingle_m;
    roof_west.jitter = 0.36;
    quad(&p, at(44.5, 103, 25.4), at(152.4, 103, 25.4), at(158.6, 114, 40), at(44.5, 114, 40), &roof_west, .{ .lin = .{ 0, 123.4, 0.5, 0, 106, 0.68 } });
    p.gainShape(.{ .rect = .{ 0, 105.6, 113, 107.6 } }, 0.2);
    p.gainShape(.{ .rect = .{ 0, 123, 112, 124.6 } }, -0.2);
    p.line(at(44.5, 114, 40.4)[0], at(44.5, 114, 40.4)[1], at(157, 114, 40.4)[0], at(157, 114, 40.4)[1], 1.0, &ridge_cap, .{ .flat = 1.0 });
    // The valley where it runs into the church's roof.
    p.line(at(151.6, 104, 26)[0], at(151.6, 104, 26)[1], at(158.2, 114, 39)[0], at(158.2, 114, 39)[1], 1.0, &ridge_cap, .{ .flat = 0.1 });
    for ([_]i32{ 66, 83, 100 }) |dx| {
        p.rect(dx, 112, dx + 4, 117, &lime_m, .{ .flat = 0.5 });
        p.rect(dx + 1, 113, dx + 3, 116, &line_dark, .{ .flat = 0.6 });
        p.poly(&.{ .{ ff(dx) - 1, 112.5 }, .{ ff(dx) + 5, 112.5 }, .{ ff(dx) + 2, 108.5 } }, &ridge_cap, .{ .lin = .{ ff(dx) - 1, 0, 0.9, ff(dx) + 5, 0, 0.4 } });
    }
    p.rect(91, 98, 92, 106, &cut, .{ .flat = 0.94 });
    p.rect(92, 98, 94, 106, &cut, .{ .flat = 0.36 });
    p.rect(90, 97, 95, 98, &cut, .{ .flat = 0.6 });

    // ---- the cloister: a walk under a lean-to on three sides, the garth open to us ----
    // The west walk, against the range: a lean-to roof, and under it a row of round arches on
    // pale piers, the walk dark behind them.
    quad(&p, at(72, 104, 16), at(150, 104, 16), at(150, 95.5, 10.6), at(72, 95.5, 10.6), &tile_m, .{ .lin = .{ 0, 133, 0.7, 0, 140, 0.56 } });
    {
        var y: i32 = 140;
        while (y < 152) : (y += 1) {
            var x: i32 = 36;
            while (x < 114) : (x += 1) {
                const bay = @mod(x - 72, 7);
                const pier = x < 72 or bay < 2;
                const open = !pier and y >= 141 and y < 148 and (y > 141 or (bay >= 3 and bay <= 5));
                if (open) {
                    p.put(x, y, if (y > 145) dark.at(2) else dark.at(1), ink);
                } else {
                    p.dab(x, y, &lime_m, if (y == 140) 0.5 else if (y >= 148) 0.56 else if (pier) 0.76 else 0.6);
                }
            }
        }
    }
    // The garth: a square of grass in the sun, quartered by two paths, a well where they cross.
    var garth_m = lawn;
    garth_m.cloud = 0.1;
    garth_m.grain = 0.1;
    quad(&p, at(80, 25, 0), at(142, 25, 0), at(142, 96, 0), at(80, 96, 0), &garth_m, .{ .flat = 0.82 });
    var dirt = k.smooth(earth);
    dirt.cloud = 0.3;
    dirt.cloud_scale = 6;
    dirt.grain = 0.14;
    dirt.dither = .noise;
    p.line(at(111, 25, 0)[0], at(111, 25, 0)[1], at(111, 96, 0)[0], at(111, 96, 0)[1], 2.2, &dirt, .{ .flat = 0.92 });
    p.line(at(80, 60, 0)[0], at(80, 60, 0)[1], at(142, 60, 0)[0], at(142, 60, 0)[1], 2.0, &dirt, .{ .flat = 0.92 });
    // The north walk, against the church: its roof and its arcade are in the sun.
    var walk_roof = tile_m;
    walk_roof.bevel = 0.2;
    quad(&p, at(150, 25, 16), at(150, 96, 16), at(141.4, 96, 10), at(141.4, 25, 10), &walk_roof, .{ .lin = .{ 150, 0, 0.92, 106, 0, 0.74 } });
    {
        var x: i32 = 105;
        while (x < 142) : (x += 1) {
            const fx = ff(x) + 0.5;
            const t = 25 + (141.5 - fx) * 2;
            if (t < 25 or t > 96) continue;
            const yb = 180 - 0.3 * t;
            var y = fi(yb - 10);
            while (ff(y) + 0.5 < yb) : (y += 1) {
                const h = yb - (ff(y) + 0.5);
                const bay = @mod(t - 25, 12);
                const open = bay > 3.4 and h > 2.4 and h < 8.4 and (h < 7.2 or (bay > 5.6 and bay < 9.8));
                if (open) p.put(x, y, if (h < 4.6) stone.at(3) else stone.at(1), ink) else p.dab(x, y, &cut, if (h > 8.4) 0.8 else 0.96);
            }
        }
    }
    // The south walk: only its roof shows, in the shade of the range it leans on.
    quad(&p, at(72, 25, 16), at(72, 96, 16), at(80, 96, 10), at(80, 25, 10), &tile_m, .{ .flat = 0.36 });
    p.gainPoly(&.{ at(80, 25, 0), at(80, 96, 0), .{ at(80, 96, 0)[0] + 6, at(80, 96, 0)[1] }, .{ at(80, 25, 0)[0] + 6, at(80, 25, 0)[1] } }, -0.3);
    // The well: a kerb of granite, two posts, a little roof.
    {
        const c = at(111, 60, 0);
        const x = fi(c[0]);
        const y = fi(c[1]);
        p.gainBlob(ff(x) + 7, ff(y) + 2, 7, 1.8, -0.34);
        p.rect(x - 3, y - 2, x + 4, y + 1, &cut, .{ .lin = .{ ff(x - 3), 0, 0.98, ff(x + 4), 0, 0.44 } });
        p.rect(x - 2, y - 2, x + 3, y - 1, &line_dark, .{ .flat = 0.5 });
        p.rect(x - 3, y - 8, x - 2, y - 2, &timber, .{ .flat = 0.5 });
        p.rect(x + 3, y - 8, x + 4, y - 2, &timber, .{ .flat = 0.2 });
        var well_roof = k.smooth(tile);
        well_roof.lit = 0;
        p.poly(&.{ .{ ff(x) - 4.5, ff(y) - 7.5 }, .{ ff(x) + 5.5, ff(y) - 7.5 }, .{ ff(x) + 0.5, ff(y) - 12.5 } }, &well_roof, .{ .lin = .{ ff(x) - 2, 0, 0.8, ff(x) + 3, 0, 0.2 } });
        p.put(x, y - 4, wood.at(4), k.pix);
        p.put(x, y - 5, dark.at(2), ink);
        p.put(x, y - 6, dark.at(2), ink);
    }

    // ---- the south range: the frater, its gable towards us, and the kitchen against its side ----
    patched(&p, &.{ at(46, 25, 0), at(46, 25, 22), at(46, 104, 22), at(46, 124, 26), at(46, 124, 0) }, &lime_m, &rubble, .{ .lin = .{ 46, 0, 0.98, 0, 0, 0.8 } }, 0.3, 420);
    p.poly(&.{ at(46, 104, 25.6), at(46, 114, 40), at(46, 124, 25.6) }, &lime_m, .{ .flat = 0.86 });
    for ([_]f32{ 66, 80, 94 }) |t| {
        const b = at(46, t, 0);
        const x = fi(b[0]);
        const y = fi(b[1]);
        p.rect(x - 1, y - 14, x + 1, y - 9, &line_dark, .{ .flat = 0.7 });
        p.put(x - 1, y - 9, stone.at(7), k.pix);
        p.put(x, y - 9, stone.at(7), k.pix);
        p.put(x + 1, y - 13, wood.at(3), k.pix);
        p.put(x + 1, y - 12, wood.at(4), k.pix);
        p.put(x + 1, y - 11, wood.at(3), k.pix);
        p.put(x + 1, y - 10, wood.at(4), k.pix);
    }
    var tile_lit = tile_m;
    tile_lit.bevel = 0.2;
    quad(&p, at(44.6, 23.5, 21.4), at(59, 23.5, 38), at(59, 104, 38), at(44.6, 104, 21.4), &tile_lit, .{ .lin = .{ 52, 150, 0.94, 14, 118, 0.7 } });
    p.line(at(59, 23.5, 38.4)[0], at(59, 23.5, 38.4)[1], at(59, 104, 38.4)[0], at(59, 104, 38.4)[1], 1.0, &ridge_cap, .{ .flat = 1.0 });
    // The kitchen: a lean-to against the range, and the one great chimney of the house.
    patched(&p, &.{ at(30, 30, 0), at(30, 30, 12), at(30, 56, 12), at(30, 56, 0) }, &lime_m, &rubble, .{ .flat = 0.88 }, 0.7, 430);
    quad(&p, at(28.6, 28.5, 11.4), at(46, 28.5, 18), at(46, 56, 18), at(28.6, 56, 11.4), &tile_lit, .{ .lin = .{ 40, 156, 0.86, 16, 146, 0.7 } });
    patched(&p, &.{ at(30, 30, 0), at(30, 30, 12), at(46, 30, 18), at(46, 30, 0) }, &lime_m, &rubble, .{ .lin = .{ 0, 154, 0.5, 0, 171, 0.4 } }, 0.7, 431);
    p.rect(32, 164, 35, 171, &timber, .{ .flat = 0.34 });
    p.rect(32, 163, 35, 164, &cut, .{ .flat = 0.7 });
    {
        const x: i32 = 28;
        p.rect(x, 128, x + 2, 154, &cut, .{ .lin = .{ 0, 128, 1.0, 0, 154, 0.9 } });
        p.rect(x + 2, 128, x + 5, 152, &cut, .{ .lin = .{ 0, 128, 0.44, 0, 152, 0.34 } });
        p.rect(x - 1, 127, x + 6, 128, &cut, .{ .lin = .{ ff(x - 1), 0, 0.96, ff(x + 6), 0, 0.5 } });
        p.rect(x + 1, 126, x + 4, 127, &line_dark, .{ .flat = 0.4 });
        p.gainPoly(&.{ .{ ff(x) + 5, 152 }, .{ ff(x) + 5, 145 }, .{ ff(x) + 17, 149 }, .{ ff(x) + 17, 153.6 } }, -0.26);
    }
    // The frater's gable, in shade: a door, two windows, one more under the ridge.
    patched(&p, &.{ at(46, 25, 0), at(46, 25, 22), at(59, 25, 38), at(72, 25, 22), at(72, 25, 0) }, &lime_m, &rubble, .{ .lin = .{ 0, 136, 0.5, 0, 172, 0.4 } }, 0.32, 440);
    p.line(45.2, 150.6, 58.5, 134.2, 1.2, &cut, .{ .flat = 1.0 });
    p.line(58.5, 134.2, 72, 150.8, 1.2, &cut, .{ .flat = 0.52 });
    for (0..8) |i| {
        // Quoins, long and short.
        const y: i32 = 151 + @as(i32, @intCast(i)) * 3;
        const w: i32 = if (i % 2 == 0) 4 else 2;
        p.rect(45, y, 45 + w, @min(y + 3, 173), &cut, .{ .flat = if (i % 2 == 0) 0.86 else 0.76 });
        p.rect(72 - w, y, 72, @min(y + 3, 173), &cut, .{ .flat = if (i % 2 == 0) 0.62 else 0.54 });
    }
    p.rect(56, 164, 61, 173, &timber, .{ .lin = .{ 56, 0, 0.5, 61, 0, 0.3 } });
    p.rect(57, 163, 60, 164, &timber, .{ .flat = 0.4 });
    p.rect(55, 163, 56, 173, &cut, .{ .flat = 0.7 });
    p.rect(61, 163, 62, 173, &cut, .{ .flat = 0.6 });
    p.rect(56, 162, 61, 163, &cut, .{ .flat = 0.66 });
    p.put(59, 168, straw.at(3), k.pix);
    for ([_]i32{ 50, 65 }) |wx| {
        p.rect(wx, 156, wx + 2, 161, &line_dark, .{ .flat = 0.6 });
        p.rect(wx, 161, wx + 2, 162, &cut, .{ .flat = 0.7 });
        p.rect(wx, 155, wx + 2, 156, &cut, .{ .flat = 0.6 });
    }
    p.rect(58, 141, 59, 145, &line_dark, .{ .flat = 0.6 });
    p.rect(58, 145, 59, 146, &cut, .{ .flat = 0.7 });
    // A bench by the door, and the wood for the kitchen stacked against its wall.
    p.rect(63, 169, 68, 170, &timber, .{ .flat = 0.72 });
    p.rect(63, 170, 64, 173, &timber, .{ .flat = 0.4 });
    p.rect(67, 170, 68, 173, &timber, .{ .flat = 0.4 });
    var logs: Mat = .{ .ramp = wood, .set = .one(k.tile), .jitter = 0.5, .grain = 0.5, .dither = .noise, .lit = 0 };
    logs.bevel = 0.2;
    p.rect(37, 166, 43, 171, &logs, .{ .flat = 0.5 });
    p.rect(38, 165, 42, 166, &logs, .{ .flat = 0.62 });

    // ---- the east end of the church, towards us and in shade: the great window ----
    p.poly(&.{ at(150, 0, 0), at(150, 0, 30), at(167, 0, 54), at(184, 0, 30), at(184, 0, 0) }, &rubble, .{ .lin = .{ 0, 126, 0.5, 0, 180, 0.38 } });
    p.line(161.4, 150.8, 179, 125.6, 1.3, &cut, .{ .flat = 1.0 });
    p.line(179, 125.6, 196.6, 150.8, 1.3, &cut, .{ .flat = 0.56 });
    // Quoins of ashlar at both corners, long and short by turns; a plinth along the foot.
    for (0..10) |i| {
        const y: i32 = 151 + @as(i32, @intCast(i)) * 3;
        const w: i32 = if (i % 2 == 0) 5 else 3;
        p.rect(162, y, 162 + w, @min(y + 3, 181), &cut, .{ .flat = if (i % 2 == 0) 0.84 else 0.72 });
        p.rect(162, y, 163, @min(y + 3, 181), &cut, .{ .flat = 1.0 });
        p.rect(196 - w, y, 196, @min(y + 3, 181), &cut, .{ .flat = if (i % 2 == 0) 0.62 else 0.54 });
    }
    p.rect(162, 178, 196, 181, &cut, .{ .lin = .{ 162, 0, 0.6, 196, 0, 0.46 } });
    // The window: three lights and an oculus over them in a surround of cut stone, candles
    // behind the glass for vespers.
    {
        const cx = 179.0;
        var y: i32 = 138;
        while (y < 173) : (y += 1) {
            var x: i32 = 170;
            while (x < 189) : (x += 1) {
                const fx = ff(x) + 0.5;
                const fy = ff(y) + 0.5;
                const d = @abs(fx - cx);
                const up = @max(151 - fy, 0);
                const half = 4.0 * @sqrt(@max(1 - (up / 8.6) * (up / 8.6), 0));
                const long = @mod(@divFloor(y, 2), 2) == 0;
                const reach: f32 = if (fy > 151) (if (long) 7.4 else 5.6) else 6.2;
                const frame = reach * @sqrt(@max(1 - (up / 11.4) * (up / 11.4), 0));
                if (fy < 170 and up < 8.6 and d < half) {
                    const col = x - 175;
                    const ox = fx - cx;
                    const oy = fy - 146.6;
                    const stonework = if (fy > 151) (col == 2 or col == 5) else if (fy > 150) true else ox * ox + oy * oy > 2.3 * 2.3;
                    if (stonework) {
                        p.put(x, y, stone.at(5), k.pix);
                    } else {
                        const h = bd.hash(x, y, 500);
                        const c: u8 = if (h < 0.44) warm.at(1 + @as(usize, @intFromFloat(bd.hash(x, y, 501) * 2.4))) else if (h < 0.6) bits.at(4) else if (h < 0.7) bits.at(7) else candle.first + @as(u8, @intFromFloat(bd.hash(x, y, 502) * 3.99));
                        p.put(x, y, c, glass.set.ids[0]);
                    }
                } else if (fy < 172 and up < 11.4 and d < frame) {
                    p.dab(x, y, &cut, if (fy > 170) 0.8 else if (long) 0.72 else 0.62);
                }
            }
        }
    }
    p.rect(178, 119, 180, 126, &cut, .{ .flat = 0.7 });
    p.rect(177, 121, 181, 122, &cut, .{ .flat = 0.7 });

    // The low wall that closes the garth, the ends of the two walks, and the gate between.
    quad(&p, at(142, 25, 0), at(142, 25, 10), at(150, 25, 16), at(150, 25, 0), &lime_m, .{ .flat = 0.52 });
    quad(&p, at(72, 25, 0), at(72, 25, 16), at(80, 25, 10), at(80, 25, 0), &lime_m, .{ .flat = 0.52 });
    p.rect(144, 166, 147, 173, &line_dark, .{ .flat = 0.5 });
    p.rect(74, 166, 77, 173, &line_dark, .{ .flat = 0.5 });
    p.rect(80, 171, 108, 173, &cut, .{ .flat = 0.46 });
    p.rect(114, 171, 142, 173, &cut, .{ .flat = 0.46 });
    p.rect(80, 170, 108, 171, &cut, .{ .flat = 0.84 });
    p.rect(114, 170, 142, 171, &cut, .{ .flat = 0.84 });
    p.rect(107, 167, 109, 173, &cut, .{ .lin = .{ 107, 0, 0.94, 109, 0, 0.44 } });
    p.rect(113, 167, 115, 173, &cut, .{ .lin = .{ 113, 0, 0.94, 115, 0, 0.44 } });

    // ---- the garden, inside the precinct wall ----
    // The path from the gate to the cloister, and a yard of trodden earth before the doors.
    p.poly(&.{ .{ 108, 173 }, .{ 114.5, 173 }, .{ 165.5, 227 }, .{ 152.5, 227 } }, &dirt, .{ .lin = .{ 0, 173, 0.86, 0, 218, 0.7 } });
    p.blob(88, 175.6, 32, 2.4, 0.3, &dirt, .{ .flat = 0.8 });
    p.blob(176, 183, 22, 2.6, 0.3, &dirt, .{ .flat = 0.6 });
    const garden: Garden = .{
        .soil = dirt,
        .veg = veg,
        .earth = earth,
        .straw = straw,
        .wood = wood,
        .bits = bits,
        .head = head,
        .gourd = gourd,
        .bud = bud,
        .tile = k.tile,
        .pix = k.pix,
        .blade = fine,
        .leaf = k.leaf,
    };
    // Three rows of three beds, the path to their right: u and t on the ground plan.
    garden.bed(&p, 2, 28, -42, -20, 1, 601);
    garden.bed(&p, 34, 60, -42, -20, 3, 602);
    garden.bed(&p, 66, 90, -42, -20, 0, 603);
    garden.bed(&p, -10, 20, -76, -50, 4, 604);
    garden.bed(&p, 26, 52, -76, -50, 0, 605);
    garden.bed(&p, 58, 84, -76, -50, 2, 606);
    garden.bed(&p, -22, 8, -112, -84, 5, 607);
    garden.bed(&p, 14, 44, -112, -84, 2, 608);
    garden.bed(&p, 50, 76, -112, -84, 1, 609);
    // A stone basin by the path, fed from the spring.
    p.rect(150, 193, 157, 197, &cut, .{ .lin = .{ 150, 0, 0.94, 157, 0, 0.44 } });
    p.rect(151, 193, 156, 194, &k.water(sky), .{ .flat = 0.3 });
    p.put(153, 193, sky.at(7), k.dash);
    // Apple trees, the last fruit on them, and what they throw on the grass.
    const apple_m = k.leaves(green);
    for ([_][3]f32{ .{ 182, 208, 6 }, .{ 201, 199, 5.4 }, .{ 172, 190, 4.6 }, .{ 214, 191, 4.8 } }, 0..) |tr, i| {
        const x = tr[0];
        const y = tr[1];
        const r = tr[2];
        p.gainBlob(x + r * 1.9, y + 0.6, r * 2.2, 2.4, -0.36);
        p.line(x, y, x + 0.5, y - r * 1.1, 1.4, &trunk_m, .{ .flat = 0.3 });
        p.blob(x, y - r * 1.9, r, r * 0.86, 0.3, if (i % 2 == 0) &apple_m else &gold_m, .{ .rad = .{ x - r * 0.8, y - r * 2.6, r * 2.2, 0.98, 0.3 } });
        for (0..5) |a| {
            const ai: i32 = @intCast(a);
            const ax = x + (bd.hash(ai, fi(x), 620) - 0.5) * r * 1.5;
            const ay = y - r * 1.9 + (bd.hash(ai, fi(x), 621) - 0.3) * r * 1.1;
            p.put(fi(ax), fi(ay), bits.at(3), bud);
        }
    }
    // The dead of the house, in the shadow of their church.
    for ([_][2]i32{ .{ 203, 180 }, .{ 210, 184 }, .{ 218, 181 }, .{ 206, 188 } }) |c| {
        p.sprite(c[0], c[1] - 3, &.{ ".x.", "xxx", ".x.", ".x." }, &.{.{ .ch = 'x', .color = wood.at(3), .splat = k.pix }});
    }

    // ---- shadows, and the light that is left ----
    // Everything throws its own to the right and a little towards us: the frater across the
    // yard, the church far out over the graves, the kitchen, the trees of the wood over the pasture.
    p.gainPoly(&.{ .{ 45.5, 173 }, .{ 72, 173 }, cast(.{ 72, 173 }, 22), cast(.{ 58.5, 173 }, 38), cast(.{ 45.5, 173 }, 22) }, -0.34);
    p.gainPoly(&.{ .{ 72, 173 }, .{ 150, 173 }, cast(.{ 150, 173 }, 4), cast(.{ 72, 173 }, 4) }, -0.3);
    p.gainPoly(&.{ .{ 163, 181 }, .{ 196.5, 181 }, .{ 196.5, 150 }, .{ 212, 158 }, cast(.{ 196, 181 }, 30), cast(.{ 179, 181 }, 54), cast(.{ 162, 181 }, 30) }, -0.36);
    p.gainPoly(&.{ .{ 27, 171 }, .{ 43, 171 }, cast(.{ 43, 171 }, 18), cast(.{ 27, 171 }, 12) }, -0.32);
    p.gainPoly(&.{ .{ 150, 197.5 }, .{ 157, 197.5 }, cast(.{ 157, 197.5 }, 4), cast(.{ 150, 197.5 }, 4) }, -0.3);
    for ([_][4]f32{ .{ 0, 150, 30, 157 }, .{ 0, 160, 52, 172 }, .{ 0, 172, 66, 190 }, .{ 0, 196, 124, 226 }, .{ 0, 186, 96, 212 }, .{ 0, 180, 40, 191 } }) |s| {
        p.gainPoly(&.{ .{ s[0], s[1] - 2 }, .{ s[2], s[3] - 0.7 }, .{ s[2], s[3] + 0.7 }, .{ s[0], s[1] + 2.6 } }, -0.3);
    }
    p.gainBlob(16, 152, 26, 8, -0.24);
    p.gainBlob(40, 176, 30, 7, 0.12);
    p.gainBlob(120, 200, 40, 10, 0.1);
    p.finish();

    // ---- the grey friars, about what is left of the day's work ----
    const friar_keys = [_]bd.Key{
        .{ .ch = 'H', .color = habit.at(1), .splat = k.pix },
        .{ .ch = 'L', .color = habit.at(3), .splat = k.pix },
        .{ .ch = 'M', .color = habit.at(2), .splat = k.pix },
        .{ .ch = 's', .color = bits.at(0), .splat = k.pix },
        .{ .ch = 'r', .color = bits.at(1), .splat = k.pix },
        .{ .ch = 'w', .color = wood.at(3), .splat = k.pix },
        .{ .ch = 'd', .color = dark.at(1), .splat = k.pix },
    };
    const friar = [_][]const u8{ ".M.", ".s.", "LMH", "LrH", "LMH", "LMH" };
    // Two on their way to the church, one at the basin, one hoeing, one on the bench.
    for ([_][2]i32{ .{ 112, 175 }, .{ 119, 180 }, .{ 158, 189 }, .{ 168, 176 } }) |f| {
        p.gainBlob(ff(f[0]) + 5, ff(f[1]) + 6, 5, 1.2, -0.3);
        p.sprite(f[0], f[1], &friar, &friar_keys);
    }
    p.sprite(52, 193, &.{ "..M.", "..s.", ".LMH", "wLrH", "wLMH", "w.MH" }, &friar_keys);
    p.sprite(65, 164, &.{ ".M.", ".s.", "LMH", "LrH", "LMM" }, &friar_keys);
    // The pasture is still a pasture: the house's few sheep.
    for ([_][2]i32{ .{ 18, 177 }, .{ 29, 184 }, .{ 6, 187 }, .{ 10, 171 }, .{ 22, 193 } }, 0..) |c, i| {
        p.gainBlob(ff(c[0]) + 5, ff(c[1]) + 2.6, 5, 1.2, -0.3);
        const rows: []const []const u8 = if (i % 2 == 0) &.{ "aaa.", "bbbd", "l.l." } else &.{ ".aaa", "dbbb", ".l.l" };
        p.sprite(c[0], c[1], rows, &.{
            .{ .ch = 'a', .color = lime.at(5), .splat = k.pix },
            .{ .ch = 'b', .color = lime.at(3), .splat = k.pix },
            .{ .ch = 'd', .color = habit.at(0), .splat = k.pix },
            .{ .ch = 'l', .color = habit.at(1), .splat = k.pix },
        });
    }
    // The hives: four skeps of straw on a plank, out of the wind.
    p.gainBlob(200, 216, 12, 1.6, -0.3);
    p.rect(185, 215, 203, 216, &timber, .{ .flat = 0.66 });
    p.rect(186, 216, 187, 218, &timber, .{ .flat = 0.3 });
    p.rect(201, 216, 202, 218, &timber, .{ .flat = 0.3 });
    for ([_]i32{ 186, 190, 194, 198 }) |hx| {
        p.sprite(hx, 211, &.{ ".a.", "abc", "abc", "aoc" }, &.{
            .{ .ch = 'a', .color = straw.at(4), .splat = k.pix },
            .{ .ch = 'b', .color = straw.at(3), .splat = k.pix },
            .{ .ch = 'c', .color = straw.at(1), .splat = k.pix },
            .{ .ch = 'o', .color = dark.at(1), .splat = k.pix },
        });
    }
    p.finish();

    // ---- the smoke of the kitchen, the sun in it ----
    {
        var s: i32 = 0;
        while (s < 44) : (s += 1) {
            const fs = ff(s);
            const cx = 30.5 + fs * 0.85 + @sin(fs * 0.32) * 2.2;
            const cy = 125 - fs * 1.3;
            const r = 1.6 + fs * 0.15;
            var y = fi(cy - r);
            while (y <= fi(cy + r)) : (y += 1) {
                var x = fi(cx - r);
                while (x <= fi(cx + r)) : (x += 1) {
                    const dx = (ff(x) + 0.5 - cx) / r;
                    const dy = (ff(y) + 0.5 - cy) / r;
                    const d = dx * dx + dy * dy;
                    if (d >= 1 or bd.hash(x, y, 700) > 0.74 * (1 - d) * (1 - fs / 50)) continue;
                    const step = @mod(@divFloor(y, 2) + @as(i32, @intFromFloat(bd.hash(x, 0, 701) * 2)), 4);
                    p.put(x, y, smoke.first + @as(u8, @intCast(step)), wisp);
                }
            }
        }
    }
    // Cranes going south, high up, as they do over the Morvan at this time of year.
    for (0..6) |i| {
        const n: f32 = @floatFromInt(i);
        p.put(fi(98 - n * 3.2), fi(13 + n * 1.5), habit.at(1), crane.pick(0.1));
        if (i > 0 and i < 5) p.put(fi(98 + n * 3.4), fi(13 + n * 1.2), habit.at(1), crane.pick(0.9));
    }
    // Rooks about the flèche.
    for ([_][2]i32{ .{ 142, 74 }, .{ 150, 68 }, .{ 172, 72 }, .{ 134, 66 }, .{ 120, 58 }, .{ 180, 62 } }) |b| {
        p.put(b[0], b[1], dark.at(2), rook.pick(bd.hash(b[0], b[1], 710)));
    }

    // ---- the precinct wall and its gate ----
    var wall_m: Mat = .{ .ramp = stone, .set = crag, .bw = 3, .bh = 2, .stagger = 1, .jitter = 0.34, .cloud = 0.2, .cloud_scale = 9, .dither = .none, .bevel = 0.16, .bevel_width = 1.5 };
    wall_m.salt = 3;
    // The return that runs back up the slope, its south face in the sun.
    p.poly(&.{ .{ 46, 226 }, .{ 46, 216 }, .{ -10, 182.4 }, .{ -10, 192.4 } }, &wall_m, .{ .lin = .{ 46, 0, 0.74, -10, 0, 0.62 } });
    p.line(46, 215.6, -10, 182, 1.2, &cut, .{ .flat = 0.9 });
    // The front, in shade, the arch of the gate cut out of it: through it, the thickness of the
    // wall in the dark, and the garden in the sun.
    {
        var y: i32 = 197;
        while (y < 226) : (y += 1) {
            var x: i32 = 46;
            while (x < W) : (x += 1) {
                const fx = ff(x) + 0.5;
                const fy = ff(y) + 0.5;
                const gate = x >= 145 and x < 173;
                if (!gate and y < 216) continue;
                const ax = fx - 159;
                const ay = @min(fy - 213, 0);
                const d = @sqrt(ax * ax + ay * ay);
                if (gate and d < 6.5) {
                    const bx = fx - 157.6;
                    const by = @min(fy - 214.4, 0);
                    if (@sqrt(bx * bx + by * by) > 5.4 or fx > 163.4) p.put(x, y, dark.at(1), ink);
                    continue;
                }
                if (gate and d < 8.2) {
                    p.dab(x, y, &cut, 0.64 - @as(f32, @floatFromInt(@mod(x + y, 2))) * 0.1);
                } else if (!gate and y == 216) {
                    p.dab(x, y, &cut, 0.86);
                } else {
                    p.cell(x, y, &wall_m, 0.4 - sat((fy - 220) / 8) * 0.08);
                }
            }
        }
    }
    // The gate's own little roof, and its two leaves folded back against the wall.
    quad(&p, .{ 143.5, 197.6 }, .{ 174.5, 197.6 }, .{ 170.5, 190 }, .{ 139.5, 190 }, &shingle_m, .{ .lin = .{ 0, 190, 0.58, 0, 198, 0.4 } });
    p.poly(&.{ .{ 143.5, 197.6 }, .{ 139.5, 190 }, .{ 136.5, 194.6 } }, &cut, .{ .flat = 0.9 });
    quad(&p, .{ 145, 226 }, .{ 145, 197.6 }, .{ 138, 194 }, .{ 138, 222 }, &wall_m, .{ .flat = 0.64 });
    p.line(139.5, 189.8, 170.5, 189.8, 1.0, &ridge_cap, .{ .flat = 0.96 });
    p.gainShape(.{ .rect = .{ 145, 197.6, 173, 200 } }, -0.2);
    var leaf_door = k.planks(wood);
    leaf_door.bw = 2;
    leaf_door.bh = 6;
    p.rect(146, 212, 152, 226, &leaf_door, .{ .flat = 0.5 });
    p.rect(166, 212, 172, 226, &leaf_door, .{ .flat = 0.42 });
    // A niche over the arch, and the saint in it.
    p.rect(158, 200, 161, 204, &line_dark, .{ .flat = 0.5 });
    p.put(159, 201, stone.at(6), k.pix);
    p.put(159, 202, stone.at(5), k.pix);
    p.put(159, 203, stone.at(5), k.pix);
    // Ivy over the wall, and moss along its foot.
    var ivy = k.leaves(green);
    ivy.lit = 0;
    for ([_][4]f32{ .{ 78, 219, 9, 5 }, .{ 118, 217, 6, 4 }, .{ 208, 220, 10, 5 }, .{ 20, 204, 7, 5 } }) |c| {
        p.blob(c[0], c[1], c[2], c[3], 0.5, &ivy, .{ .rad = .{ c[0] - c[2], c[1] - c[3], c[2] * 2.4, 0.7, 0.2 } });
    }

    // ---- outside the wall: the way up from the valley ----
    var road = dirt;
    road.cloud = 0.4;
    p.poly(&.{ .{ 152.5, 226 }, .{ 165.5, 226 }, .{ 176, 238 }, .{ 206, 256 }, .{ 124, 256 }, .{ 140, 240 } }, &road, .{ .lin = .{ 0, 226, 0.8, 0, 256, 0.56 } });
    // Ruts, from the carts that bring up what the mountain does not grow.
    p.gainPoly(&.{ .{ 155, 227 }, .{ 156.4, 227 }, .{ 146, 256 }, .{ 142, 256 } }, -0.16);
    p.gainPoly(&.{ .{ 161.6, 227 }, .{ 163, 227 }, .{ 186, 256 }, .{ 181, 256 } }, -0.16);
    // The wall's shadow along its foot, the gatehouse's across the road, and the great beech's,
    // which goes out of the picture.
    p.gainPoly(&.{ .{ 46, 226 }, .{ 256, 226 }, .{ 256, 229.6 }, .{ 56, 229.6 } }, -0.34);
    p.gainPoly(&.{ .{ 145, 226 }, .{ 173, 226 }, cast(.{ 173, 226 }, 28), cast(.{ 159, 226 }, 37), cast(.{ 145, 226 }, 28) }, -0.34);
    p.gainPoly(&.{ .{ 236, 238 }, .{ 256, 232 }, .{ 256, 256 }, .{ 244, 256 } }, -0.3);
    // Granite coming through the turf, moss on it.
    var boulder = k.smooth(stone);
    boulder.bevel = 0.34;
    boulder.bevel_width = 1.6;
    boulder.cloud = 0.2;
    var moss = k.leaves(green);
    moss.lit = 0;
    for ([_][4]f32{ .{ 84, 242, 9, 5.4 }, .{ 98, 248, 6, 3.6 }, .{ 30, 236, 6, 3.4 }, .{ 198, 244, 5, 3 } }) |r| {
        p.gainBlob(r[0] + r[2] * 1.2, r[1] + r[3] * 0.7, r[2] * 1.6, r[3] * 0.8, -0.34);
        p.blob(r[0], r[1], r[2], r[3], 0.12, &boulder, .{ .rad = .{ r[0] - r[2] * 0.6, r[1] - r[3] * 0.7, r[2] * 2, 0.92, 0.28 } });
        p.blob(r[0] + r[2] * 0.3, r[1] - r[3] * 0.6, r[2] * 0.6, r[3] * 0.4, 0.4, &moss, .{ .flat = 0.6 });
    }
    // A cross of granite where the path leaves the road.
    {
        p.gainPoly(&.{ .{ 110, 244.5 }, .{ 116, 244.5 }, .{ 138, 249 }, .{ 132, 250 } }, -0.3);
        p.rect(107, 242, 117, 245, &cut, .{ .lin = .{ 107, 0, 0.9, 117, 0, 0.36 } });
        p.rect(109, 240, 115, 242, &cut, .{ .lin = .{ 109, 0, 0.94, 115, 0, 0.4 } });
        p.rect(111, 224, 112, 240, &cut, .{ .flat = 0.98 });
        p.rect(112, 224, 113, 240, &cut, .{ .flat = 0.42 });
        p.rect(108, 228, 116, 229, &cut, .{ .flat = 0.9 });
        p.rect(108, 229, 116, 230, &cut, .{ .flat = 0.4 });
        p.blob(111, 244.6, 4, 1.4, 0.4, &moss, .{ .flat = 0.5 });
    }
    // The left-hand beech of the two the path comes in between: most of it is out of the picture,
    // and the sun is behind what is not.
    var bough_m = k.smooth(bark);
    bough_m.lit = 0;
    bough_m.bevel = 0.5;
    bough_m.bevel_width = 1.2;
    const bark_m: Mat = .{ .ramp = bark, .set = .one(k.tile), .grain = 0.04, .lit = 0, .tag = tree_tag };
    bole(&p, .{ .poly = &.{ .{ -6, 216 }, .{ 0, 200 }, .{ 1, 170 }, .{ 2, 138 }, .{ 9, 138 }, .{ 10, 170 }, .{ 12, 200 }, .{ 19, 216 } } }, &bark_m, &moss, 196, 900);
    p.line(6, 146, 9, 122, 2.6, &bough_m, .{ .flat = 0.46 });
    p.line(4, 142, 0, 118, 3, &bough_m, .{ .flat = 0.46 });
    p.light(sun_x - 6, sun_y + 40, 90, 0.5);
    var glow_leaf = gold_m;
    glow_leaf.tag = 0;
    glow_leaf.lit = 1;
    var glow_copper = copper_m;
    glow_copper.tag = 0;
    glow_copper.lit = 1;
    for ([_][4]f32{ .{ 0, 138, 9, 15 }, .{ 2, 118, 9, 8 }, .{ 0, 104, 11, 12 } }, 0..) |c, i| {
        p.blob(c[0], c[1], c[2], c[3], 0.4, if (i % 2 == 0) &glow_leaf else &glow_copper, .{ .rad = .{ c[0], c[1] - c[3] * 0.4, c[2] * 1.8, 0.62, 0.3 } });
    }
    p.light_count = 0;
    p.gainPoly(&.{ .{ 6, 213 }, .{ 18, 216 }, .{ 108, 247 }, .{ 100, 240 } }, -0.34);
    for ([_][4]f32{ .{ 112, 248, 16, 5 }, .{ 132, 254, 18, 5 }, .{ 96, 252, 10, 3 } }) |c| p.gainBlob(c[0], c[1], c[2], c[3], -0.3);
    p.finish();

    // The brother who went down to the valley, and the mule that carried what he went for.
    p.gainBlob(176, 247, 16, 2.4, -0.34);
    p.finish();
    p.sprite(162, 232, &.{ ".MMM.", ".MsM.", ".LMH.", "LLMHH", "LLMHH", "LrrrH", "LMMrH", "LMMrH", "LMMHH", "LMMHH", ".d.d." }, &friar_keys);
    p.sprite(168, 235, &.{
        "ee..........",
        "nmm.........",
        ".nm..pPPpp..",
        "..nmmpPPpqm.",
        "..nmmmppqmmm",
        "...nmmmmmmmt",
        "...n.m..n.m.",
        "...n.m..n.m.",
        "...d.d..d.d.",
    }, &.{
        .{ .ch = 'm', .color = earth.at(2), .splat = k.pix },
        .{ .ch = 'n', .color = earth.at(4), .splat = k.pix },
        .{ .ch = 'e', .color = earth.at(1), .splat = k.pix },
        .{ .ch = 't', .color = earth.at(1), .splat = k.pix },
        .{ .ch = 'd', .color = dark.at(1), .splat = k.pix },
        .{ .ch = 'p', .color = straw.at(3), .splat = k.pix },
        .{ .ch = 'q', .color = straw.at(1), .splat = k.pix },
        .{ .ch = 'P', .color = lime.at(5), .splat = k.pix },
    });
    p.put(167, 239, bits.at(1), k.pix);

    // ---- the great beech on the right, and its boughs across the top of the picture ----
    bole(&p, .{ .poly = &.{ .{ 200, 256 }, .{ 214, 244 }, .{ 222, 226 }, .{ 226, 200 }, .{ 228, 164 }, .{ 229, 118 }, .{ 244, 118 }, .{ 245, 164 }, .{ 248, 200 }, .{ 253, 232 }, .{ 262, 256 } } }, &bark_m, &moss, 206, 910);
    // Where a limb came away, long ago.
    p.ellipse(237, 176, 2.6, 3.6, &bark_m, .{ .rad = .{ 237, 176, 3.6, 0.0, 0.3 } });
    p.ellipse(234, 222, 2, 2.6, &bark_m, .{ .rad = .{ 234, 222, 2.6, 0.0, 0.26 } });
    const bough = bough_m;
    // Each a run of points and the width it starts and ends with.
    const Limb = struct { pts: []const [2]f32, from: f32, to: f32 };
    for ([_]Limb{
        .{ .pts = &.{ .{ 236, 124 }, .{ 227, 105 }, .{ 213, 88 }, .{ 197, 75 }, .{ 179, 64 }, .{ 159, 55 }, .{ 139, 47 }, .{ 121, 43 } }, .from = 8.5, .to = 2 },
        .{ .pts = &.{ .{ 240, 122 }, .{ 246, 100 }, .{ 250, 78 }, .{ 257, 52 } }, .from = 8, .to = 4.4 },
        .{ .pts = &.{ .{ 213, 88 }, .{ 206, 72 }, .{ 203, 56 }, .{ 205, 42 } }, .from = 3.6, .to = 1.6 },
        .{ .pts = &.{ .{ 179, 64 }, .{ 172, 48 }, .{ 169, 32 } }, .from = 2.8, .to = 1.4 },
        .{ .pts = &.{ .{ 197, 75 }, .{ 186, 79 }, .{ 176, 84 }, .{ 168, 86 } }, .from = 2.4, .to = 1.2 },
        .{ .pts = &.{ .{ 246, 100 }, .{ 236, 92 }, .{ 230, 80 } }, .from = 3, .to = 1.6 },
        .{ .pts = &.{ .{ 139, 47 }, .{ 128, 52 }, .{ 118, 54 } }, .from = 1.8, .to = 1.1 },
    }) |l| {
        for (l.pts[0 .. l.pts.len - 1], l.pts[1..], 0..) |a, b, n| {
            const k0 = @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(l.pts.len - 1));
            const k1 = @as(f32, @floatFromInt(n + 1)) / @as(f32, @floatFromInt(l.pts.len - 1));
            p.line(a[0], a[1], b[0], b[1], lerp(l.from, l.to, (k0 + k1) / 2), &bough, .{ .flat = 0.46 });
        }
    }
    // Its leaves, two cells across: dark against the sky, the edge towards the sun alight.
    const canopy: Mat = .{ .ramp = copper, .set = big_leaf, .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = k.tile, .filler_tone = -0.2, .jitter = 0.34, .cloud = 0.5, .cloud_scale = 7, .dither = .noise, .lit = 0, .bevel = 0.46, .bevel_width = 2.4, .salt = 7 };
    var canopy_gold = canopy;
    canopy_gold.ramp = gold;
    canopy_gold.salt = 11;
    for ([_][4]f32{ .{ 240, 32, 28, 28 }, .{ 200, 36, 22, 12 }, .{ 154, 26, 24, 10 }, .{ 116, 26, 15, 7 }, .{ 251, 92, 8, 12 }, .{ 170, 87, 8, 4.4 }, .{ 172, 9, 40, 8 }, .{ 98, 34, 9, 4 }, .{ 207, 58, 9, 6 }, .{ 132, 44, 9, 4 }, .{ 228, 74, 9, 7 }, .{ 116, 55, 6, 3 }, .{ 184, 50, 7, 5 } }, 0..) |c, i| {
        p.blob(c[0], c[1], c[2], c[3], 0.3, if (i % 3 == 1) &canopy_gold else &canopy, .{ .lin = .{ 256, 60, 0.12, 110, 0, 0.5 } });
    }

    // Bracken gone to rust in the corners, nearest of all.
    var fern: Mat = .{ .ramp = copper, .set = frond, .grain = 0.3, .cloud = 0.4, .cloud_scale = 5, .dither = .noise, .lit = 0, .bevel = 0.34, .bevel_width = 1.6 };
    fern.salt = 13;
    var fern_green = fern;
    fern_green.ramp = green;
    p.blob(10, 250, 22, 10, 0.4, &fern, .{ .lin = .{ 0, 238, 0.62, 0, 256, 0.2 } });
    p.blob(40, 256, 16, 6, 0.4, &fern_green, .{ .lin = .{ 0, 248, 0.6, 0, 256, 0.24 } });
    p.blob(120, 256, 14, 5, 0.4, &fern, .{ .lin = .{ 0, 250, 0.6, 0, 256, 0.26 } });
    p.blob(214, 252, 10, 6, 0.4, &fern_green, .{ .lin = .{ 204, 0, 0.6, 224, 0, 0.2 } });

    // What the beeches have let fall, on the grass and on the road; and what is falling.
    for (0..340) |i| {
        const ii: i32 = @intCast(i);
        const x = fi(bd.hash(ii, 1, 800) * 256);
        const y = 227 + fi(bd.hash(ii, 2, 801) * 29);
        if (p.colorAt(x, y) == 0 or p.tagAt(x, y) == tree_tag or p.splat[@as(usize, @intCast(y)) * W + @as(usize, @intCast(x))] == k.pix) continue;
        if (ff(x) < 190 - (256 - ff(y)) * 1.2 and ff(x) > 60 and bd.hash(ii, 3, 802) < 0.7) continue;
        const h = bd.hash(ii, 4, 803);
        p.put(x, y, if (h < 0.5) copper.at(3 + @as(usize, @intFromFloat(h * 5.9))) else gold.at(3 + @as(usize, @intFromFloat((h - 0.5) * 5.9))), litter.pick(bd.hash(ii, 5, 804)));
    }
    // Meadow saffron, the last flower of the year.
    for ([_][2]f32{ .{ 60, 236 }, .{ 24, 228 }, .{ 190, 240 }, .{ 136, 232 } }) |c| {
        for (0..9) |i| {
            const ii: i32 = @intCast(i);
            const x = fi(c[0] + (bd.hash(ii, fi(c[0]), 820) - 0.5) * 20);
            const y = fi(c[1] + (bd.hash(ii, fi(c[1]), 821) - 0.5) * 9);
            if (p.tagAt(x, y) == grass_tag) p.put(x, y, bits.at(5), if (i % 3 == 0) bud else crocus);
        }
    }
    for ([_][2]i32{ .{ 226, 108 }, .{ 214, 132 }, .{ 196, 118 }, .{ 222, 160 }, .{ 204, 186 }, .{ 188, 150 }, .{ 176, 104 }, .{ 236, 196 }, .{ 150, 62 }, .{ 128, 48 }, .{ 24, 168 }, .{ 30, 186 }, .{ 16, 222 }, .{ 110, 232 }, .{ 198, 228 }, .{ 144, 92 } }, 0..) |f, i| {
        p.put(f[0], f[1], flut.first + @as(u8, @intCast(i % 4)), flake.pick(bd.hash(f[0], f[1], 810)));
    }
    return doc;
}

pub fn main(init: std.process.Init) !void {
    try bd.emit(init, "beuvray-couvent", make);
}
