//! `samples/backdrops/valley.glow` (`zig build scene-valley`): a valley at the end of the day, the
//! sun going down behind the far range, 256 cells a side.
//!
//! From the back: the sky in strokes, heaped clouds lit from under, two ranges whose faces are
//! told apart by the fall of their own ridge, pines that are one triangle each, a cliff laid in
//! rock facets with a fall of water that runs by palette cycle, a village, a mill, a humpback
//! bridge and what the river makes of it, and in front the bank we stand on: a path, a signpost
//! with its lantern, and the tree that frames it all, in leaves two cells across.

const std = @import("std");
const glow = @import("glow");
const bd = @import("backdrops");
const Painter = bd.Painter;
const Mat = bd.Mat;
const Ramp = bd.Ramp;
const Kit = bd.Kit;

const W = 256;
const H = 256;
const sun_x = 170.0;
const sun_y = 97.0;

// Tags: what a later pass needs to know about a cell.
const far_tag = 1; // sky and far land: not mirrored in the river
const water_tag = 2;
const grass_tag = 3;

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

/// A skyline: straight runs between a few points, roughened.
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
        return y + r.rough * ((bd.noise(x, 0.5, 9, r.salt) - 0.5) * 2 + (bd.noise(x, 0.5, 3, r.salt + 1) - 0.5));
    }
};

/// Where a bank drawn as a run of points stands at the height `y`.
fn along(pts: []const [2]f32, y: f32) f32 {
    for (pts[0 .. pts.len - 1], pts[1..]) |a, b| {
        const lo = @min(a[1], b[1]);
        const hi = @max(a[1], b[1]);
        if (y >= lo and y <= hi and hi > lo) return lerp(a[0], b[0], (y - a[1]) / (b[1] - a[1]));
    }
    return pts[pts.len - 1][0];
}

const Faces = struct {
    lit: f32,
    shade: f32,
    /// The tone everything goes to at the foot, and over how many cells.
    foot: f32,
    fade: f32,
    snow_line: f32 = 0,
    snow_depth: f32 = 0,
};

/// A range under a ridge. Which way a cell faces is read from the ridge above and a little to the
/// side of it: where the skyline falls towards the sun the slope is lit, where it rises, shaded.
fn mountain(p: *Painter, r: Ridge, y_base: i32, rock: *const Mat, snow: ?*const Mat, f: Faces) void {
    var x: i32 = 0;
    while (x < W) : (x += 1) {
        const fx = ff(x) + 0.5;
        const t = r.top(fx);
        var y: i32 = @max(fi(t), 0);
        while (y < y_base) : (y += 1) {
            const fy = ff(y) + 0.5;
            const depth = fy - t;
            const xs = fx + depth * 0.45;
            const fall = r.top(xs + 2.5) - r.top(xs - 2.5);
            const face = sat(0.5 + fall * 0.3 + (bd.noise(fx, fy, 6, r.salt + 9) - 0.5) * 0.5);
            const fade = sat(depth / f.fade);
            const tone = lerp(lerp(f.shade, f.lit, face), f.foot, fade * fade);
            const cap = f.snow_depth * (0.5 + bd.noise(fx, 0.5, 5, r.salt + 4)) * (0.4 + face);
            const snowy = snow != null and t < f.snow_line and depth < cap;
            p.dab(x, y, if (snowy) snow.? else rock, if (snowy) lerp(0.25, 1.0, face) else tone);
        }
    }
}

fn forest(p: *Painter, r: Ridge, x0: i32, x1: i32, y_base: i32, m: *const Mat, top_tone: f32, base_tone: f32) void {
    var x = x0;
    while (x < x1) : (x += 1) {
        const t = r.top(ff(x) + 0.5);
        var y = @max(fi(t), 0);
        while (y < y_base) : (y += 1) p.cell(x, y, m, lerp(top_tone, base_tone, sat((ff(y) - t) / 14)));
    }
}

/// A heap of cloud: a row of puffs on a flat base, dark on top and lit from under.
fn cloudHeap(p: *Painter, cx: f32, cy: f32, w: f32, h: f32, m: *const Mat) void {
    const n: usize = @intFromFloat(@max(w / (h * 1.2), 2));
    const tone: bd.Tone = .{ .lin = .{ 0, cy - h * 1.5, 0.05, 0, cy + h * 0.4, 0.9 } };
    for (0..n) |i| {
        const u = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(n));
        const bump = 0.45 + 0.75 * bd.hash(@intCast(i), fi(cx), 5);
        const rh = h * bump * (1 - 0.55 * @abs(2 * u - 1));
        p.blob(cx - w / 2 + w * u, cy - rh * 0.7, w / @as(f32, @floatFromInt(n)) * 0.9, rh, 0.3, m, tone);
    }
    p.blob(cx, cy, w / 2, h * 0.32, 0.2, m, tone);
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

/// The river's own version of `Painter.reflect`: only water takes a reflection, and only what is
/// near enough to cast one gives it.
fn mirror(p: *Painter, x0: i32, x1: i32, line: i32, y_end: i32, squeeze: f32, splat: u8) void {
    var y = line;
    while (y < y_end) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            if (@mod(x + y, 2) != 0 or p.tagAt(x, y) != water_tag) continue;
            const depth = ff(y - line);
            const wobble: i32 = @intFromFloat(@sin(ff(y) * 1.9) * 1.6);
            const sx = x + wobble;
            const sy = line - 1 - @as(i32, @intFromFloat(depth * squeeze + bd.hash(x, y, 77) * 2));
            const src = p.colorAt(sx, sy);
            const tag = p.tagAt(sx, sy);
            if (src == 0 or tag == far_tag or tag == water_tag or bd.hash(x, y, 78) < 0.15) continue;
            p.put(x, y, src, splat);
            p.tag[@as(usize, @intCast(y)) * W + @as(usize, @intCast(x))] = water_tag;
        }
    }
}

const Cottage = struct {
    x: i32,
    /// The ground it stands on.
    y: i32,
    w: i32,
    wall_h: i32,
    roof_h: i32,
    timber: bool = false,
    chimney: bool = true,
    seed: u32 = 0,
};

const Village = struct {
    plaster: Mat,
    stonework: Mat,
    beam: Mat,
    roof: Mat,
    lit: Mat,
    smoke: Ramp,
    soft: u8,

    /// A long house under a hipped roof, its windows already lit.
    fn cottage(v: *const Village, p: *Painter, c: Cottage, wall: *const Mat) void {
        const xa = ff(c.x);
        const xb = ff(c.x + c.w);
        const yt = c.y - c.wall_h;
        p.rect(c.x, yt, c.x + c.w, c.y, wall, .{ .lin = .{ xa, 0, 0.4, xb, 0, 0.8 } });
        if (c.timber) {
            p.rect(c.x, yt, c.x + 1, c.y, &v.beam, .{ .flat = 0.5 });
            p.rect(c.x + c.w - 1, yt, c.x + c.w, c.y, &v.beam, .{ .flat = 0.5 });
            p.rect(c.x, yt + @divFloor(c.wall_h, 2), c.x + c.w, yt + @divFloor(c.wall_h, 2) + 1, &v.beam, .{ .flat = 0.5 });
            var bx = c.x + 5;
            while (bx < c.x + c.w - 2) : (bx += 5) p.rect(bx, yt, bx + 1, c.y, &v.beam, .{ .flat = 0.5 });
        }
        var wx = c.x + 2;
        var n: u32 = 0;
        while (wx + 2 < c.x + c.w) : (wx += 5) {
            if (n == c.seed % 3) {
                p.rect(wx, c.y - 5, wx + 3, c.y, &v.beam, .{ .flat = 0.9 });
                p.put(wx + 2, c.y - 3, v.lit.ramp.at(3), v.lit.set.ids[0]);
            } else {
                const on = bd.hash(wx, c.y, c.seed) < 0.75;
                p.rect(wx, yt + 2, wx + 2, c.y - 2, if (on) &v.lit else &v.beam, .{ .flat = if (on) 0.82 else 0.2 });
            }
            n += 1;
        }
        const fy = ff(yt);
        const rh = ff(c.roof_h);
        if (c.chimney) {
            const cx = c.x + 3 + @as(i32, @intCast(c.seed % 4)) * 3;
            p.rect(cx, yt - c.roof_h - 3, cx + 2, yt - 2, &v.stonework, .{ .flat = 0.55 });
            veil(p, ff(cx) + 2.5, fy - rh - 8, 3.6, 6, v.smoke, 0.62, v.soft, 0.6, c.seed + 60);
        }
        p.poly(&.{ .{ xa - 1.5, fy + 1 }, .{ xb + 1.5, fy + 1 }, .{ xb - 3, fy - rh }, .{ xa + 3, fy - rh } }, &v.roof, .{ .lin = .{ xa, fy - rh, 0.55, xb, fy + 1, 0.9 } });
        p.gainShape(.{ .rect = .{ xa, fy + 1, xb, fy + 2.2 } }, -0.3);
    }
};

fn make(gpa: std.mem.Allocator) !glow.Document {
    var doc = try bd.newSceneSized(gpa, W, H, 8, "#07060e");
    errdefer doc.deinit();
    doc.bloom = 0.6;
    var p = Painter.init(&doc);
    const k = try Kit.init(&p, true);
    p.sun = .{ 0.7, -0.7 };

    // ---- colours: every ramp runs from its shadow, cool, to its light, warm ----
    const sky = try p.ramp(&.{ "#15143c", "#2a2064", "#4c2c84", "#84388c", "#c24c7c", "#f07860", "#ffb058", "#ffe08c" });
    const cloud = try p.ramp(&.{ "#3a2a70", "#6a3a88", "#a84c84", "#e8706a", "#ffa860", "#ffe0a0" });
    const sunr = try p.ramp(&.{ "#ffc060", "#ffe898", "#fffce8" });
    const far = try p.ramp(&.{ "#4a3484", "#6a4496", "#9456a0", "#c86c9c", "#f09488", "#ffc490" });
    const snow = try p.ramp(&.{ "#8a6ab0", "#c890c0", "#f8b8b0", "#fff0d8" });
    const mid = try p.ramp(&.{ "#1e1c48", "#2c2860", "#40367a", "#62468e", "#96609a", "#d08490" });
    const rock = try p.ramp(&.{ "#141228", "#241e40", "#3c3058", "#60486c", "#987078", "#dca488" });
    const pine_far = try p.ramp(&.{ "#141c3c", "#1c2c4a", "#2a4458", "#44646a", "#789078" });
    const pine = try p.ramp(&.{ "#0a1424", "#10242e", "#183a34", "#2a5a3c", "#4c8044", "#98a850" });
    const meadow = try p.ramp(&.{ "#263c56", "#365866", "#4c7866", "#789a64", "#b8b868", "#f4d87c" });
    const turf = try p.ramp(&.{ "#0a1420", "#0e2630", "#164238", "#2a6238", "#5c8a3c", "#a8b448", "#f0d860" });
    const leafr = try p.ramp(&.{ "#060e18", "#0c2022", "#143a28", "#266030", "#5a8c38", "#c0c04c", "#ffe880" });
    const bark = try p.ramp(&.{ "#0c070c", "#1c0e14", "#341a1a", "#583020", "#8a5428", "#d89040" });
    const water = try p.ramp(&.{ "#10163e", "#1e2a66", "#3a4288", "#70569a", "#be6c8c", "#f69c6c", "#ffd88c" });
    const fall = try p.ramp(&.{ "#f4fbff", "#b8dcf8", "#84b4e8", "#d4ecfc" });
    try doc.cycles.append(gpa, .{ .from = fall.first, .to = fall.first + fall.len - 1, .ms = 110, .mode = .forward, .smooth = true });
    const glit = try p.ramp(&.{ "#fff4c0", "#ffd070", "#f69c6c", "#be6c8c" });
    try doc.cycles.append(gpa, .{ .from = glit.first, .to = glit.first + glit.len - 1, .ms = 190, .mode = .forward, .smooth = true });
    const mist = try p.ramp(&.{ "#7a6aa8", "#b094c0", "#e4bcd0", "#fff0e8" });
    const stone = try p.ramp(&.{ "#16122a", "#2a2242", "#483a5c", "#766078", "#b08c8c", "#ecc4a0" });
    const roofr = try p.ramp(&.{ "#1e0c18", "#421420", "#782424", "#b0402a", "#e0743c", "#ffb468" });
    const slate = try p.ramp(&.{ "#12142c", "#202848", "#34406c", "#586494", "#8c94b8" });
    const plaster = try p.ramp(&.{ "#2c1c38", "#50304c", "#845064", "#c48074", "#f0b488", "#ffe4b4" });
    const wood = try p.ramp(&.{ "#170c10", "#341a14", "#5e3018", "#925226", "#cc8840", "#ffcc80" });
    const earth = try p.ramp(&.{ "#1c1018", "#382018", "#5c3820", "#8a5c30", "#c09050", "#f0c880" });
    const warm = try p.ramp(&.{ "#40180c", "#903c10", "#dc7820", "#ffc04c", "#fff2a8" });
    const dark = try p.ramp(&.{ "#06050c", "#0e0a18", "#1a1428" });
    const white = try p.ramp(&.{ "#5a5078", "#9a8cac", "#dcccd0", "#fff6e8" });
    const bloom = try p.ramp(&.{ "#ff5a6a", "#ffe060", "#fff6f0", "#c49cff", "#6ac8ff" });
    const fly = try p.ramp(&.{ "#f8ffb0", "#c8e868", "#5c8c44", "#1c3c30" });
    try doc.cycles.append(gpa, .{ .from = fly.first, .to = fly.first + fly.len - 1, .ms = 420, .mode = .pingpong, .smooth = true });

    // ---- splats of this scene's own ----
    const sun_dot = try p.add(.{ .name = "sun", .shape = bd.disc, .size = 1.2, .core = 0.5, .power = 1.5, .glow = 0.45, .body = 1, .weight = 6 });
    const aura = try p.add(.{ .name = "aura", .shape = bd.disc, .size = 16, .core = 0, .power = 2.6, .glow = 0.42, .body = 0 });
    const pine_small = try p.add(.{ .name = "pine", .shape = bd.triangle, .size = 1.25, .stretch = 1.5, .core = 0.55, .power = 1.3, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.2 });
    const pine_tall = try p.add(.{ .name = "tall pine", .shape = bd.triangle, .size = 1.9, .stretch = 1.6, .core = 0.6, .power = 1.3, .glow = 0, .body = 1, .dy = 0.2 });
    const crag_shape = try p.shape("crag", &.{ .{ .x = -1, .y = -0.5 }, .{ .x = -0.2, .y = -1 }, .{ .x = 0.9, .y = -0.6 }, .{ .x = 1, .y = 0.4 }, .{ .x = 0.3, .y = 1 }, .{ .x = -0.8, .y = 0.7 } }, 0.1);
    const crag = try p.turned(.{ .name = "crag", .shape = crag_shape, .size = 1.75, .stretch = 0.8, .core = 0.78, .power = 1.2, .glow = 0, .body = 1, .dy = 0.5 }, 4, -24, 24);
    const fall_dot = try p.add(.{ .name = "falling water", .shape = bd.disc, .size = 0.7, .stretch = 3.0, .core = 0.2, .power = 1.4, .glow = 0.3, .body = 1, .weight = 3 });
    const big_leaf = try p.turned(.{ .name = "big leaf", .shape = k.leaf_shape, .size = 1.9, .core = 0.5, .power = 1.4, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 }, 8, -80, 80);
    const bark_dot = try p.add(.{ .name = "bark", .shape = bd.squircle, .size = 0.62, .stretch = 2.6, .core = 0.6, .power = 1.3, .glow = 0, .body = 1 });
    const reed = try p.turned(.{ .name = "reed", .shape = k.leaf_shape, .size = 0.5, .stretch = 4.2, .core = 0.5, .power = 1.3, .glow = 0, .body = 1, .dy = -1.2, .weight = 3 }, 4, -14, 14);
    const flower_star = try p.add(.{ .name = "flower", .shape = bd.star, .size = 0.8, .core = 0.5, .power = 1.3, .glow = 0.25, .body = 1, .weight = 12 });
    const flower_plus = try p.add(.{ .name = "small flower", .shape = bd.plus, .size = 0.7, .core = 0.5, .power = 1.3, .glow = 0.25, .body = 1, .weight = 12 });
    const flower_dot = try p.add(.{ .name = "bud", .shape = bd.disc, .size = 0.45, .core = 0.6, .power = 1.3, .glow = 0.2, .body = 1, .weight = 12 });
    const flag = try p.add(.{ .name = "flagstone", .shape = bd.hexagon, .size = 1.9, .stretch = 0.55, .core = 0.7, .power = 1.2, .glow = 0, .body = 1, .weight = 5 });
    const firefly = try p.add(.{ .name = "firefly", .shape = bd.disc, .size = 0.5, .core = 0.5, .power = 1.4, .glow = 1.6, .body = 1, .weight = 12 });
    const firefly_glow = try p.add(.{ .name = "firefly glow", .shape = bd.disc, .size = 2.4, .core = 0, .power = 2.4, .glow = 0.7, .body = 0 });
    var fine: bd.Set = .{ .n = k.blade.n };
    for (k.blade.ids[0..k.blade.n], 0..) |id, i| {
        var blade = doc.splats.items[id];
        blade.size = 0.85;
        blade.stretch = 1.3;
        fine.ids[i] = try p.add(blade);
    }

    // ---- surfaces ----
    const line_dark = k.flat(dark);
    var beam = k.flat(wood);
    beam.bevel = 0;
    const lit_pane = k.panes(warm);

    // ---- the sky: strokes, the sun's own glow in them, and clouds lit from under ----
    p.light(sun_x, sun_y, 120, 0.3);
    var sky_m = k.strokes(sky);
    sky_m.tag = far_tag;
    sky_m.lit = 1;
    p.rect(0, 0, W, 128, &sky_m, .{ .lin = .{ 0, 0, 0.0, 0, 116, 0.86 } });
    for ([_][2]i32{ .{ 168, 6 }, .{ 196, 12 }, .{ 226, 5 }, .{ 244, 18 }, .{ 182, 22 }, .{ 212, 3 }, .{ 150, 16 }, .{ 236, 40 } }) |s| p.put(s[0], s[1], white.at(3), k.twinkle);
    const cloud_m: Mat = .{ .ramp = cloud, .set = .one(k.soft), .lit = 1, .cloud = 0.22, .cloud_scale = 5, .dither = .noise, .tag = far_tag };
    for ([_][4]f32{ .{ 204, 34, 74, 9 }, .{ 150, 54, 46, 6 }, .{ 232, 64, 52, 6.5 }, .{ 116, 76, 40, 4.5 }, .{ 200, 82, 50, 3.6 }, .{ 244, 92, 34, 3 }, .{ 140, 92, 26, 2.4 }, .{ 184, 50, 26, 3.4 }, .{ 248, 22, 26, 4.5 }, .{ 96, 60, 30, 3.6 }, .{ 222, 104, 44, 1.8 }, .{ 122, 100, 40, 1.6 } }) |c| {
        cloudHeap(&p, c[0], c[1], c[2], c[3], &cloud_m);
    }
    p.light_count = 0;
    const sun_m: Mat = .{ .ramp = sunr, .set = .one(sun_dot), .lit = 0, .dither = .noise, .tag = far_tag };
    p.ellipse(sun_x, sun_y, 9, 9, &sun_m, .{ .rad = .{ sun_x, sun_y, 9, 1.0, 0.55 } });
    p.put(fi(sun_x), fi(sun_y) - 6, sunr.at(1), aura);
    p.put(fi(sun_x) - 7, fi(sun_y) - 4, sunr.at(0), aura);
    p.put(fi(sun_x) + 7, fi(sun_y) - 4, sunr.at(0), aura);
    for ([_][2]i32{ .{ 206, 58 }, .{ 214, 55 }, .{ 222, 60 }, .{ 198, 66 }, .{ 232, 50 } }) |b| {
        p.sprite(b[0], b[1], &.{ "x.x", ".x." }, &.{.{ .ch = 'x', .color = dark.at(2), .splat = k.pix }});
    }

    // ---- the far range, snow on it, and the nearer one with its pines ----
    p.light(sun_x, sun_y, 90, 0.4);
    var far_m = k.smooth(far);
    far_m.tag = far_tag;
    far_m.lit = 0.6;
    var snow_m = k.smooth(snow);
    snow_m.tag = far_tag;
    snow_m.lit = 0.4;
    const far_ridge: Ridge = .{ .pts = &.{ .{ 0, 86 }, .{ 40, 70 }, .{ 70, 78 }, .{ 100, 58 }, .{ 126, 44 }, .{ 146, 68 }, .{ 158, 92 }, .{ 170, 102 }, .{ 184, 90 }, .{ 208, 62 }, .{ 230, 74 }, .{ 256, 58 } }, .rough = 5, .salt = 3 };
    mountain(&p, far_ridge, 130, &far_m, &snow_m, .{ .lit = 0.85, .shade = 0.22, .foot = 0.6, .fade = 62, .snow_line = 82, .snow_depth = 13 });
    var mid_m = k.smooth(mid);
    mid_m.tag = far_tag;
    mid_m.lit = 0.5;
    const mid_ridge: Ridge = .{ .pts = &.{ .{ 0, 112 }, .{ 36, 104 }, .{ 70, 110 }, .{ 104, 100 }, .{ 134, 108 }, .{ 160, 116 }, .{ 176, 120 }, .{ 204, 110 }, .{ 232, 103 }, .{ 256, 108 } }, .rough = 3, .salt = 17 };
    mountain(&p, mid_ridge, 134, &mid_m, null, .{ .lit = 0.8, .shade = 0.2, .foot = 0.5, .fade = 30 });
    const pine_far_m: Mat = .{ .ramp = pine_far, .set = .one(pine_small), .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = k.tile, .filler_tone = -0.2, .jitter = 0.4, .dither = .noise, .lit = 0.6, .tag = far_tag };
    const tree_line: Ridge = .{ .pts = &.{ .{ 0, 120 }, .{ 60, 117 }, .{ 110, 113 }, .{ 150, 121 }, .{ 178, 126 }, .{ 220, 117 }, .{ 256, 114 } }, .rough = 2.5, .salt = 29 };
    forest(&p, tree_line, 0, W, 134, &pine_far_m, 0.75, 0.3);
    p.light_count = 0;

    // ---- the valley floor, far off: meadow, two fields, haze where it meets the range ----
    p.light(sun_x, 134, 80, 0.3);
    var meadow_m = k.smooth(meadow);
    meadow_m.tag = far_tag;
    meadow_m.cloud = 0.2;
    meadow_m.cloud_scale = 9;
    p.rect(0, 130, W, 172, &meadow_m, .{ .lin = .{ 0, 130, 0.5, 0, 172, 0.72 } });
    var field_m = k.strokes(earth);
    field_m.tag = far_tag;
    field_m.lit = 1;
    p.poly(&.{ .{ 116, 134 }, .{ 146, 133 }, .{ 152, 141 }, .{ 118, 143 } }, &field_m, .{ .lin = .{ 116, 0, 0.6, 152, 0, 0.85 } });
    var field2_m = k.strokes(meadow);
    field2_m.tag = far_tag;
    p.poly(&.{ .{ 120, 144.5 }, .{ 153, 142.5 }, .{ 160, 150 }, .{ 124, 153 } }, &field2_m, .{ .lin = .{ 120, 0, 0.3, 160, 0, 0.5 } });
    var hedge = k.leaves(pine);
    hedge.tag = far_tag;
    p.line(116, 143.5, 153, 141.5, 1.6, &hedge, .{ .flat = 0.35 });
    p.line(153, 133, 161, 150, 1.6, &hedge, .{ .flat = 0.4 });
    for ([_][2]f32{ .{ 132, 131 }, .{ 108, 136 }, .{ 164, 138 }, .{ 112, 150 } }) |t| {
        p.blob(t[0], t[1], 4.2, 4.6, 0.3, &hedge, .{ .rad = .{ t[0] + 3, t[1] - 3, 7, 0.85, 0.25 } });
    }
    veil(&p, 128, 132, 140, 4, mist, 0.36, k.soft, 0.4, 300);
    p.light_count = 0;

    // ---- the cliff on the left, pines on its top, and the fall ----
    const crag_m: Mat = .{ .ramp = rock, .set = crag, .bw = 3, .bh = 2, .stagger = 1, .jitter = 0.34, .dither = .none, .tag = far_tag, .bevel = 0.22, .bevel_width = 2.5 };
    var rock_m = k.smooth(rock);
    rock_m.bevel = 0.3;
    rock_m.bevel_width = 1.5;
    const cliff: bd.Shape = .{ .poly = &.{ .{ 0, 97 }, .{ 40, 92 }, .{ 66, 93 }, .{ 76, 95 }, .{ 88, 95 }, .{ 98, 96 }, .{ 106, 102 }, .{ 108, 120 }, .{ 114, 140 }, .{ 116, 158 }, .{ 0, 158 } } };
    {
        // Rock in beds: the tone runs in tilted bands, each lit along its upper edge, and the
        // whole face turns warm where it comes round to the sun.
        var cy: i32 = 90;
        while (cy < 158) : (cy += 1) {
            var cx: i32 = 0;
            while (cx < 120) : (cx += 1) {
                const fx = ff(cx) + 0.5;
                const fy = ff(cy) + 0.5;
                if (!cliff.has(fx, fy)) continue;
                const bed = @mod(fy + fx * 0.16 + bd.noise(fx, fy, 14, 61) * 9, 11) / 11;
                const round = sat((fx - 40) / 76);
                const tone = 0.3 + round * 0.46 + (0.5 - bed) * 0.4 + (bd.noise(fx, fy, 9, 62) - 0.5) * 0.3 - sat((fy - 140) / 18) * 0.14;
                p.cell(cx, cy, &crag_m, tone);
            }
        }
    }
    for ([_][4]f32{ .{ 62, 100, 60, 146 }, .{ 94, 98, 100, 140 }, .{ 48, 104, 44, 150 }, .{ 104, 112, 110, 150 } }) |c| p.line(c[0], c[1], c[2], c[3], 1.0, &line_dark, .{ .flat = 0.9 });
    const pine_m: Mat = .{ .ramp = pine, .set = .one(pine_tall), .bw = 3, .bh = 3, .stagger = 1, .fill = .all, .filler = k.tile, .filler_tone = -0.25, .jitter = 0.4, .dither = .noise, .lit = 0.6, .tag = far_tag };
    const cliff_trees: Ridge = .{ .pts = &.{ .{ 0, 80 }, .{ 30, 76 }, .{ 56, 81 }, .{ 74, 86 }, .{ 76, 93 }, .{ 88, 93 }, .{ 90, 86 }, .{ 100, 90 }, .{ 104, 97 } }, .rough = 3.5, .salt = 41 };
    forest(&p, cliff_trees, 0, 76, 94, &pine_m, 0.7, 0.25);
    forest(&p, cliff_trees, 88, 104, 97, &pine_m, 0.8, 0.4);
    var ledge = k.grass(turf);
    ledge.tag = far_tag;
    p.rect(0, 93, 76, 95, &ledge, .{ .lin = .{ 0, 0, 0.4, 76, 0, 0.8 } });
    p.rect(88, 94, 105, 96, &ledge, .{ .flat = 0.85 });
    p.blob(70, 118, 5, 2, 0.3, &ledge, .{ .flat = 0.6 });
    p.blob(101, 128, 4, 1.8, 0.3, &ledge, .{ .flat = 0.75 });
    p.blob(60, 134, 6, 2, 0.3, &ledge, .{ .flat = 0.5 });
    var ivy = k.leaves(leafr);
    ivy.tag = far_tag;
    for ([_][4]f32{ .{ 52, 99, 7, 5.5 }, .{ 97, 102, 5, 7 }, .{ 68, 98, 5, 4 }, .{ 45, 152, 9, 6 }, .{ 64, 155, 7, 4 }, .{ 107, 154, 6, 5 } }) |c| {
        p.blob(c[0], c[1], c[2], c[3], 0.4, &ivy, .{ .rad = .{ c[0] + c[2], c[1] - c[3], c[2] * 2.4, 0.66, 0.16 } });
    }
    // The fall: every cell a tall drop, its colour stepped down the height so that the cycle runs.
    var wy: i32 = 93;
    while (wy < 142) : (wy += 1) {
        const spread: i32 = if (wy > 132) 2 else if (wy > 120) 1 else 0;
        var wx: i32 = 78 - spread;
        while (wx < 86 + spread) : (wx += 1) {
            const step = @mod(@divFloor(wy, 2) + @as(i32, @intFromFloat(bd.hash(wx, 0, 5) * 4)), 4);
            p.put(wx, wy, fall.first + @as(u8, @intCast(step)), fall_dot);
            p.tag[@as(usize, @intCast(wy)) * W + @as(usize, @intCast(wx))] = far_tag;
        }
    }

    // ---- the hill on the right, and the mill on it ----
    var hill_m = k.smooth(meadow);
    hill_m.tag = far_tag;
    hill_m.cloud = 0.25;
    hill_m.bevel = 0.3;
    hill_m.bevel_width = 2;
    p.poly(&.{ .{ 170, 140 }, .{ 192, 126 }, .{ 214, 116 }, .{ 236, 111 }, .{ 256, 113 }, .{ 256, 160 }, .{ 170, 160 } }, &hill_m, .{ .lin = .{ 0, 110, 0.75, 0, 150, 0.4 } });
    forest(&p, .{ .pts = &.{ .{ 240, 108 }, .{ 248, 100 }, .{ 256, 96 } }, .rough = 2, .salt = 51 }, 240, W, 124, &pine_m, 0.7, 0.3);
    p.line(200, 141, 221, 117, 1.4, &field_m, .{ .flat = 0.8 });
    for ([_][2]f32{ .{ 196, 131 }, .{ 244, 128 }, .{ 208, 142 } }) |t| p.blob(t[0], t[1], 3.6, 4, 0.3, &hedge, .{ .rad = .{ t[0] + 3, t[1] - 3, 6, 0.85, 0.25 } });
    for ([_][2]i32{ .{ 186, 137 }, .{ 190, 141 }, .{ 232, 124 }, .{ 238, 128 }, .{ 246, 134 } }) |sh| {
        p.put(sh[0], sh[1], white.at(3), k.tile);
        p.put(sh[0] + 1, sh[1], white.at(2), k.tile);
        p.put(sh[0] + 2, sh[1], dark.at(2), k.pix);
    }
    var mill_m = k.smooth(white);
    mill_m.tag = far_tag;
    mill_m.bevel = 0.25;
    var roof_small = k.smooth(roofr);
    roof_small.tag = far_tag;
    p.poly(&.{ .{ 219.5, 114 }, .{ 230.5, 114 }, .{ 228.5, 93 }, .{ 221.5, 93 } }, &mill_m, .{ .lin = .{ 219, 0, 0.25, 231, 0, 0.9 } });
    p.poly(&.{ .{ 220, 93.5 }, .{ 230, 93.5 }, .{ 225, 86 } }, &roof_small, .{ .lin = .{ 220, 0, 0.3, 230, 0, 0.8 } });
    p.rect(224, 109, 226, 114, &line_dark, .{ .flat = 0.9 });
    p.put(225, 100, warm.at(3), k.pane);
    for (0..4) |i| {
        const a = (28.0 + 90.0 * @as(f32, @floatFromInt(i))) * std.math.pi / 180.0;
        const ax = @cos(a);
        const ay = @sin(a);
        p.line(225 - ay * 1.6 + ax * 4, 92 + ax * 1.6 + ay * 4, 225 - ay * 1.6 + ax * 15, 92 + ax * 1.6 + ay * 15, 2.6, &mill_m, .{ .flat = 0.55 });
        p.line(225, 92, 225 + ax * 16, 92 + ay * 16, 1.0, &line_dark, .{ .flat = 0.9 });
    }

    // ---- the village ----
    var v: Village = .{
        .plaster = k.smooth(plaster),
        .stonework = k.bricks(stone),
        .beam = beam,
        .roof = k.shingles(roofr),
        .lit = lit_pane,
        .smoke = mist,
        .soft = k.soft,
    };
    v.plaster.tag = far_tag;
    v.stonework.tag = far_tag;
    v.beam.tag = far_tag;
    v.roof.tag = far_tag;
    v.lit.tag = far_tag;
    var crown = k.leaves(leafr);
    crown.tag = far_tag;
    v.cottage(&p, .{ .x = 188, .y = 147, .w = 15, .wall_h = 8, .roof_h = 7, .seed = 1 }, &v.plaster);
    // The chapel: a tower of small stones under a slate spire.
    var slate_m = k.smooth(slate);
    slate_m.tag = far_tag;
    p.rect(206, 121, 215, 152, &v.stonework, .{ .lin = .{ 206, 0, 0.35, 215, 0, 0.85 } });
    p.poly(&.{ .{ 204.5, 122 }, .{ 216.5, 122 }, .{ 210.5, 101 } }, &slate_m, .{ .lin = .{ 205, 0, 0.2, 216, 0, 0.95 } });
    p.rect(210, 97, 211, 102, &line_dark, .{ .flat = 0.9 });
    p.rect(209, 98, 212, 99, &line_dark, .{ .flat = 0.9 });
    p.rect(209, 126, 212, 130, &line_dark, .{ .flat = 0.9 });
    p.rect(209, 135, 212, 138, &v.lit, .{ .flat = 0.9 });
    p.blob(181, 147, 5, 6, 0.3, &crown, .{ .rad = .{ 184, 144, 8, 0.8, 0.2 } });
    v.cottage(&p, .{ .x = 160, .y = 155, .w = 21, .wall_h = 10, .roof_h = 9, .timber = true, .seed = 2 }, &v.plaster);
    v.cottage(&p, .{ .x = 216, .y = 157, .w = 23, .wall_h = 11, .roof_h = 10, .timber = true, .seed = 4 }, &v.plaster);
    p.blob(240, 148, 6, 7, 0.3, &crown, .{ .rad = .{ 243, 145, 9, 0.8, 0.2 } });
    v.cottage(&p, .{ .x = 186, .y = 160, .w = 19, .wall_h = 11, .roof_h = 9, .seed = 3 }, &v.stonework);
    v.cottage(&p, .{ .x = 240, .y = 164, .w = 22, .wall_h = 12, .roof_h = 10, .seed = 6 }, &v.plaster);
    p.blob(210, 158, 4.5, 5, 0.3, &crown, .{ .rad = .{ 213, 155, 7, 0.8, 0.2 } });
    p.finish();

    // ---- the near banks, then the river cut into them ----
    // Fine grass far off, long blades close to: where one gives way to the other wanders.
    var grass = k.grass(turf);
    grass.tag = grass_tag;
    grass.grain = 0.2;
    grass.cloud = 0.34;
    grass.cloud_scale = 15;
    var lawn = grass;
    lawn.set = fine;
    const banks: bd.Shape = .{ .poly = &.{ .{ 0, 158 }, .{ 70, 156 }, .{ 104, 161 }, .{ 164, 160 }, .{ 256, 166 }, .{ 256, 256 }, .{ 0, 256 } } };
    {
        var y: i32 = 154;
        while (y < H) : (y += 1) {
            var x: i32 = 0;
            while (x < W) : (x += 1) {
                const fx = ff(x) + 0.5;
                const fy = ff(y) + 0.5;
                if (!banks.has(fx, fy)) continue;
                const near = fy > 196 + (bd.noise(fx, fy, 12, 71) - 0.5) * 30;
                p.cell(x, y, if (near) &grass else &lawn, lerp(0.74, 0.3, sat((fy - 158) / 98)));
            }
        }
    }
    const left_bank = [_][2]f32{ .{ 74, 139 }, .{ 72, 146 }, .{ 84, 154 }, .{ 98, 166 }, .{ 110, 182 }, .{ 114, 204 }, .{ 112, 228 }, .{ 108, 256 } };
    const right_bank = [_][2]f32{ .{ 94, 139 }, .{ 104, 146 }, .{ 128, 154 }, .{ 154, 166 }, .{ 182, 184 }, .{ 204, 204 }, .{ 226, 228 }, .{ 246, 256 } };
    var mud = k.smooth(earth);
    mud.tag = grass_tag;
    for (left_bank[2 .. left_bank.len - 1], left_bank[3..]) |a, b| p.line(a[0] - 1, a[1], b[0] - 1, b[1], 2.6, &mud, .{ .flat = 0.3 });
    for (right_bank[2 .. right_bank.len - 1], right_bank[3..]) |a, b| p.line(a[0] + 1, a[1], b[0] + 1, b[1], 2.6, &mud, .{ .flat = 0.42 });
    // The river: the sky at its far end, darker as it comes, darker still under each bank, and
    // ruffled in long flat streaks.
    p.light(sun_x, 172, 60, 0.3);
    var water_m = k.water(water);
    water_m.tag = water_tag;
    water_m.set = .one(try p.add(.{ .name = "ripple", .shape = bd.disc, .size = 1.5, .stretch = 0.42, .core = 0.3, .power = 1.4, .glow = 0.18, .body = 1 }));
    {
        var y: i32 = 139;
        while (y < H) : (y += 1) {
            const fy = ff(y) + 0.5;
            const xl = along(&left_bank, fy);
            const xr = along(&right_bank, fy);
            var x = fi(xl + 0.5);
            while (ff(x) + 0.5 < xr) : (x += 1) {
                const fx = ff(x) + 0.5;
                const shore = @min(fx - xl, xr - fx);
                const down = sat((fy - 139) / 117);
                const ruffle = bd.noise(fx * 0.16, fy * 1.5, 2.4, 55) - 0.5;
                p.dab(x, y, &water_m, lerp(0.84, 0.16, std.math.pow(f32, down, 0.75)) - 0.2 * sat(1 - shore / 7) + ruffle * 0.36);
            }
        }
    }
    p.light_count = 0;
    veil(&p, 82, 141, 13, 6, mist, 1, k.soft, 0.9, 310);
    p.put(80, 139, fall.at(1), k.halo);
    // The sun's road down the water: thick in the middle, thinning out to either side.
    var gy: i32 = 172;
    while (gy < H) : (gy += 1) {
        const half = 4.0 + ff(gy - 172) * 0.17;
        var gx: i32 = 140;
        while (gx < 204) : (gx += 1) {
            if (p.tagAt(gx, gy) != water_tag or @mod(gx + gy, 2) != 0) continue;
            const off = (ff(gx) + 0.5 - sun_x + @sin(ff(gy) * 0.7) * 1.5) / half;
            if (bd.hash(gx, gy, 81) < @exp(-off * off) * 0.9) {
                p.put(gx, gy, glit.first + @as(u8, @intCast(@mod(@divFloor(gx, 2) + gy, 4))), k.dash);
                p.tag[@as(usize, @intCast(gy)) * W + @as(usize, @intCast(gx))] = water_tag;
            }
        }
    }

    // ---- the bridge: a hump of stone on two arches, a lantern at each end and one on the crown ----
    p.light(78, 144, 16, 0.4);
    p.light(120, 136, 18, 0.45);
    p.light(162, 144, 16, 0.4);
    var bridge_m = k.blocks(stone);
    bridge_m.fill = .joints;
    bridge_m.filler = k.mortar;
    var cap_m = k.smooth(stone);
    cap_m.grain = 0.12;
    const Span = struct {
        fn top(x: f32) f32 {
            const u = (x - 120) / 46;
            return 151 - 8 * (1 - u * u);
        }
    };
    var bx: i32 = 74;
    while (bx < 167) : (bx += 1) {
        const fx = ff(bx) + 0.5;
        const u = (fx - 120) / 46;
        const top = Span.top(fx);
        var by = fi(top);
        while (by < 171) : (by += 1) {
            const fy = ff(by) + 0.5;
            var in_arch = false;
            var ring = false;
            var soffit = false;
            var key = false;
            for ([_]f32{ 103, 137 }) |ax| {
                const dx = (fx - ax) / 14.5;
                const dy = (fy - 171) / 14.5;
                const d = dx * dx + dy * dy;
                if (d < 1) {
                    in_arch = true;
                    soffit = d > 0.7 and fy < 165;
                } else if (d < 1.3) {
                    ring = true;
                    key = @abs(fx - ax) < 1.6;
                }
            }
            if (in_arch) {
                if (soffit) p.dab(bx, by, &cap_m, 0.08) else p.dab(bx, by, &water_m, 0.9 - (fy - 157) * 0.03);
            } else if (fy < top + 1) {
                p.dab(bx, by, &cap_m, 0.95);
            } else if (fy < top + 3) {
                p.dab(bx, by, &cap_m, 0.6 + u * 0.12);
            } else if (fy < top + 4) {
                p.dab(bx, by, &cap_m, 0.24);
            } else if (ring) {
                p.dab(bx, by, &cap_m, if (key) 0.88 else 0.68);
            } else p.cell(bx, by, &bridge_m, 0.44 + u * 0.14);
        }
    }
    p.light_count = 0;
    // The pier between the arches comes forward to a point, to part the water.
    var pier = cap_m;
    pier.bevel = 0.3;
    p.poly(&.{ .{ 117.5, 162 }, .{ 122.5, 162 }, .{ 124, 172 }, .{ 120, 174 }, .{ 116, 172 } }, &pier, .{ .lin = .{ 116, 0, 0.3, 124, 0, 0.75 } });
    for ([_]i32{ 78, 120, 161 }) |lx| {
        const top = fi(Span.top(ff(lx) + 0.5));
        p.rect(lx, top - 7, lx + 1, top, &line_dark, .{ .flat = 0.9 });
        p.rect(lx - 1, top - 8, lx + 2, top - 7, &line_dark, .{ .flat = 0.9 });
        p.rect(lx - 1, top - 11, lx + 2, top - 8, &lit_pane, .{ .flat = 0.95 });
        p.rect(lx - 1, top - 12, lx + 2, top - 11, &line_dark, .{ .flat = 0.9 });
        p.put(lx - 2, top - 10, warm.at(3), k.halo);
        p.put(lx + 2, top - 9, warm.at(4), k.glare);
    }
    mirror(&p, 74, 168, 171, 200, 0.9, k.dash);
    p.gainShape(.{ .rect = .{ 86, 171, 156, 175 } }, -0.32);

    // ---- our side of the river ----
    // The path, worn to earth, with flat stones set in it and grass coming in from its edges.
    var dirt = k.smooth(earth);
    dirt.cloud = 0.34;
    dirt.cloud_scale = 6;
    dirt.grain = 0.16;
    dirt.dither = .noise;
    const path = [_][2]f32{ .{ 76, 153 }, .{ 85, 153 }, .{ 88, 176 }, .{ 93, 200 }, .{ 98, 228 }, .{ 102, 256 }, .{ 62, 256 }, .{ 66, 228 }, .{ 70, 200 }, .{ 75, 176 } };
    p.poly(&path, &dirt, .{ .lin = .{ 0, 156, 0.78, 0, 256, 0.34 } });
    for (0..44) |i| {
        const ii: i32 = @intCast(i);
        const y = 166 + bd.hash(ii, 1, 90) * 88;
        const lo = along(path[5..], y) + 2.5;
        const hi = along(path[0..6], y) - 2.5;
        if (hi <= lo) continue;
        const x = lerp(lo, hi, bd.hash(ii, 2, 91));
        p.put(fi(x), fi(y), stone.at(3 + @as(usize, @intFromFloat(bd.hash(ii, 3, 92) * 2.4))), flag);
    }
    for (0..90) |i| {
        const ii: i32 = @intCast(i);
        const y = 158 + bd.hash(ii, 1, 120) * 98;
        const left = bd.hash(ii, 2, 121) < 0.5;
        const x = (if (left) along(path[5..], y) else along(path[0..6], y)) + (bd.hash(ii, 3, 122) - 0.5) * 3.4;
        p.put(fi(x), fi(y), turf.at(2 + @as(usize, @intFromFloat(bd.hash(ii, 4, 123) * 2.9))), k.blade.pick(bd.hash(ii, 5, 124)));
        p.tag[@as(usize, @intCast(fi(y))) * W + @as(usize, @intCast(fi(x)))] = grass_tag;
    }
    // The wall on the far bank, its top course catching the light; rocks at the water's edge; reeds.
    var wall_m = k.cobbles(stone);
    wall_m.bevel = 0.2;
    p.line(168, 165, 256, 199, 6.5, &wall_m, .{ .lin = .{ 166, 0, 0.5, 256, 0, 0.36 } });
    p.line(168, 162, 256, 196, 1.8, &cap_m, .{ .lin = .{ 166, 0, 0.92, 256, 0, 0.7 } });
    p.gainPoly(&.{ .{ 166, 168 }, .{ 256, 203 }, .{ 256, 208 }, .{ 164, 172 } }, -0.26);
    for ([_][4]f32{ .{ 100, 171, 5, 3 }, .{ 158, 172, 4, 2.6 }, .{ 116, 206, 6, 4 }, .{ 208, 212, 6, 3.6 }, .{ 110, 240, 8, 5 }, .{ 234, 242, 8, 5 }, .{ 70, 146, 4, 3 }, .{ 100, 144, 4, 2.6 }, .{ 24, 226, 7, 4 } }) |r| {
        p.blob(r[0], r[1], r[2], r[3], 0.12, &rock_m, .{ .rad = .{ r[0] + r[2] * 0.5, r[1] - r[3] * 0.6, r[2] * 1.8, 0.85, 0.2 } });
        p.gainBlob(r[0] - r[2] * 0.8, r[1] + r[3] * 0.9, r[2] * 1.3, r[3] * 0.9, -0.35);
    }
    for (0..90) |i| {
        const ii: i32 = @intCast(i);
        const y = 174 + bd.hash(ii, 4, 93) * 80;
        const right = bd.hash(ii, 5, 94) < 0.5;
        const x = if (right) along(&right_bank, y) + bd.hash(ii, 6, 95) * 5 else along(&left_bank, y) - bd.hash(ii, 6, 95) * 5;
        p.put(fi(x), fi(y), leafr.at(2 + @as(usize, @intFromFloat(bd.hash(ii, 7, 96) * 3.9))), reed.pick(bd.hash(ii, 8, 97)));
    }
    // Two haycocks beyond the wall, the last of the light on them.
    var hay: Mat = .{ .ramp = earth, .set = .one(k.tile), .grain = 0.22, .dither = .noise, .lit = 0, .bevel = 0.2, .bevel_width = 1.6 };
    hay.tag = far_tag;
    for ([_][3]f32{ .{ 206, 171, 5 }, .{ 228, 176, 6 } }) |h| {
        p.gainBlob(h[0] - h[2], h[1] + 1.5, h[2] * 1.4, 2.2, -0.3);
        p.blob(h[0], h[1] - h[2] * 0.5, h[2], h[2] * 1.15, 0.08, &hay, .{ .rad = .{ h[0] + h[2] * 0.6, h[1] - h[2] * 1.2, h[2] * 2.6, 1.0, 0.62 } });
    }
    // A well by the wall: a ring of small stones, two posts, a roof no bigger than a hat.
    var well = k.bricks(stone);
    well.bevel = 0.2;
    var timber = k.smooth(wood);
    timber.bevel = 0.3;
    var well_roof = k.shingles(roofr);
    p.gainBlob(220, 228, 16, 6, -0.34);
    p.rect(226, 215, 241, 228, &well, .{ .lin = .{ 226, 0, 0.34, 241, 0, 0.8 } });
    p.rect(225, 213, 242, 215, &cap_m, .{ .lin = .{ 225, 0, 0.6, 242, 0, 0.98 } });
    p.rect(227, 200, 229, 213, &timber, .{ .flat = 0.5 });
    p.rect(238, 200, 240, 213, &timber, .{ .flat = 0.7 });
    p.rect(233, 201, 234, 209, &line_dark, .{ .flat = 0.9 });
    p.rect(232, 209, 236, 213, &timber, .{ .lin = .{ 232, 0, 0.4, 236, 0, 0.9 } });
    p.poly(&.{ .{ 222.5, 202 }, .{ 244.5, 202 }, .{ 239, 193 }, .{ 228, 193 } }, &well_roof, .{ .lin = .{ 222, 0, 0.5, 244, 0, 0.92 } });
    var bush = k.leaves(leafr);
    for ([_][4]f32{ .{ 250, 186, 9, 6 }, .{ 196, 178, 5, 3.5 }, .{ 8, 190, 10, 6 } }) |c| {
        p.gainBlob(c[0] - c[2] * 0.6, c[1] + c[3], c[2] * 1.3, c[3] * 0.7, -0.3);
        p.blob(c[0], c[1], c[2], c[3], 0.35, &bush, .{ .rad = .{ c[0] + c[2] * 0.7, c[1] - c[3] * 0.7, c[2] * 2.2, 0.72, 0.16 } });
    }

    // A boat tied up under the wall, a lantern at its bow.
    var hull = k.smooth(wood);
    hull.bevel = 0.3;
    p.poly(&.{ .{ 168, 201 }, .{ 198, 200 }, .{ 195, 207 }, .{ 172, 208 } }, &hull, .{ .lin = .{ 168, 0, 0.3, 198, 0, 0.75 } });
    p.rect(171, 201, 196, 202, &line_dark, .{ .flat = 0.5 });
    p.rect(180, 201, 182, 203, &beam, .{ .flat = 0.8 });
    p.rect(169, 195, 170, 201, &line_dark, .{ .flat = 0.9 });
    p.put(169, 194, warm.at(4), k.pane);
    p.put(169, 193, warm.at(3), k.glow_small);
    p.line(198, 201, 206, 198, 0.8, &line_dark, .{ .flat = 0.9 });
    p.rect(206, 194, 207, 200, &beam, .{ .flat = 0.6 });
    for (0..22) |i| {
        const ii: i32 = @intCast(i);
        const x = 170 + @as(i32, @intFromFloat(bd.hash(ii, 1, 98) * 26));
        const y = 208 + @as(i32, @intFromFloat(bd.hash(ii, 2, 99) * 6));
        if (p.tagAt(x, y) == water_tag) p.put(x, y, if (bd.hash(ii, 3, 100) < 0.2) warm.at(3) else wood.at(1 + @as(usize, @intCast(i % 2))), k.dash);
    }

    // A bench to watch the river from: a split log on two stumps.
    p.gainBlob(44, 193, 14, 4, -0.34);
    p.rect(39, 187, 42, 192, &timber, .{ .lin = .{ 39, 0, 0.3, 42, 0, 0.7 } });
    p.rect(54, 187, 57, 192, &timber, .{ .lin = .{ 54, 0, 0.3, 57, 0, 0.7 } });
    p.rect(36, 185, 60, 187, &timber, .{ .lin = .{ 36, 0, 0.5, 60, 0, 0.92 } });
    p.rect(36, 187, 60, 188, &line_dark, .{ .flat = 0.9 });

    // The signpost: two boards and a lantern hung over the path.
    var board = k.planks(wood);
    board.bh = 3;
    board.bevel = 0.25;
    var post = k.smooth(wood);
    post.bevel = 0.35;
    p.rect(58, 199, 61, 239, &post, .{ .lin = .{ 58, 0, 0.3, 61, 0, 0.8 } });
    p.poly(&.{ .{ 52, 203 }, .{ 72, 203 }, .{ 76.5, 206.5 }, .{ 72, 210 }, .{ 52, 210 } }, &post, .{ .lin = .{ 52, 0, 0.45, 76, 0, 0.9 } });
    p.poly(&.{ .{ 67, 214 }, .{ 50, 214 }, .{ 45.5, 217.5 }, .{ 50, 221 }, .{ 67, 221 } }, &post, .{ .lin = .{ 46, 0, 0.3, 67, 0, 0.7 } });
    for ([_][2]i32{ .{ 55, 206 }, .{ 57, 206 }, .{ 60, 206 }, .{ 63, 206 }, .{ 64, 206 }, .{ 67, 206 }, .{ 70, 206 }, .{ 53, 217 }, .{ 55, 217 }, .{ 56, 217 }, .{ 59, 217 }, .{ 62, 217 }, .{ 64, 217 } }) |g| p.put(g[0], g[1], wood.at(0), k.pix);
    p.line(60, 199.5, 71, 196.5, 1.0, &line_dark, .{ .flat = 0.9 });
    p.rect(70, 197, 71, 199, &line_dark, .{ .flat = 0.9 });
    p.rect(69, 199, 72, 200, &line_dark, .{ .flat = 0.9 });
    p.rect(69, 200, 72, 204, &lit_pane, .{ .flat = 0.92 });
    p.rect(69, 204, 72, 205, &line_dark, .{ .flat = 0.9 });
    p.put(68, 202, warm.at(3), k.halo);
    p.put(72, 201, warm.at(4), k.glare);
    p.gainBlob(72, 230, 28, 13, 0.36);
    p.gainPoly(&.{ .{ 58, 238 }, .{ 62, 238 }, .{ 50, 256 }, .{ 44, 256 } }, -0.3);
    // Late light across the banks; the tree's own shade, dappled, on ours; the corners let go dark.
    p.gainBlob(90, 184, 38, 14, 0.3);
    p.gainBlob(206, 186, 38, 13, 0.3);
    p.gainBlob(236, 214, 26, 12, 0.2);
    p.gainBlob(150, 164, 60, 8, 0.16);
    for ([_][5]f32{ .{ 22, 204, 26, 12, -0.24 }, .{ 40, 240, 30, 12, -0.22 }, .{ 10, 172, 20, 9, -0.2 }, .{ 54, 180, 14, 6, -0.14 }, .{ 0, 256, 60, 26, -0.2 }, .{ 256, 256, 60, 26, -0.26 }, .{ 36, 216, 6, 3, 0.3 }, .{ 16, 188, 5, 2.4, 0.3 }, .{ 48, 196, 4, 2, 0.26 } }) |g| p.gainBlob(g[0], g[1], g[2], g[3], g[4]);
    p.finish();

    // Flowers in drifts, and a ring of mushrooms by the tree.
    for ([_][3]f32{ .{ 30, 196, 0 }, .{ 84, 244, 1 }, .{ 104, 190, 2 }, .{ 40, 232, 3 }, .{ 226, 214, 1 }, .{ 246, 236, 0 }, .{ 20, 176, 4 }, .{ 68, 172, 2 }, .{ 200, 186, 3 } }) |c| {
        for (0..11) |i| {
            const ii: i32 = @intCast(i);
            const x = fi(c[0] + (bd.hash(ii, fi(c[0]), 101) - 0.5) * 22);
            const y = fi(c[1] + (bd.hash(ii, fi(c[1]), 102) - 0.5) * 12);
            if (p.tagAt(x, y) != grass_tag) continue;
            const h = bd.hash(ii, fi(c[0]), 103);
            p.put(x, y, bloom.at(@intFromFloat(c[2])), if (h < 0.4) flower_star else if (h < 0.75) flower_plus else flower_dot);
        }
    }
    var cap_red: Mat = .{ .ramp = roofr, .set = .one(k.tile), .lit = 0, .bevel = 0.3 };
    cap_red.dither = .none;
    for ([_][3]f32{ .{ 54, 244, 3.6 }, .{ 61, 249, 2.6 }, .{ 49, 251, 2.2 } }) |m| {
        const mx = fi(m[0]);
        const my = fi(m[1]);
        p.rect(mx - 1, my, mx + 1, my + fi(m[2]), &line_dark, .{ .flat = 0.5 });
        p.rect(mx - 1, my, mx + 1, my + fi(m[2]), &mill_m, .{ .flat = 0.7 });
        p.blob(m[0], m[1] - 0.4, m[2], m[2] * 0.62, 0, &cap_red, .{ .rad = .{ m[0] + 1, m[1] - 2, m[2] * 1.6, 0.86, 0.5 } });
        p.put(mx - 1, my - 1, white.at(3), flower_dot);
        p.put(mx + 1, my - 2, white.at(3), flower_dot);
    }

    // ---- the tree that frames it: bark in upright strokes, boughs, leaves two cells across ----
    const bark_m: Mat = .{ .ramp = bark, .set = .one(bark_dot), .grain = 0.2, .dither = .noise, .lit = 0 };
    const trunk: bd.Shape = .{ .poly = &.{ .{ 0, 256 }, .{ 8, 224 }, .{ 14, 180 }, .{ 16, 140 }, .{ 18, 92 }, .{ 34, 92 }, .{ 35, 140 }, .{ 37, 180 }, .{ 42, 224 }, .{ 52, 256 } } };
    var ty: i32 = 92;
    while (ty < H) : (ty += 1) {
        var tx: i32 = 0;
        while (tx < 54) : (tx += 1) {
            const fx = ff(tx) + 0.5;
            const fy = ff(ty) + 0.5;
            if (!trunk.has(fx, fy)) continue;
            if (@mod(ty + @as(i32, @intFromFloat(bd.hash(tx, 0, 110) * 3)), 3) != 1) {
                p.put(tx, ty, 0, 0);
                continue;
            }
            const rim: f32 = if (!trunk.has(fx + 1.2, fy)) 0.44 else if (!trunk.has(fx + 3.2, fy)) 0.2 else 0;
            const across = sat((fx - 8) / 34);
            p.dab(tx, ty, &bark_m, 0.16 + across * 0.34 + rim + (bd.noise(fx, fy * 0.3, 3, 111) - 0.5) * 0.25);
        }
    }
    // Somebody lives in it.
    p.ellipse(27, 150, 3.4, 4.6, &line_dark, .{ .flat = 0.1 });
    p.put(26, 150, warm.at(3), flower_dot);
    p.put(28, 150, warm.at(3), flower_dot);
    var bough = k.smooth(bark);
    bough.lit = 0;
    bough.bevel = 0.3;
    for ([_][5]f32{ .{ 24, 98, 8, 58, 8 }, .{ 30, 98, 64, 56, 7 }, .{ 64, 56, 104, 33, 4.5 }, .{ 104, 33, 142, 21, 2.6 }, .{ 62, 58, 60, 18, 4 }, .{ 38, 84, 84, 73, 3.2 } }) |b| {
        p.line(b[0], b[1], b[2], b[3], b[4], &bough, .{ .lin = .{ b[0], b[1], 0.3, b[2], b[3], 0.45 } });
    }
    p.sun = .{ 0.75, 0.65 };
    const canopy: Mat = .{ .ramp = leafr, .set = big_leaf, .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = k.tile, .filler_tone = -0.22, .jitter = 0.3, .cloud = 0.45, .cloud_scale = 7, .dither = .noise, .lit = 0, .bevel = 0.42, .bevel_width = 2.4, .salt = 7 };
    for ([_][4]f32{ .{ 18, 22, 40, 26 }, .{ 70, 14, 36, 18 }, .{ 118, 10, 30, 12 }, .{ 158, 5, 20, 7 }, .{ 4, 62, 18, 22 }, .{ 58, 44, 18, 9 }, .{ 100, 33, 16, 7 }, .{ 86, 77, 13, 6 }, .{ 140, 23, 11, 5 } }) |c| {
        p.blob(c[0], c[1], c[2], c[3], 0.28, &canopy, .{ .lin = .{ 0, 0, 0.1, 150, 80, 0.56 } });
    }
    p.sun = .{ 0.7, -0.7 };

    // Ferns in the corners, nearest of all.
    var fern = k.grass(leafr);
    fern.lit = 0;
    fern.bevel = 0.3;
    p.blob(8, 252, 16, 9, 0.4, &fern, .{ .flat = 0.14 });
    p.blob(250, 254, 14, 8, 0.4, &fern, .{ .flat = 0.2 });
    p.sun = .{ -0.6, -0.8 };
    for ([_][4]f32{ .{ 252, 240, 12, 9 }, .{ 236, 254, 12, 6 } }) |c| p.blob(c[0], c[1], c[2], c[3], 0.3, &canopy, .{ .lin = .{ 256, 256, 0.06, 226, 226, 0.4 } });
    p.sun = .{ 0.7, -0.7 };

    // Fireflies, where it is dark enough to see them.
    for ([_][2]i32{ .{ 44, 186 }, .{ 26, 208 }, .{ 76, 214 }, .{ 88, 238 }, .{ 12, 150 }, .{ 50, 164 }, .{ 100, 224 }, .{ 236, 222 }, .{ 216, 244 }, .{ 66, 246 }, .{ 34, 170 }, .{ 6, 232 } }, 0..) |f, i| {
        p.put(f[0], f[1], fly.first + @as(u8, @intCast(i % 4)), firefly);
        p.put(f[0] + 1, f[1], fly.first + @as(u8, @intCast(i % 4)), firefly_glow);
    }
    return doc;
}

pub fn main(init: std.process.Init) !void {
    try bd.emit(init, "valley", make);
}
