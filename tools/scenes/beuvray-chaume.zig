//! `samples/backdrops/beuvray-chaume.glow` (`zig build scene-beuvray-chaume`): the view from la
//! Chaume, the meadow on top of Mont Beuvray, at sunrise in October, 256 cells a side.
//!
//! We look south-east, into the light. From the back: the Alps as a cut-out against the dawn, Mont
//! Blanc the dome that stands over the rest, and the Jura a flat bar under them; the plain of the
//! Saône lost in haze; then the hills of the Autunois one behind another, each paler than the one
//! before, with fog lying in every valley between them and Autun's spire coming out of it; the
//! bocage at the mountain's foot, a field at a time, with the village of Saint-Léger; the beech
//! woods of the Beuvray's own shoulders, in their autumn; and the Chaume itself, frosted, with its
//! chapel, its cross, the table that names what is seen, and the old beech that frames it.

const std = @import("std");
const glow = @import("glow");
const bd = @import("backdrops");
const Painter = bd.Painter;
const Mat = bd.Mat;
const Ramp = bd.Ramp;
const Kit = bd.Kit;

const W = 256;
const H = 256;
const sun_x = 186.0;
const sun_y = 100.0;

// Tags: what a later pass needs to know about a cell.
const far_tag = 1;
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
fn frac(v: f32) f32 {
    return v - @floor(v);
}
fn mark(p: *Painter, x: i32, y: i32, tag: u8) void {
    if (p.inside(x, y)) p.tag[@as(usize, @intCast(y)) * W + @as(usize, @intCast(x))] = tag;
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
                    const t = (x - a[0]) / (b[0] - a[0]);
                    y = lerp(a[1], b[1], t * t * (3 - 2 * t));
                    break;
                }
            }
        }
        return y + r.rough * ((bd.noise(x, 0.5, 11, r.salt) - 0.5) * 2 + (bd.noise(x, 0.5, 4, r.salt + 1) - 0.5));
    }
};

const Faces = struct {
    lit: f32,
    shade: f32,
    /// The tone everything goes to at the foot, and over how many cells.
    foot: f32,
    fade: f32,
    /// How much the top cells of the skyline catch the light from behind.
    rim: f32 = 0,
};

/// A range under a ridge. Which way a cell faces is read from the ridge above and a little to the
/// side of it: where the skyline falls towards the sun the slope is lit, where it rises, shaded.
fn range(p: *Painter, r: Ridge, y_base: i32, m: *const Mat, f: Faces) void {
    var x: i32 = 0;
    while (x < W) : (x += 1) {
        const fx = ff(x) + 0.5;
        const t = r.top(fx);
        const side: f32 = if (fx < sun_x) 1 else -1;
        var y: i32 = @max(fi(t), 0);
        while (y < y_base) : (y += 1) {
            const fy = ff(y) + 0.5;
            const depth = fy - t;
            const xs = fx + depth * 0.45 * side;
            const fall = (r.top(xs + 2.5) - r.top(xs - 2.5)) * side;
            const face = sat(0.5 + fall * 0.3 + (bd.noise(fx, fy, 6, r.salt + 9) - 0.5) * 0.5);
            const fade = sat(depth / f.fade);
            const rim = f.rim * sat(1 - depth / 1.6);
            p.dab(x, y, m, lerp(lerp(f.shade, f.lit, face), f.foot, fade * fade) + rim);
        }
    }
}

/// Fog lying in a valley: flat on top, frayed along that top, brightest under the sun.
fn fog(p: *Painter, top: Ridge, y_base: i32, m: *const Mat, tone: f32, x0: i32, x1: i32) void {
    var x = x0;
    while (x < x1) : (x += 1) {
        const fx = ff(x) + 0.5;
        const t = top.top(fx);
        var y: i32 = fi(t);
        while (y < y_base) : (y += 1) {
            const fy = ff(y) + 0.5;
            const depth = fy - t;
            if (depth < 2.5 and bd.hash(x, y, top.salt + 5) > 0.3 + depth * 0.28) continue;
            const off = (fx - sun_x) / 80;
            const swell = bd.noise(fx * 0.5, fy * 1.6, 5, top.salt + 6) - 0.5;
            p.dab(x, y, m, tone + 0.26 * @exp(-off * off) + swell * 0.26 + 0.2 * sat(1 - depth / 2.5) - depth * 0.022);
        }
    }
}

/// Woods seen from above and far: crowns on a lattice, the kind of tree changing in patches.
fn woods(p: *Painter, r: Ridge, x0: i32, x1: i32, y_base: i32, mats: []const *const Mat, top_tone: f32, base_tone: f32, fade: f32) void {
    var x = x0;
    while (x < x1) : (x += 1) {
        const fx = ff(x) + 0.5;
        const t = r.top(fx);
        var y = @max(fi(t), 0);
        while (y < y_base) : (y += 1) {
            const fy = ff(y) + 0.5;
            const kind = bd.noise(fx, fy * 1.6, 9, r.salt + 20) * 0.75 + bd.hash(@divFloor(x, 3), @divFloor(y, 3), r.salt + 21) * 0.25;
            const m = mats[@min(@as(usize, @intFromFloat(kind * @as(f32, @floatFromInt(mats.len)))), mats.len - 1)];
            const depth = fy - t;
            // The slope rolls; its crests take the low sun, and the very skyline is rimmed with it.
            const roll = bd.noise(fx * 0.7, fy * 1.8, 10, r.salt + 22) - 0.5;
            const toward = sat(1 - @abs(fx - sun_x) / 150);
            p.cell(x, y, m, lerp(top_tone, base_tone, sat(depth / fade)) + roll * 0.42 + toward * 0.12 + 0.22 * sat(1 - depth / 2.2));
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

/// A long thin cloud: a bar with a frayed outline, dark above, lit from below.
fn cloudBar(p: *Painter, cx: f32, cy: f32, w: f32, h: f32, m: *const Mat) void {
    const tone: bd.Tone = .{ .lin = .{ 0, cy - h, 0.1, 0, cy + h * 0.8, 0.95 } };
    p.blob(cx, cy, w / 2, h, 0.35, m, tone);
    p.blob(cx - w * 0.2, cy - h * 0.5, w * 0.22, h * 0.9, 0.4, m, tone);
    p.blob(cx + w * 0.24, cy - h * 0.3, w * 0.18, h * 0.7, 0.4, m, tone);
}

const House = struct { x: i32, y: i32, w: i32, wall_h: i32, roof_h: i32, lit: bool = false };

fn make(gpa: std.mem.Allocator) !glow.Document {
    var doc = try bd.newSceneSized(gpa, W, H, 8, "#0a0a18");
    errdefer doc.deinit();
    doc.bloom = 0.6;
    var p = Painter.init(&doc);
    const k = try Kit.init(&p, true);
    p.sun = .{ 0.6, -0.8 };

    // ---- colours: every ramp runs from its shadow to its light ----
    const sky = try p.ramp(&.{ "#1a2252", "#2e3a7a", "#52549c", "#8a6aa8", "#c8849c", "#f2a684", "#ffcc84", "#ffeeb4" });
    const cloud = try p.ramp(&.{ "#4a4488", "#7a5a9c", "#b4709c", "#ec8c84", "#ffb878", "#ffe6a8" });
    const sunr = try p.ramp(&.{ "#ffd070", "#fff0a8", "#fffdf0" });
    const alps = try p.ramp(&.{ "#8c6ca8", "#a07cb0", "#bc90b4", "#e0acb0" });
    const jura = try p.ramp(&.{ "#9a7cb0", "#b48cb4", "#d4a4b4" });
    const mist = try p.ramp(&.{ "#a488b4", "#c8a0b8", "#eebab4", "#ffd8b0", "#fff0d0" });
    const hill_a = try p.ramp(&.{ "#a890bc", "#bc9cbc", "#d4acb8", "#eebab4" });
    const hill_b = try p.ramp(&.{ "#8478b0", "#9c86b4", "#bc9ab4", "#eebab4" });
    const hill_c = try p.ramp(&.{ "#5c5ea0", "#746ca8", "#947eac", "#c098ac", "#eebab4" });
    const hill_d = try p.ramp(&.{ "#34387a", "#4c4a8c", "#745e92", "#a4788a", "#d09880", "#f8c490" });
    const copper = try p.ramp(&.{ "#241630", "#4a2034", "#7e3430", "#b85428", "#e88828", "#ffc050", "#fff09c" });
    const golden = try p.ramp(&.{ "#1e2234", "#3c3a34", "#6c5c2c", "#a48828", "#dcb438", "#ffe068", "#fff8b4" });
    const green = try p.ramp(&.{ "#101c30", "#183436", "#285234", "#4a7436", "#84983c", "#c8bc50" });
    const pasture = try p.ramp(&.{ "#2c3c66", "#3c5870", "#54786c", "#80986a", "#b8b870", "#f0d888" });
    const stubble = try p.ramp(&.{ "#5a4a5c", "#8c6c5c", "#c09860", "#e8c878", "#fff0a8" });
    const earth = try p.ramp(&.{ "#2a1c30", "#4a2c30", "#744834", "#a87044", "#dca860" });
    const chaume = try p.ramp(&.{ "#141a30", "#1e3040", "#324c44", "#5a7048", "#98984c", "#dcc470", "#fff2b4" });
    const bark = try p.ramp(&.{ "#100c18", "#201a2c", "#383046", "#5c5064", "#8c7c84", "#d0a884", "#ffdc98" });
    const moss = try p.ramp(&.{ "#101c1c", "#1c3824", "#34582c", "#648034", "#a8b048" });
    const stone = try p.ramp(&.{ "#18142a", "#2c2644", "#4a4060", "#74687c", "#ac9890", "#ecc8a0", "#fff0c8" });
    const slate = try p.ramp(&.{ "#141830", "#222c50", "#384874", "#5c6c98", "#98a0c0" });
    const tile = try p.ramp(&.{ "#2a1424", "#522028", "#8a3a2c", "#c06038", "#f09858" });
    const plaster = try p.ramp(&.{ "#544868", "#806880", "#b08e8c", "#e4bc98", "#ffe8bc" });
    const warm = try p.ramp(&.{ "#5c2410", "#a8481c", "#f08c2c", "#ffd060", "#fff6b8" });
    const dark = try p.ramp(&.{ "#08070f", "#120e1e", "#1e1830" });
    const white = try p.ramp(&.{ "#6a6088", "#a898b4", "#e4d4d8", "#fffaf0" });
    const pond = try p.ramp(&.{ "#6a5ca0", "#b07ca4", "#f0a890", "#ffe0a0" });
    const bloom = try p.ramp(&.{ "#b890f0", "#e0c0ff", "#fff4ff", "#ffd860" });
    const rust = try p.ramp(&.{ "#160e1c", "#341a22", "#5c2c22", "#8c4a24", "#bc7430", "#eca84c" });
    // The last stars, going out.
    const starr = try p.ramp(&.{ "#fffaf0", "#c8b8e0", "#8a7cc0", "#c8b8e0" });
    try doc.cycles.append(gpa, .{ .from = starr.first, .to = starr.first + starr.len - 1, .ms = 700, .mode = .forward, .smooth = true });
    // Leaves coming down: one entry in six is a leaf, the others nothing, and the run turns.
    const drop = try p.ramp(&.{ "#f08c28", "#f08c2800", "#e8a03000", "#ffc05000", "#ffc05000", "#f08c2800" });
    try doc.cycles.append(gpa, .{ .from = drop.first, .to = drop.first + drop.len - 1, .ms = 260, .mode = .forward, .smooth = true });
    // The lamps of the town under the fog, and of the village.
    const lamp = try p.ramp(&.{ "#fff2a8", "#ffc860", "#f09040", "#c06838" });
    try doc.cycles.append(gpa, .{ .from = lamp.first, .to = lamp.first + lamp.len - 1, .ms = 520, .mode = .pingpong, .smooth = true });
    // The sun on the pond.
    const glint = try p.ramp(&.{ "#fffbe0", "#ffe0a0", "#f0a890", "#ffe0a0" });
    try doc.cycles.append(gpa, .{ .from = glint.first, .to = glint.first + glint.len - 1, .ms = 240, .mode = .forward, .smooth = true });

    // ---- splats of this scene's own ----
    const sun_dot = try p.add(.{ .name = "sun", .shape = bd.disc, .size = 1.2, .core = 0.5, .power = 1.5, .glow = 0.5, .body = 1, .weight = 6 });
    const aura = try p.add(.{ .name = "aura", .shape = bd.disc, .size = 16, .core = 0, .power = 2.6, .glow = 0.4, .body = 0 });
    const crown_small = try p.add(.{ .name = "far crown", .shape = bd.disc, .size = 1.25, .core = 0.5, .power = 1.4, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 });
    const crown = try p.turned(.{ .name = "crown", .shape = bd.hexagon, .size = 1.9, .stretch = 0.82, .core = 0.5, .power = 1.4, .glow = 0, .body = 1 }, 4, 0, 50);
    const big_leaf = try p.turned(.{ .name = "big leaf", .shape = k.leaf_shape, .size = 1.9, .core = 0.5, .power = 1.4, .glow = 0, .body = 1, .dx = 0.5, .dy = 0.5 }, 8, -80, 80);
    const lone_leaf = try p.turned(.{ .name = "falling leaf", .shape = k.leaf_shape, .size = 1.0, .core = 0.5, .power = 1.4, .glow = 0.15, .body = 1, .weight = 14 }, 4, -70, 70);
    const frond = try p.turned(.{ .name = "frond", .shape = k.leaf_shape, .size = 0.7, .stretch = 3.4, .core = 0.5, .power = 1.3, .glow = 0, .body = 1, .dy = -0.9, .weight = 3 }, 6, -58, 58);
    const flower_star = try p.add(.{ .name = "flower", .shape = bd.star, .size = 0.8, .core = 0.5, .power = 1.3, .glow = 0.25, .body = 1, .weight = 12 });
    const flower_dot = try p.add(.{ .name = "bud", .shape = bd.disc, .size = 0.45, .core = 0.6, .power = 1.3, .glow = 0.2, .body = 1, .weight = 12 });
    const lamp_dot = try p.add(.{ .name = "lamp", .shape = bd.disc, .size = 0.5, .core = 0.5, .power = 1.4, .glow = 1.3, .body = 1, .weight = 10 });
    const ripple = try p.add(.{ .name = "ripple", .shape = bd.disc, .size = 1.5, .stretch = 0.4, .core = 0.3, .power = 1.4, .glow = 0.3, .body = 1, .weight = 3 });
    // Grass too far off to show its blades: soft upright dabs that run into one another.
    const fine = try p.turned(.{ .name = "tuft", .shape = k.leaf_shape, .size = 0.86, .stretch = 1.9, .core = 0.5, .power = 1.3, .glow = 0, .body = 1, .dy = -0.2 }, 5, -22, 22);

    // ---- surfaces ----
    const line_dark = k.flat(dark);
    const lit_pane = k.panes(warm);

    // ---- the sky: night still at the top, the day coming up under it ----
    p.light(sun_x, sun_y, 130, 0.34);
    var sky_m = k.strokes(sky);
    sky_m.tag = far_tag;
    sky_m.lit = 1;
    p.rect(0, 0, W, 114, &sky_m, .{ .lin = .{ 0, 0, 0.0, 0, 106, 0.9 } });
    for ([_][2]i32{ .{ 60, 8 }, .{ 96, 20 }, .{ 138, 6 }, .{ 172, 16 }, .{ 206, 9 }, .{ 236, 24 }, .{ 118, 34 }, .{ 224, 44 }, .{ 82, 40 } }) |s| p.put(s[0], s[1], starr.first + @as(u8, @intCast(@mod(s[0], 4))), k.twinkle);
    // The last of the moon.
    const moon_m: Mat = .{ .ramp = white, .set = .one(sun_dot), .lit = 0, .dither = .none, .tag = far_tag };
    {
        var my: i32 = 20;
        while (my < 34) : (my += 1) {
            var mx: i32 = 196;
            while (mx < 212) : (mx += 1) {
                const dx = ff(mx) + 0.5 - 204;
                const dy = ff(my) + 0.5 - 27;
                const cut_x = dx - 3.2;
                const cut_y = dy + 1.6;
                if (dx * dx + dy * dy < 30 and cut_x * cut_x + cut_y * cut_y > 27) p.dab(mx, my, &moon_m, 0.95);
            }
        }
    }
    const cloud_m: Mat = .{ .ramp = cloud, .set = .one(k.soft), .lit = 1, .cloud = 0.2, .cloud_scale = 5, .dither = .noise, .tag = far_tag };
    for ([_][4]f32{ .{ 150, 58, 70, 2.6 }, .{ 222, 66, 60, 2.2 }, .{ 98, 72, 46, 2.0 }, .{ 176, 78, 54, 1.8 }, .{ 236, 84, 44, 1.5 }, .{ 128, 86, 40, 1.4 }, .{ 70, 60, 34, 2.2 }, .{ 200, 46, 40, 2.4 }, .{ 110, 46, 30, 1.8 }, .{ 160, 90, 36, 1.1 }, .{ 232, 94, 30, 1.0 } }) |c| {
        cloudBar(&p, c[0], c[1], c[2], c[3], &cloud_m);
    }
    p.light_count = 0;
    // Cranes going south, in their long uneven V.
    {
        const bird = [_]bd.Key{.{ .ch = 'x', .color = dark.at(2), .splat = k.pix }};
        p.sprite(150, 40, &.{ "x.x", ".x." }, &bird);
        for (1..8) |i| {
            const n: i32 = @intCast(i);
            p.sprite(150 - n * 5, 40 - n * 2 - @mod(n, 2), &.{ "x.x", ".x." }, &bird);
            if (i < 5) p.sprite(150 - n * 5 + 1, 40 + n * 3, &.{ "x.x", ".x." }, &bird);
        }
    }

    // ---- the sun, just clear of the mountains ----
    const sun_m: Mat = .{ .ramp = sunr, .set = .one(sun_dot), .lit = 0, .dither = .noise, .tag = far_tag };
    p.ellipse(sun_x, sun_y, 6.5, 6.5, &sun_m, .{ .rad = .{ sun_x, sun_y, 6.5, 1.0, 0.6 } });
    p.put(fi(sun_x), fi(sun_y) - 5, sunr.at(1), aura);
    p.put(fi(sun_x) - 6, fi(sun_y) - 2, sunr.at(0), aura);
    p.put(fi(sun_x) + 6, fi(sun_y) - 2, sunr.at(0), aura);

    // ---- the very far: the Alps, Mont Blanc over them, and the Jura a bar in front ----
    var alps_m = k.smooth(alps);
    alps_m.tag = far_tag;
    alps_m.lit = 0;
    alps_m.grain = 0.03;
    const alps_ridge: Ridge = .{ .pts = &.{ .{ 0, 109 }, .{ 40, 108.5 }, .{ 52, 106.5 }, .{ 58, 107.5 }, .{ 66, 105 }, .{ 72, 106.5 }, .{ 80, 104 }, .{ 86, 105.5 }, .{ 93, 102.5 }, .{ 98, 104 }, .{ 104, 100.5 }, .{ 109, 98.6 }, .{ 114, 97 }, .{ 119, 96.6 }, .{ 124, 98.4 }, .{ 129, 101.5 }, .{ 134, 103 }, .{ 139, 101.6 }, .{ 144, 104 }, .{ 151, 102.6 }, .{ 158, 105 }, .{ 166, 104 }, .{ 176, 106.5 }, .{ 190, 105.4 }, .{ 204, 107 }, .{ 220, 105.8 }, .{ 238, 107.4 }, .{ 256, 106.6 } }, .rough = 0.5, .salt = 3 };
    range(&p, alps_ridge, 110, &alps_m, .{ .lit = 0.8, .shade = 0.15, .foot = 0.95, .fade = 10, .rim = 0.25 });
    var jura_m = k.smooth(jura);
    jura_m.tag = far_tag;
    jura_m.lit = 0;
    jura_m.grain = 0.03;
    const jura_ridge: Ridge = .{ .pts = &.{ .{ 0, 109.6 }, .{ 70, 109 }, .{ 130, 108.6 }, .{ 200, 109.4 }, .{ 256, 109 } }, .rough = 0.4, .salt = 5 };
    range(&p, jura_ridge, 113, &jura_m, .{ .lit = 0.4, .shade = 0.2, .foot = 0.9, .fade = 5 });
    // The plain between, which is only haze.
    var mist_m: Mat = .{ .ramp = mist, .set = .one(k.soft), .lit = 0, .dither = .noise, .tag = far_tag };
    mist_m.grain = 0.05;
    fog(&p, .{ .pts = &.{ .{ 0, 111.5 }, .{ 256, 111.5 } }, .rough = 0.5, .salt = 7 }, 122, &mist_m, 0.52, 0, W);

    // ---- the hills, one behind another, and the fog between ----
    var a_m = k.smooth(hill_a);
    a_m.tag = far_tag;
    a_m.lit = 0;
    a_m.grain = 0.04;
    range(&p, .{ .pts = &.{ .{ 0, 117 }, .{ 34, 114 }, .{ 66, 118 }, .{ 100, 113.5 }, .{ 128, 117 }, .{ 156, 118.5 }, .{ 188, 116 }, .{ 222, 113 }, .{ 256, 117 } }, .rough = 1.4, .salt = 11 }, 128, &a_m, .{ .lit = 0.5, .shade = 0.1, .foot = 1.0, .fade = 10, .rim = 0.2 });
    fog(&p, .{ .pts = &.{ .{ 0, 122 }, .{ 110, 123.5 }, .{ 256, 122.5 } }, .rough = 1.3, .salt = 13 }, 132, &mist_m, 0.48, 0, W);
    var b_m = k.smooth(hill_b);
    b_m.tag = far_tag;
    b_m.lit = 0;
    b_m.grain = 0.04;
    range(&p, .{ .pts = &.{ .{ 0, 127 }, .{ 28, 121 }, .{ 50, 119.5 }, .{ 76, 125 }, .{ 104, 128 }, .{ 138, 126.5 }, .{ 168, 129 }, .{ 198, 124 }, .{ 224, 121.5 }, .{ 256, 126 } }, .rough = 1.8, .salt = 17 }, 142, &b_m, .{ .lit = 0.56, .shade = 0.08, .foot = 1.0, .fade = 13, .rim = 0.24 });
    fog(&p, .{ .pts = &.{ .{ 0, 133 }, .{ 90, 134.5 }, .{ 170, 134 }, .{ 256, 132.5 } }, .rough = 1.7, .salt = 19 }, 146, &mist_m, 0.44, 0, W);
    // Autun under the fog: the cathedral's spire stands out of it, and a few roofs, and lamps.
    {
        var town = k.smooth(hill_c);
        town.lit = 0;
        town.grain = 0;
        town.tag = far_tag;
        const roofs = [_][3]f32{ .{ 146, 5, 1.6 }, .{ 151, 6, 2.4 }, .{ 157, 5, 2 }, .{ 170, 6, 2.6 }, .{ 176, 5, 1.8 }, .{ 181, 4, 1.4 } };
        for (roofs) |r| p.poly(&.{ .{ r[0], 141 }, .{ r[0] + r[1], 141 }, .{ r[0] + r[1], 141 - r[2] }, .{ r[0] + r[1] * 0.5, 139.6 - r[2] * 1.5 }, .{ r[0], 141 - r[2] } }, &town, .{ .flat = 0.2 });
        // Saint-Lazare: the nave, two stubs of towers at the west, and the spire over the crossing.
        p.rect(158, 136, 170, 141, &town, .{ .flat = 0.05 });
        p.rect(158, 133, 160, 141, &town, .{ .flat = 0.05 });
        p.rect(161, 134, 163, 141, &town, .{ .flat = 0.05 });
        p.poly(&.{ .{ 165, 137 }, .{ 169, 137 }, .{ 167, 125 } }, &town, .{ .flat = 0.0 });
        fog(&p, .{ .pts = &.{ .{ 138, 139.6 }, .{ 190, 139.4 } }, .rough = 0.8, .salt = 21 }, 146, &mist_m, 0.46, 138, 190);
        for ([_][2]i32{ .{ 153, 138 }, .{ 172, 138 }, .{ 148, 139 }, .{ 178, 138 }, .{ 164, 138 }, .{ 183, 139 } }, 0..) |l, i| p.put(l[0], l[1], lamp.first + @as(u8, @intCast(i % 4)), lamp_dot);
    }
    // Two fires somewhere down there, their smoke going straight up in the still air.
    veil(&p, 62, 126, 1.6, 7, mist, 0.75, k.soft, 0.8, 240);
    veil(&p, 226, 138, 1.6, 8, mist, 0.75, k.soft, 0.8, 241);
    var c_m = k.smooth(hill_c);
    c_m.tag = far_tag;
    c_m.lit = 0;
    c_m.grain = 0.05;
    c_m.cloud = 0.12;
    range(&p, .{ .pts = &.{ .{ 0, 138 }, .{ 30, 141 }, .{ 56, 136 }, .{ 78, 133.5 }, .{ 100, 139 }, .{ 124, 144 }, .{ 150, 145.5 }, .{ 180, 145 }, .{ 208, 139 }, .{ 232, 134 }, .{ 256, 137 } }, .rough = 2.2, .salt = 23 }, 158, &c_m, .{ .lit = 0.6, .shade = 0.06, .foot = 0.95, .fade = 17, .rim = 0.26 });
    fog(&p, .{ .pts = &.{ .{ 0, 150 }, .{ 70, 151.5 }, .{ 128, 152.5 }, .{ 190, 152 }, .{ 256, 150 } }, .rough = 1.8, .salt = 29 }, 162, &mist_m, 0.36, 0, W);
    // The last hills before the mountain's foot are near enough to be woods.
    const d_copper: Mat = .{ .ramp = hill_d, .set = .one(crown_small), .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = k.tile, .filler_tone = -0.14, .jitter = 0.22, .dither = .noise, .lit = 0, .tag = far_tag };
    const d_ridge: Ridge = .{ .pts = &.{ .{ 0, 149 }, .{ 26, 146 }, .{ 54, 151 }, .{ 84, 155 }, .{ 118, 158.5 }, .{ 150, 159.5 }, .{ 184, 157 }, .{ 214, 151 }, .{ 240, 147 }, .{ 256, 150 } }, .rough = 2.4, .salt = 31 };
    woods(&p, d_ridge, 0, W, 166, &.{&d_copper}, 0.4, 0.8, 13);
    fog(&p, .{ .pts = &.{ .{ 40, 158.5 }, .{ 128, 159.5 }, .{ 226, 158 } }, .rough = 1.6, .salt = 33 }, 164, &mist_m, 0.3, 40, 226);

    // ---- the bocage at the mountain's foot: fields, hedges, a pond, a village ----
    var pasture_m = k.smooth(pasture);
    pasture_m.tag = far_tag;
    pasture_m.lit = 0;
    var stubble_m = k.smooth(stubble);
    stubble_m.tag = far_tag;
    stubble_m.lit = 0;
    var earth_m = k.strokes(earth);
    earth_m.tag = far_tag;
    var hedge_m: Mat = .{ .ramp = green, .set = .one(crown_small), .grain = 0.3, .dither = .noise, .lit = 0, .tag = far_tag };
    hedge_m.salt = 4;
    var hedge_au: Mat = .{ .ramp = copper, .set = .one(crown_small), .grain = 0.3, .dither = .noise, .lit = 0, .tag = far_tag };
    hedge_au.salt = 5;
    {
        const y0 = 159.0;
        var y: i32 = 160;
        while (y < 200) : (y += 1) {
            var x: i32 = 30;
            while (x < 236) : (x += 1) {
                const fx = ff(x) + 0.5;
                const fy = ff(y) + 0.5;
                if (fy < y0 + 2.5 + (bd.noise(fx, 0.5, 6, 40) - 0.5) * 4) continue;
                const Grid = struct {
                    fn at(gx: f32, gy: f32) [2]f32 {
                        const d = sat((gy - y0) / 44);
                        const v = 6.4 * std.math.pow(f32, d, 0.72) + (bd.noise(gx, gy * 0.4, 22, 43) - 0.5) * 1.5;
                        const row = @floor(v);
                        const width = 12 + 22 * d;
                        const bend = (bd.noise(gx, gy, 20, 41) - 0.5) * 2.6;
                        return .{ (gx - 128) / width + bd.hash(@intFromFloat(row), 0, 42) * 3 + bend + gy * 0.02, v };
                    }
                };
                const g = Grid.at(fx, fy);
                const left = Grid.at(fx - 1, fy);
                const up = Grid.at(fx, fy - 1);
                const id_x: i32 = @intFromFloat(@floor(g[0]));
                const id_y: i32 = @intFromFloat(@floor(g[1]));
                const on_hedge = @floor(left[0]) != @floor(g[0]) or @floor(up[1]) != @floor(g[1]);
                const d = sat((fy - y0) / 44);
                const roll = (bd.noise(fx, fy * 2.2, 16, 44) - 0.5) * 0.3;
                const toward = 0.2 * sat(1 - @abs(fx - sun_x) / 120);
                if (on_hedge and bd.hash(id_x, id_y, 45) > 0.12) {
                    const tree = bd.hash(x, y, 46) < 0.3;
                    p.dab(x, y, if (bd.hash(x, y, 47) < 0.4) &hedge_au else &hedge_m, (if (tree) @as(f32, 0.5) else 0.26) + roll + toward - d * 0.08);
                    continue;
                }
                const kind = bd.hash(id_x, id_y, 48);
                const shade = (bd.hash(id_x, id_y, 49) - 0.5) * 0.3;
                const far_fade = (1 - d) * 0.1;
                if (kind < 0.58) {
                    p.dab(x, y, &pasture_m, 0.52 + shade + roll + toward + far_fade);
                } else if (kind < 0.8) {
                    p.dab(x, y, &stubble_m, 0.6 + shade + roll + toward + far_fade);
                } else if (kind < 0.92) {
                    p.cell(x, y, &earth_m, 0.5 + shade + roll + toward + far_fade);
                } else {
                    p.dab(x, y, &pasture_m, 0.3 + shade * 0.5 + roll + toward);
                }
            }
        }
    }
    // A lane down to the village, and a pond that has the sky in it.
    var lane_m = k.smooth(stubble);
    lane_m.tag = far_tag;
    lane_m.lit = 0;
    for ([_][4]f32{ .{ 110, 176, 128, 181 }, .{ 128, 181, 150, 184 }, .{ 150, 184, 166, 192 }, .{ 166, 192, 176, 200 } }) |l| p.line(l[0], l[1], l[2], l[3], 1.2, &lane_m, .{ .flat = 0.95 });
    var pond_m = k.smooth(pond);
    pond_m.tag = far_tag;
    pond_m.lit = 0;
    pond_m.grain = 0.04;
    p.ellipse(168, 174.5, 11, 2.3, &pond_m, .{ .lin = .{ 157, 0, 0.3, 179, 0, 1.0 } });
    p.line(158, 173, 178, 172.6, 1.0, &hedge_m, .{ .flat = 0.2 });
    for ([_][2]i32{ .{ 170, 174 }, .{ 173, 175 }, .{ 175, 174 }, .{ 166, 175 }, .{ 177, 175 } }, 0..) |g, i| p.put(g[0], g[1], glint.first + @as(u8, @intCast(i % 4)), ripple);
    for ([_][2]f32{ .{ 156, 172.5 }, .{ 180, 172 }, .{ 162, 171.5 } }) |t| p.blob(t[0], t[1], 2.6, 2.4, 0.3, &hedge_au, .{ .rad = .{ t[0] + 2, t[1] - 2, 5, 0.8, 0.3 } });

    // Saint-Léger: a church with a slate spire and a dozen roofs, their east walls in the sun.
    var wall_m = k.smooth(plaster);
    wall_m.tag = far_tag;
    wall_m.lit = 0;
    wall_m.grain = 0.04;
    var roof_m = k.smooth(tile);
    roof_m.tag = far_tag;
    roof_m.lit = 0;
    var slate_m = k.smooth(slate);
    slate_m.tag = far_tag;
    slate_m.lit = 0;
    const houses = [_]House{
        .{ .x = 84, .y = 174, .w = 8, .wall_h = 3, .roof_h = 3 },
        .{ .x = 94, .y = 173, .w = 7, .wall_h = 3, .roof_h = 3, .lit = true },
        .{ .x = 118, .y = 173, .w = 9, .wall_h = 3, .roof_h = 3 },
        .{ .x = 128, .y = 175, .w = 7, .wall_h = 3, .roof_h = 3, .lit = true },
        .{ .x = 80, .y = 179, .w = 10, .wall_h = 4, .roof_h = 4, .lit = true },
        .{ .x = 92, .y = 180, .w = 9, .wall_h = 4, .roof_h = 4 },
        .{ .x = 114, .y = 180, .w = 11, .wall_h = 4, .roof_h = 4, .lit = true },
        .{ .x = 127, .y = 181, .w = 8, .wall_h = 4, .roof_h = 3 },
        .{ .x = 101, .y = 184, .w = 11, .wall_h = 4, .roof_h = 4 },
    };
    // The church first, so that the nearer houses stand before it.
    p.rect(104, 172, 114, 177, &wall_m, .{ .lin = .{ 104, 0, 0.2, 114, 0, 0.7 } });
    p.poly(&.{ .{ 103.5, 172.5 }, .{ 114.5, 172.5 }, .{ 113, 169 }, .{ 105, 169 } }, &slate_m, .{ .lin = .{ 104, 0, 0.3, 114, 0, 0.75 } });
    p.rect(105, 166, 108, 177, &wall_m, .{ .lin = .{ 105, 0, 0.2, 108, 0, 0.8 } });
    p.poly(&.{ .{ 104.5, 166.5 }, .{ 108.5, 166.5 }, .{ 106.5, 159 } }, &slate_m, .{ .lin = .{ 105, 0, 0.25, 108, 0, 0.9 } });
    p.put(106, 168, dark.at(2), k.pix);
    p.put(111, 175, lamp.at(1), lamp_dot);
    for (houses, 0..) |h, i| {
        const xa = ff(h.x);
        const xb = ff(h.x + h.w);
        const yt = ff(h.y - h.wall_h);
        p.rect(h.x, h.y - h.wall_h, h.x + h.w, h.y, &wall_m, .{ .lin = .{ xa, 0, 0.15, xb, 0, 0.75 } });
        p.poly(&.{ .{ xa - 0.5, yt + 0.5 }, .{ xb + 0.5, yt + 0.5 }, .{ xb - 1.5, yt - ff(h.roof_h) }, .{ xa + 1.5, yt - ff(h.roof_h) } }, if (i % 3 == 1) &slate_m else &roof_m, .{ .lin = .{ xa, 0, 0.3, xb, 0, 0.85 } });
        if (h.lit) p.put(h.x + 2 + @as(i32, @intCast(i % 3)), h.y - 2, lamp.first + @as(u8, @intCast(i % 4)), lamp_dot);
        if (i == 4 or i == 6) veil(&p, xa + 3, yt - ff(h.roof_h) - 4, 2.2, 4.5, mist, 0.5, k.soft, 0.5, 200 + @as(u32, @intCast(i)));
    }
    for ([_][2]f32{ .{ 76, 176 }, .{ 136, 178 }, .{ 112, 187 }, .{ 90, 186 }, .{ 100, 177 } }) |t| p.blob(t[0], t[1], 3, 3.2, 0.3, if (@mod(fi(t[0]), 2) == 0) &hedge_au else &hedge_m, .{ .rad = .{ t[0] + 2.5, t[1] - 2.5, 6, 0.85, 0.25 } });
    // A little fog still in the hollow.
    veil(&p, 196, 181, 30, 3, mist, 0.42, k.soft, 0.2, 221);

    // ---- the Beuvray's own shoulders: beech woods in October ----
    const woods_filler = k.tile;
    const w_copper: Mat = .{ .ramp = copper, .set = crown, .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = woods_filler, .filler_tone = -0.2, .jitter = 0.34, .dither = .noise, .lit = 0, .tag = far_tag, .salt = 1 };
    const w_golden: Mat = .{ .ramp = golden, .set = crown, .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = woods_filler, .filler_tone = -0.2, .jitter = 0.34, .dither = .noise, .lit = 0, .tag = far_tag, .salt = 2 };
    const w_green: Mat = .{ .ramp = green, .set = crown, .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = woods_filler, .filler_tone = -0.2, .jitter = 0.34, .dither = .noise, .lit = 0, .tag = far_tag, .salt = 3 };
    const wood_mats = [_]*const Mat{ &w_copper, &w_golden, &w_copper, &w_green, &w_golden, &w_copper };
    const left_shoulder: Ridge = .{ .pts = &.{ .{ 0, 150 }, .{ 30, 156 }, .{ 58, 166 }, .{ 84, 180 }, .{ 104, 191 }, .{ 118, 200 } }, .rough = 2.6, .salt = 51 };
    woods(&p, left_shoulder, 0, 118, 204, &wood_mats, 0.5, 0.26, 30);
    const right_shoulder: Ridge = .{ .pts = &.{ .{ 150, 204 }, .{ 168, 196 }, .{ 190, 186 }, .{ 214, 174 }, .{ 236, 164 }, .{ 256, 158 } }, .rough = 2.6, .salt = 57 };
    woods(&p, right_shoulder, 150, W, 204, &wood_mats, 0.58, 0.3, 30);
    veil(&p, 44, 164, 40, 4, mist, 0.5, k.soft, 0.22, 230);
    p.finish();

    // ---- la Chaume: frosted grass, fine far off and in long blades close to ----
    var grass = k.grass(chaume);
    grass.tag = grass_tag;
    grass.grain = 0.22;
    grass.cloud = 0.3;
    grass.cloud_scale = 14;
    grass.lit = 1;
    var lawn = grass;
    lawn.set = fine;
    lawn.grain = 0.34;
    const Edge = struct {
        fn top(x: f32) f32 {
            return 196 + 3 * @sin(x * 0.021 + 0.6) - 2.2 * @sin(x * 0.05) + (bd.noise(x, 0.5, 7, 71) - 0.5) * 1.6;
        }
    };
    {
        var x: i32 = 0;
        while (x < W) : (x += 1) {
            const fx = ff(x) + 0.5;
            const top = Edge.top(fx);
            var y: i32 = fi(top);
            while (y < H) : (y += 1) {
                const fy = ff(y) + 0.5;
                const depth = fy - top;
                const near = fy > 222 + (bd.noise(fx, fy, 12, 72) - 0.5) * 26;
                const off = (fx - sun_x) / 60;
                // The edge of the plateau is rimmed with sun; under it the light runs towards us
                // in a road that widens, and the corners keep the night.
                const road = @exp(-off * off * (40 / (depth + 14))) * 0.3;
                const tone = lerp(0.72, 0.3, sat(depth / 60)) + 0.26 * sat(1 - depth / 2.5) + road;
                p.cell(x, y, if (near) &grass else &lawn, tone);
            }
        }
    }

    // The path worn across it to the table.
    var dirt = k.smooth(earth);
    dirt.tag = grass_tag;
    dirt.lit = 1;
    dirt.cloud = 0.3;
    dirt.cloud_scale = 5;
    dirt.grain = 0.16;
    dirt.dither = .noise;
    p.poly(&.{ .{ 160, 233 }, .{ 168, 233 }, .{ 176, 244 }, .{ 190, 256 }, .{ 160, 256 }, .{ 158, 244 } }, &dirt, .{ .lin = .{ 0, 232, 1.0, 0, 256, 0.7 } });
    for (0..40) |i| {
        const ii: i32 = @intCast(i);
        const y = 233 + bd.hash(ii, 1, 120) * 23;
        const x = (if (bd.hash(ii, 2, 121) < 0.5) lerp(159, 160, (y - 233) / 23) else lerp(169, 190, std.math.pow(f32, (y - 233) / 23, 1.5))) + (bd.hash(ii, 3, 122) - 0.5) * 3;
        p.put(fi(x), fi(y), chaume.at(2 + @as(usize, @intFromFloat(bd.hash(ii, 4, 123) * 2.9))), k.blade.pick(bd.hash(ii, 5, 124)));
        mark(&p, fi(x), fi(y), grass_tag);
    }

    // ---- the chapel of Saint-Martin, at the edge of the meadow ----
    var chapel_m = k.cobbles(stone);
    chapel_m.bevel = 0.2;
    chapel_m.jitter = 0.16;
    chapel_m.fill = .all;
    chapel_m.filler = k.tile;
    chapel_m.filler_tone = -0.12;
    chapel_m.lit = 0;
    var quoin = k.smooth(stone);
    quoin.lit = 0;
    quoin.grain = 0.1;
    var chapel_roof = k.shingles(slate);
    chapel_roof.lit = 0;
    {
        const gx = 62;
        const gy = 204;
        // The apse, round, to the east and so to the sun.
        p.ellipse(97, 196, 6, 8, &chapel_m, .{ .lin = .{ 91, 0, 0.3, 103, 0, 0.84 } });
        p.rect(91, 196, 104, gy, &chapel_m, .{ .lin = .{ 91, 0, 0.3, 104, 0, 0.84 } });
        p.poly(&.{ .{ 90.5, 190.5 }, .{ 104.5, 190.5 }, .{ 100, 184 }, .{ 92, 184 } }, &chapel_roof, .{ .lin = .{ 91, 0, 0.3, 104, 0, 0.85 } });
        // The nave.
        p.rect(gx, 188, 94, gy, &chapel_m, .{ .lin = .{ 62, 0, 0.22, 94, 0, 0.5 } });
        p.rect(gx, 188, gx + 2, gy, &quoin, .{ .flat = 0.3 });
        p.rect(92, 188, 94, gy, &quoin, .{ .flat = 0.62 });
        p.poly(&.{ .{ 60.5, 189 }, .{ 95.5, 189 }, .{ 91, 176 }, .{ 65, 176 } }, &chapel_roof, .{ .lin = .{ 62, 176, 0.3, 94, 189, 0.72 } });
        p.rect(64, 175, 92, 176, &quoin, .{ .lin = .{ 64, 0, 0.5, 92, 0, 0.95 } });
        // Three round-headed windows and the door.
        for ([_]i32{ 70, 79, 88 }) |wx| {
            p.rect(wx, 193, wx + 2, 199, &line_dark, .{ .flat = 0.4 });
            p.put(wx, 192, dark.at(1), k.tile);
            p.put(wx + 1, 192, dark.at(1), k.tile);
            p.rect(wx - 1, 199, wx + 3, 200, &quoin, .{ .flat = 0.6 });
        }
        p.put(79, 196, lamp.at(1), lamp_dot);
        // The bell-cote on the west gable, and its bell.
        p.rect(62, 166, 68, 177, &quoin, .{ .lin = .{ 62, 0, 0.3, 68, 0, 0.7 } });
        p.poly(&.{ .{ 61, 167 }, .{ 69, 167 }, .{ 65, 161 } }, &chapel_roof, .{ .lin = .{ 61, 0, 0.3, 69, 0, 0.9 } });
        p.rect(64, 169, 66, 173, &line_dark, .{ .flat = 0.2 });
        p.put(64, 171, warm.at(2), k.pix);
        p.rect(65, 156, 66, 162, &line_dark, .{ .flat = 0.9 });
        p.rect(64, 158, 67, 159, &line_dark, .{ .flat = 0.9 });
        // Its shadow comes towards us and away from the sun.
        p.gainPoly(&.{ .{ 62, 204 }, .{ 104, 204 }, .{ 84, 226 }, .{ 30, 226 } }, -0.3);
    }

    // ---- the cross ----
    var cross_m = k.smooth(stone);
    cross_m.lit = 0;
    cross_m.grain = 0.1;
    cross_m.bevel = 0.3;
    p.rect(214, 218, 232, 222, &cross_m, .{ .lin = .{ 214, 0, 0.3, 232, 0, 0.6 } });
    p.rect(216, 213, 230, 218, &cross_m, .{ .lin = .{ 216, 0, 0.26, 230, 0, 0.56 } });
    p.rect(219, 207, 227, 213, &cross_m, .{ .lin = .{ 219, 0, 0.24, 227, 0, 0.52 } });
    p.rect(221, 176, 225, 207, &cross_m, .{ .lin = .{ 221, 0, 0.5, 225, 0, 0.22 } });
    p.rect(214, 183, 232, 187, &cross_m, .{ .lin = .{ 214, 0, 0.5, 232, 0, 0.24 } });
    // The stone is lit from behind: a thread of gold down the side the sun is on.
    p.rect(221, 176, 222, 207, &cross_m, .{ .flat = 0.95 });
    p.rect(214, 183, 221, 184, &cross_m, .{ .flat = 0.95 });
    p.rect(225, 183, 232, 184, &cross_m, .{ .flat = 0.9 });
    p.rect(221, 176, 225, 177, &cross_m, .{ .flat = 0.95 });
    p.gainPoly(&.{ .{ 214, 222 }, .{ 232, 222 }, .{ 246, 256 }, .{ 222, 256 } }, -0.3);

    // ---- the table that names the horizon, and somebody reading it ----
    var table_m = k.smooth(stone);
    table_m.lit = 0;
    table_m.grain = 0.08;
    p.gainPoly(&.{ .{ 150, 232 }, .{ 176, 232 }, .{ 168, 256 }, .{ 132, 256 } }, -0.3);
    var drum = k.blocks(stone);
    drum.lit = 0;
    drum.fill = .joints;
    drum.filler = k.mortar;
    p.rect(156, 222, 170, 233, &drum, .{ .lin = .{ 156, 0, 0.5, 170, 0, 0.26 } });
    p.rect(156, 222, 157, 233, &table_m, .{ .flat = 0.9 });
    p.ellipse(163, 220.5, 13, 3.6, &table_m, .{ .lin = .{ 150, 0, 0.5, 176, 0, 0.85 } });
    p.ellipse(163, 219.5, 12, 2.8, &table_m, .{ .lin = .{ 150, 216, 0.7, 176, 222, 1.0 } });
    for ([_][2]i32{ .{ 155, 219 }, .{ 158, 218 }, .{ 162, 218 }, .{ 166, 218 }, .{ 170, 219 }, .{ 160, 220 }, .{ 165, 220 } }) |g| p.put(g[0], g[1], stone.at(2), k.pix);
    // A walker, cloak and staff, and a dog that has sat down to wait.
    {
        const cloak = k.flat(slate);
        const skin = k.flat(plaster);
        p.gainPoly(&.{ .{ 136, 236 }, .{ 142, 236 }, .{ 128, 256 }, .{ 116, 256 } }, -0.3);
        p.rect(137, 222, 141, 234, &cloak, .{ .flat = 0.25 });
        p.rect(136, 225, 142, 232, &cloak, .{ .flat = 0.2 });
        p.rect(141, 222, 142, 233, &cloak, .{ .flat = 0.95 });
        p.rect(137, 234, 138, 236, &line_dark, .{ .flat = 0.9 });
        p.rect(140, 234, 141, 236, &line_dark, .{ .flat = 0.9 });
        p.rect(138, 218, 141, 222, &skin, .{ .flat = 0.5 });
        p.rect(137, 217, 141, 219, &line_dark, .{ .flat = 0.9 });
        p.rect(140, 219, 141, 221, &skin, .{ .flat = 0.95 });
        p.rect(144, 216, 145, 236, &line_dark, .{ .flat = 0.9 });
        p.sprite(126, 229, &.{ "..dd.", ".ddd.", ".dd..", "ddd..", "dddd.", "d.dd." }, &.{.{ .ch = 'd', .color = earth.at(2), .splat = k.pix }});
        p.put(129, 229, earth.at(4), k.pix);
        p.put(129, 230, earth.at(4), k.pix);
    }

    // ---- stones, bracken, and what is left of the path ----
    var rock_m = k.smooth(stone);
    rock_m.lit = 0;
    rock_m.bevel = 0.3;
    rock_m.bevel_width = 1.5;
    rock_m.grain = 0.12;
    for ([_][4]f32{ .{ 196, 240, 8, 4.5 }, .{ 108, 246, 6, 3.6 }, .{ 244, 232, 6, 3.4 }, .{ 70, 238, 5, 3 }, .{ 184, 208, 4, 2.2 }, .{ 120, 212, 3.5, 2 } }) |r| {
        p.gainBlob(r[0] - r[2] * 0.6, r[1] + r[3] * 1.2, r[2] * 1.5, r[3] * 1.1, -0.35);
        p.blob(r[0], r[1], r[2], r[3], 0.12, &rock_m, .{ .rad = .{ r[0] + r[2] * 0.6, r[1] - r[3] * 0.8, r[2] * 1.9, 0.9, 0.16 } });
    }
    var moss_m = k.leaves(moss);
    moss_m.lit = 0;
    moss_m.tag = 0;
    for ([_][3]f32{ .{ 193, 238, 4 }, .{ 106, 245, 3 }, .{ 243, 231, 3 } }) |m| p.blob(m[0], m[1] - 1, m[2], 1.6, 0.3, &moss_m, .{ .flat = 0.6 });
    p.gainBlob(sun_x, 200, 56, 10, 0.24);
    p.gainBlob(0, 256, 70, 34, -0.26);
    p.gainBlob(256, 256, 64, 30, -0.24);
    p.finish();

    // Bracken gone rusty, in clumps.
    const bracken: Mat = .{ .ramp = rust, .set = frond, .grain = 0.5, .cloud = 0.4, .cloud_scale = 4, .dither = .noise, .lit = 0, .bevel = 0.3, .bevel_width = 1.6, .salt = 9 };
    for ([_][4]f32{ .{ 232, 246, 18, 8 }, .{ 86, 250, 14, 6 }, .{ 100, 238, 8, 3.4 }, .{ 252, 216, 8, 5 } }) |b| {
        p.gainBlob(b[0] - b[2] * 0.3, b[1] + b[3] * 0.9, b[2] * 1.2, b[3] * 0.8, -0.3);
        p.blob(b[0], b[1], b[2], b[3], 0.45, &bracken, .{ .rad = .{ b[0] + b[2] * 0.7, b[1] - b[3] * 1.1, b[2] * 1.7, 0.85, 0.12 } });
    }
    // Meadow saffron, which flowers when everything else has finished.
    for ([_][2]f32{ .{ 176, 244 }, .{ 96, 226 }, .{ 206, 212 }, .{ 144, 248 }, .{ 232, 226 }, .{ 60, 246 } }) |c| {
        for (0..9) |i| {
            const ii: i32 = @intCast(i);
            const x = fi(c[0] + (bd.hash(ii, fi(c[0]), 101) - 0.5) * 20);
            const y = fi(c[1] + (bd.hash(ii, fi(c[1]), 102) - 0.5) * 10);
            if (p.tagAt(x, y) != grass_tag) continue;
            const h = bd.hash(ii, fi(c[0]), 103);
            p.put(x, y, bloom.at(@intFromFloat(h * 2.99)), if (h < 0.6) flower_star else flower_dot);
        }
    }
    // A hare, up early.
    p.gainBlob(199, 233, 6, 2, -0.3);
    p.finish();
    p.sprite(200, 225, &.{ "e.e...", "e.e...", "hhh...", "hwh...", ".hhhh.", ".hhhhh", ".hhhhw", ".h..h." }, &.{ .{ .ch = 'h', .color = earth.at(3), .splat = k.pix }, .{ .ch = 'e', .color = earth.at(2), .splat = k.pix }, .{ .ch = 'w', .color = earth.at(4), .splat = k.pix } });

    // ---- the old beech that frames it: smooth grey bark, a rim of sun, moss at the foot ----
    const bark_m: Mat = .{ .ramp = bark, .set = .one(k.tile), .grain = 0.1, .dither = .noise, .lit = 0 };
    const trunk: bd.Shape = .{ .poly = &.{ .{ 0, 256 }, .{ 0, 60 }, .{ 12, 60 }, .{ 30, 60 }, .{ 31, 110 }, .{ 32, 150 }, .{ 34, 190 }, .{ 38, 224 }, .{ 46, 244 }, .{ 60, 256 } } };
    {
        var ty: i32 = 60;
        while (ty < H) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < 62) : (tx += 1) {
                const fx = ff(tx) + 0.5;
                const fy = ff(ty) + 0.5;
                if (!trunk.has(fx, fy)) continue;
                const rim: f32 = if (!trunk.has(fx + 1.2, fy)) 0.62 else if (!trunk.has(fx + 2.6, fy)) 0.34 else if (!trunk.has(fx + 5, fy)) 0.12 else 0;
                const across = sat(fx / 34);
                // Beech bark is smooth, banded across, with folds where a limb has been.
                const band = (bd.noise(fx * 0.3, fy * 1.7, 3, 111) - 0.5) * 0.2;
                const fold = -0.14 * sat(1 - @abs(bd.noise(fx, fy, 13, 112) - 0.5) * 9);
                p.dab(tx, ty, &bark_m, 0.14 + across * 0.3 + rim + band + fold);
            }
        }
    }
    // The eyes a beech keeps where it has dropped a limb.
    for ([_][2]f32{ .{ 18, 132 }, .{ 24, 186 }, .{ 12, 214 } }) |e| {
        p.ellipse(e[0], e[1], 3.6, 2.2, &bark_m, .{ .flat = 0.06 });
        p.line(e[0] - 5, e[1] - 2.8, e[0] + 5, e[1] - 2.8, 1.0, &bark_m, .{ .flat = 0.46 });
        p.line(e[0] - 6, e[1] - 1.2, e[0] - 8, e[1] + 3, 1.0, &bark_m, .{ .flat = 0.1 });
        p.line(e[0] + 6, e[1] - 1.2, e[0] + 8, e[1] + 3, 1.0, &bark_m, .{ .flat = 0.1 });
    }
    p.blob(8, 240, 12, 14, 0.4, &moss_m, .{ .rad = .{ 16, 232, 20, 0.7, 0.2 } });
    p.blob(40, 250, 10, 5, 0.4, &moss_m, .{ .rad = .{ 46, 246, 14, 0.8, 0.3 } });
    var bough = k.smooth(bark);
    bough.lit = 0;
    bough.bevel = 0.4;
    p.sun = .{ 0.6, 0.8 };
    for ([_][5]f32{ .{ 22, 66, 6, 24, 9 }, .{ 28, 68, 66, 42, 7.5 }, .{ 66, 42, 110, 26, 5 }, .{ 110, 26, 152, 20, 3 }, .{ 64, 44, 70, 8, 4.4 }, .{ 30, 86, 54, 78, 3.6 }, .{ 54, 78, 80, 79, 2.8 }, .{ 80, 79, 104, 70, 2 }, .{ 66, 78, 78, 92, 1.6 }, .{ 92, 32, 118, 46, 2.4 } }) |b| {
        p.line(b[0], b[1], b[2], b[3], b[4], &bough, .{ .lin = .{ b[0], b[1], 0.26, b[2], b[3], 0.4 } });
    }
    // Its leaves, the low sun coming through them from below.
    const canopy_c: Mat = .{ .ramp = copper, .set = big_leaf, .bw = 2, .bh = 2, .stagger = 1, .fill = .all, .filler = k.tile, .filler_tone = -0.2, .jitter = 0.34, .cloud = 0.5, .cloud_scale = 7, .dither = .noise, .lit = 0, .bevel = 0.4, .bevel_width = 2.4, .salt = 7 };
    var canopy_g = canopy_c;
    canopy_g.ramp = golden;
    canopy_g.salt = 8;
    for ([_][4]f32{ .{ 18, 20, 42, 26 }, .{ 74, 10, 36, 15 }, .{ 122, 8, 28, 9 }, .{ 160, 6, 16, 5 }, .{ 4, 56, 14, 13 }, .{ 60, 40, 16, 8 }, .{ 104, 30, 15, 6 }, .{ 92, 73, 14, 5.5 }, .{ 142, 20, 11, 4.5 }, .{ 114, 48, 9, 4 }, .{ 80, 94, 7, 4 }, .{ 58, 74, 8, 3.4 } }, 0..) |c, i| {
        p.blob(c[0], c[1], c[2], c[3], 0.3, if (i % 3 == 1) &canopy_g else &canopy_c, .{ .lin = .{ 0, 0, 0.14, 150, 80, 0.7 } });
    }
    // A bough from a tree we do not see, on the other side.
    for ([_][5]f32{ .{ 256, 30, 226, 40, 4 }, .{ 226, 40, 206, 36, 2.4 }, .{ 236, 37, 228, 56, 2 } }) |b| p.line(b[0], b[1], b[2], b[3], b[4], &bough, .{ .flat = 0.3 });
    p.sun = .{ -0.6, 0.8 };
    for ([_][4]f32{ .{ 246, 14, 20, 16 }, .{ 222, 34, 14, 7 }, .{ 228, 58, 8, 5 }, .{ 252, 52, 9, 10 } }, 0..) |c, i| {
        p.blob(c[0], c[1], c[2], c[3], 0.3, if (i % 2 == 0) &canopy_g else &canopy_c, .{ .lin = .{ 256, 0, 0.14, 200, 60, 0.66 } });
    }
    p.sun = .{ 0.6, -0.8 };

    // Leaves coming down, a few at a time.
    for ([_][3]i32{ .{ 58, 204, 14 }, .{ 96, 210, 12 }, .{ 76, 216, 12 }, .{ 118, 206, 14 }, .{ 44, 228, 8 } }, 0..) |t, n| {
        var j: i32 = 0;
        while (j < t[2]) : (j += 1) {
            const x = t[0] + @as(i32, @intFromFloat(@sin(ff(j) * 0.55 + ff(@intCast(n))) * 3.2)) + @divFloor(j, 4);
            const y = t[1] + j * 3;
            if (p.tagAt(x, y) != grass_tag) continue;
            p.put(x, y, drop.first + @as(u8, @intCast(@mod(j + @as(i32, @intCast(n)) * 2, 6))), lone_leaf.pick(bd.hash(x, y, 130)));
        }
    }
    // And some caught in the air, against the sky.
    for ([_][2]i32{ .{ 60, 100 }, .{ 84, 118 }, .{ 122, 62 }, .{ 100, 92 }, .{ 138, 40 }, .{ 70, 140 }, .{ 212, 70 }, .{ 196, 54 }, .{ 50, 130 } }, 0..) |l, i| {
        p.put(l[0], l[1], copper.at(4 + i % 2), lone_leaf.pick(bd.hash(l[0], l[1], 131)));
    }

    // ---- nearest of all: bracken in the corner ----
    var near_fern = bracken;
    near_fern.salt = 12;
    p.blob(250, 256, 20, 9, 0.4, &near_fern, .{ .flat = 0.2 });
    _ = lit_pane;
    return doc;
}

pub fn main(init: std.process.Init) !void {
    try bd.emit(init, "beuvray-chaume", make);
}
