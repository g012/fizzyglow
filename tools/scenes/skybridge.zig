//! `samples/backdrops/skybridge.glow` (`zig build scene-skybridge`): a footbridge high between
//! towers, at night, in the rain. 256 cells a side.
//!
//! The canyon is not drawn, it is cast: the towers, the walkways and the train are boxes, and
//! every cell above the railing asks which of them it sees, how far, and where on its face. A
//! window is then a place on a wall, not on the picture, and shrinks toward the vanishing point
//! as it should. What stands on the bridge in front is painted flat, as a stage set is.

const std = @import("std");
const glow = @import("glow");
const bd = @import("backdrops");
const Painter = bd.Painter;
const Mat = bd.Mat;
const Ramp = bd.Ramp;
const Kit = bd.Kit;
const hash = bd.hash;
const noise = bd.noise;

const N = 256;
/// The vanishing point, and the focal length in cells: a metre at `z` metres is `focal / z` cells.
const vx: f32 = 128;
const vy: f32 = 118;
const focal: f32 = 128;

var zbuf: [N * N]f32 = undefined;

fn fi(v: i32) f32 {
    return @floatFromInt(v);
}
fn ri(v: f32) i32 {
    return @intFromFloat(@round(v));
}
fn fl(v: f32) i32 {
    return @intFromFloat(@floor(v));
}
fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0, 1);
}
fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}
fn frac(v: f32) f32 {
    return v - @floor(v);
}
/// Where a point of the world falls on the picture. X right, Y up, Z away, in metres from the eye.
fn proj(x: f32, y: f32, z: f32) [2]f32 {
    return .{ vx + focal * x / z, vy - focal * y / z };
}

// ---- the canyon, as boxes ---------------------------------------------------------------------

const Face = enum { side, front, top, bottom };
const Kind = enum { concrete, teal, rust, glass, far, skywalk, track, train, far_bridge, low_bridge, tank, mast };
const Box = struct { x0: f32, x1: f32, y0: f32, y1: f32, z0: f32, z1: f32, kind: Kind };
const Hit = struct { z: f32, face: Face, x: f32, y: f32, box: *const Box };

const boxes = [_]Box{
    // left: a slab of concrete that leaves the picture, a teal block that steps forward, a far one
    .{ .x0 = -300, .x1 = -46, .y0 = -600, .y1 = 600, .z0 = 1, .z1 = 110, .kind = .concrete },
    .{ .x0 = -300, .x1 = -30, .y0 = -600, .y1 = 76, .z0 = 110, .z1 = 220, .kind = .teal },
    .{ .x0 = -300, .x1 = -38, .y0 = -600, .y1 = 132, .z0 = 220, .z1 = 520, .kind = .far },
    // right: rust plate, a glass tower set back, a low block that steps forward, a far one
    .{ .x0 = 40, .x1 = 300, .y0 = -600, .y1 = 600, .z0 = 1, .z1 = 90, .kind = .rust },
    .{ .x0 = 52, .x1 = 300, .y0 = -600, .y1 = 112, .z0 = 90, .z1 = 200, .kind = .glass },
    .{ .x0 = 28, .x1 = 300, .y0 = -600, .y1 = 60, .z0 = 200, .z1 = 420, .kind = .far },
    .{ .x0 = 36, .x1 = 300, .y0 = -600, .y1 = 150, .z0 = 420, .z1 = 700, .kind = .far },
    // what crosses: a glazed walkway above, a train below, a far bridge, a low one deep down
    .{ .x0 = -30, .x1 = 52, .y0 = 33, .y1 = 44, .z0 = 150, .z1 = 160, .kind = .skywalk },
    .{ .x0 = -30, .x1 = 52, .y0 = -31, .y1 = -26, .z0 = 121, .z1 = 127, .kind = .track },
    .{ .x0 = -27, .x1 = 21, .y0 = -26, .y1 = -15.5, .z0 = 122, .z1 = 126, .kind = .train },
    .{ .x0 = -38, .x1 = 28, .y0 = 5, .y1 = 12, .z0 = 330, .z1 = 338, .kind = .far_bridge },
    .{ .x0 = -30, .x1 = 28, .y0 = -86, .y1 = -77, .z0 = 205, .z1 = 219, .kind = .low_bridge },
    .{ .x0 = -38, .x1 = 36, .y0 = -21, .y1 = -15, .z0 = 430, .z1 = 438, .kind = .far_bridge },
    .{ .x0 = -38, .x1 = 36, .y0 = -66, .y1 = -55, .z0 = 600, .z1 = 612, .kind = .far_bridge },
    // on the teal roof
    .{ .x0 = -45, .x1 = -36, .y0 = 76, .y1 = 95, .z0 = 124, .z1 = 133, .kind = .tank },
    .{ .x0 = -33.6, .x1 = -32.6, .y0 = 76, .y1 = 100, .z0 = 117, .z1 = 118, .kind = .mast },
};

/// The nearest box along the ray through a cell, and the face it enters by.
fn cast(dx: f32, dy: f32) ?Hit {
    var best: ?Hit = null;
    for (&boxes) |*b| {
        var tmin: f32 = b.z0;
        var tmax: f32 = b.z1;
        var face: Face = .front;
        if (@abs(dx) < 1e-6) {
            if (b.x0 > 0 or b.x1 < 0) continue;
        } else {
            const a = b.x0 / dx;
            const c = b.x1 / dx;
            if (@min(a, c) > tmin) {
                tmin = @min(a, c);
                face = .side;
            }
            tmax = @min(tmax, @max(a, c));
        }
        if (@abs(dy) < 1e-6) {
            if (b.y0 > 0 or b.y1 < 0) continue;
        } else {
            const a = b.y0 / dy;
            const c = b.y1 / dy;
            if (@min(a, c) > tmin) {
                tmin = @min(a, c);
                face = if (dy > 0) .bottom else .top;
            }
            tmax = @min(tmax, @max(a, c));
        }
        if (tmin > tmax) continue;
        if (best == null or tmin < best.?.z) best = .{ .z = tmin, .face = face, .x = dx * tmin, .y = dy * tmin, .box = b };
    }
    return best;
}

/// The air between: with distance everything drifts toward the glow that hangs at the horizon.
fn hazed(t: f32, z: f32, sy: f32) f32 {
    const k = 1 - @exp(-@max(z - 50, 0) / 250);
    const band = @exp(-@abs(sy - 124) / 44);
    return mix(mix(t, 0.6 + 0.34 * band, k), 0.5, 0.5 * smog(z, sy));
}

/// Below the bridge the air thickens: the deep of the canyon is murk, with few lights in it.
fn smog(z: f32, sy: f32) f32 {
    return clamp01((sy - 136) / 56) * clamp01((z - 60) / 70);
}

/// How a wall is pierced: bays `pw` metres wide, storeys `ph` high, and the part of each that is glass.
const Style = struct {
    wall: *const Mat,
    glass: *const Mat,
    base: f32,
    pw: f32,
    ph: f32,
    u0: f32,
    u1: f32,
    v0: f32,
    v1: f32,
    lit: f32,
    cyan: f32,
    mag: f32,
    salt: u32,
    /// Every how many storeys one is plant rather than rooms; 0 for never.
    service: i32 = 0,
    /// How much lighter the rib between two bays is; 0 for none.
    rib: f32 = 0,
    /// The share of windows with a cooling unit under them.
    boxes: f32 = 0,
    /// Every how many storeys there are balconies; 0 for never.
    balcony: i32 = 0,
};

const Ctx = struct {
    p: *Painter,
    k: Kit,
    warm: Mat,
    cyan: Mat,
    mag: Mat,
    white: Mat,
    red: Mat,
    metal: Mat,
    panel: Mat = undefined,
    far_wall: Mat,
    hazy: Mat,
    slab_teal: Mat,
    concrete: Style,
    front: Style,
    teal: Style,
    rust: Style,
    glass: Style,
    far: Style,

    /// A panel of neon: a dark board, a tube round it, and one large splat to a glyph. With
    /// `dead`, the second glyph takes that colour instead (one that a cycle switches off).
    fn neonSign(c: *Ctx, x0: i32, y0: i32, x1: i32, y1: i32, tube: Ramp, shapes: []const u16, holes: []const f32, size: f32, dead: ?u8, across: bool) !void {
        const p = c.p;
        p.rect(x0, y0, x1, y1, &c.panel, .{ .flat = 0.1 });
        var x = x0;
        while (x < x1) : (x += 1) {
            p.put(x, y0, tube.at(1), c.k.pix);
            p.put(x, y1 - 1, tube.at(1), c.k.pix);
        }
        var y = y0;
        while (y < y1) : (y += 1) {
            p.put(x0, y, tube.at(1), c.k.pix);
            p.put(x1 - 1, y, tube.at(1), c.k.pix);
        }
        const long: f32 = fi(if (across) x1 - x0 else y1 - y0) - 2;
        const slot = long / @as(f32, @floatFromInt(shapes.len));
        const wide = if (across) y1 - y0 else x1 - x0;
        const even = @mod(wide, 2) == 0;
        for (shapes, 0..) |sh, i| {
            const along: i32 = 1 + fl((@as(f32, @floatFromInt(i)) + 0.5) * slot);
            const gx = if (across) x0 + along else @divFloor(x0 + x1 - 1, 2);
            const gy = if (across) @divFloor(y0 + y1 - 1, 2) else y0 + along;
            const id = try p.add(.{ .name = "glyph", .shape = sh, .size = size, .core = 0.8, .power = 3.6, .hole = if (holes[i] > 0) holes[i] + 0.08 else 0, .glow = 1.0, .body = 0.9, .weight = 12, .dx = if (even and !across) 0.5 else 0, .dy = if (even and across) 0.5 else 0 });
            p.put(gx, gy, if (dead != null and i == 1) dead.? else tube.at(3), id);
            if (dead == null or i != 1) p.put(if (across) gx else gx - 1, if (across) gy - 1 else gy, tube.at(2), c.k.halo);
        }
        p.gainBlob(fi(x0 + x1) / 2, fi(y0 + y1) / 2, fi(x1 - x0) * 1.3 + 10, fi(y1 - y0) * 0.7 + 8, 0.2);
    }

    fn lamp(c: *Ctx, x: i32, y: i32, pick: f32, tone: f32) void {
        const m = if (pick < 0.33) &c.cyan else if (pick < 0.5) &c.mag else &c.warm;
        c.p.dab(x, y, m, tone);
    }

    /// A wall that runs away from us, `a` metres to one side: u is how far along it, v how high.
    fn sideWall(c: *Ctx, x: i32, y: i32, h: Hit, st: *const Style, a: f32) void {
        c.wall(x, y, h, st, h.z, h.z * h.z / (focal * a));
    }

    /// A wall that faces us: u runs across it.
    fn frontWall(c: *Ctx, x: i32, y: i32, h: Hit, st: *const Style) void {
        c.wall(x, y, h, st, h.x, h.z / focal);
    }

    fn wall(c: *Ctx, x: i32, y: i32, h: Hit, st: *const Style, u: f32, du: f32) void {
        const p = c.p;
        const sy = fi(y) + 0.5;
        const dv = h.z / focal;
        const cu = st.pw / du;
        const cv = st.ph / dv;
        const iu = fl(u / st.pw);
        const iv = fl(h.y / st.ph);
        const fu = u / st.pw - fi(iu);
        const fv = h.y / st.ph - fi(iv);
        const k = 1 - @exp(-@max(h.z - 50, 0) / 250);
        // The wall itself: lighter toward the glow below, stained in broad patches, streaked down.
        var t = st.base + 0.17 * clamp01((sy - 50) / 150);
        t += 0.16 * (noise(u * 0.9, h.y * 0.5, 11, st.salt + 5) - 0.5);
        t += 0.07 * (noise(u * 3.0, h.y * 0.35, 2.5, st.salt + 6) - 0.5);

        // Whole stretches of a tower are awake, others asleep.
        const awake = st.lit * (0.25 + 1.5 * noise(fi(iu) * 2.0, fi(iv) * 3.0, 9, st.salt + 8)) * (1 - 0.55 * k) * (1 - 0.75 * smog(h.z, sy));
        if (cv < 1.7) {
            // Too far for windows: a few lights, in rows.
            if (@mod(iv, 2) == 0 and hash(x, y, st.salt) < awake * 0.3) return c.lamp(x, y, 0.3 + 0.7 * hash(x, y, st.salt + 1), 0.4 + 0.2 * hash(x, y, st.salt + 2));
            return p.dab(x, y, st.wall, hazed(t, h.z, sy));
        }
        if (st.service > 0 and @mod(iv, st.service) == 2) {
            // A storey of plant: no windows, louvres, a ledge, a service light here and there.
            if (fv > 0.86) return p.dab(x, y, st.wall, hazed(t + 0.2, h.z, sy));
            if (fv < 0.1) return p.dab(x, y, st.wall, hazed(t - 0.14, h.z, sy));
            if (cu >= 3 and fu > 0.44 and fu < 0.56 and fv > 0.4 and fv < 0.62 and hash(iu, iv, st.salt + 9) < 0.5) return p.dab(x, y, &c.red, 0.75);
            return p.dab(x, y, st.wall, hazed(t - 0.07 + (if (@mod(y, 2) == 0) @as(f32, 0.07) else 0), h.z, sy));
        }
        if (cu >= 4 and st.rib > 0 and fu < 1.1 / cu) {
            // A rib between bays, catching what light there is.
            return p.dab(x, y, st.wall, hazed(t + st.rib, h.z, sy));
        }
        const in_v = fv >= st.v0 and fv < st.v1;
        const in_u = cu < 2.3 or (fu >= st.u0 and fu < st.u1);
        if (in_v and in_u) {
            const r = hash(iu, iv, st.salt);
            if (r < awake) {
                const which = hash(iu, iv, st.salt + 1);
                const m = if (which < st.cyan) &c.cyan else if (which < st.cyan + st.mag) &c.mag else &c.warm;
                var wt = 0.5 + 0.45 * hash(iu, iv, st.salt + 2);
                const kind = hash(iu, iv, st.salt + 3);
                if (cv >= 5) {
                    // What is inside: blinds, or a ceiling light above the dimmer room.
                    if (kind < 0.3) {
                        if (@mod(y, 2) == 0) wt -= 0.3;
                    } else if (kind < 0.7) {
                        wt += 0.25 * ((fv - st.v0) / (st.v1 - st.v0) - 0.5);
                    } else if ((fv - st.v0) / (st.v1 - st.v0) < 0.3) {
                        wt -= 0.3;
                    }
                }
                if (cu >= 5 and @abs(fu - (st.u0 + st.u1) / 2) < 0.55 / cu) return p.dab(x, y, st.wall, hazed(t - 0.12, h.z, sy));
                return p.dab(x, y, m, wt * (1 - 0.42 * k) * (1 - 0.3 * smog(h.z, sy)));
            }
            // Dark glass, with a little of the sky in it.
            const sky = 0.16 + 0.26 * clamp01(1 - sy / 150) + 0.2 * hash(iu, iv, st.salt + 4);
            if (cu >= 5 and @abs(fu - (st.u0 + st.u1) / 2) < 0.55 / cu) return p.dab(x, y, st.wall, hazed(t - 0.12, h.z, sy));
            return p.dab(x, y, st.glass, hazed(sky, h.z, sy));
        }
        if (cv >= 3.2) {
            // A lintel in shadow above the glass, a sill that catches light below it.
            if (fv >= st.v1 and fv < st.v1 + 1.05 / cv) t -= 0.11;
            if (fv < st.v0 and fv >= st.v0 - 1.05 / cv) t += 0.13;
        }
        if (cv >= 5 and cu >= 4 and st.boxes > 0 and hash(iu, iv, st.salt + 12) < st.boxes and fu > 0.3 and fu < 0.3 + 3.2 / cu and fv < st.v0 - 1.1 / cv and fv > st.v0 - 3.3 / cv) {
            // A cooling unit under the sill.
            return p.dab(x, y, &c.metal, if (fv > st.v0 - 2.2 / cv) @as(f32, 0.62) else 0.3);
        }
        if (st.balcony > 0 and cv >= 4 and @mod(iv, st.balcony) == 0 and hash(iu, @divFloor(iv, st.balcony), st.salt + 13) < 0.6) {
            // A balcony: its slab, and a rail above it.
            if (fv < 1.1 / cv) return p.dab(x, y, st.wall, hazed(t + 0.3, h.z, sy));
            if (fv > 1.9 / cv and fv < 3.0 / cv and fv < st.v0 and @mod(x, 2) == 0) return p.dab(x, y, &c.metal, 0.5);
        }
        p.dab(x, y, st.wall, hazed(t, h.z, sy));
    }
};

fn make(gpa: std.mem.Allocator) !glow.Document {
    var doc = try bd.newSceneSized(gpa, N, N, 8, "#04040a");
    errdefer doc.deinit();
    doc.bloom = 0.6;
    var p = Painter.init(&doc);
    const k = try Kit.init(&p, true);

    // ---- colours ----
    const sky = try p.ramp(&.{ "#04141c", "#082632", "#103c48", "#24485e", "#4a4474", "#7c417e", "#b04a7c", "#e0646c", "#f88e5c", "#ffc070" });
    const orb = try p.ramp(&.{ "#4a3a6a", "#7a5a8a", "#b080a0", "#e0a8b0", "#f8d0c0", "#fff0e0" });
    const wall_a = try p.ramp(&.{ "#0b0a1a", "#15122c", "#221a42", "#352456", "#553068", "#864674", "#c06c78" });
    const wall_b = try p.ramp(&.{ "#07121c", "#0c2030", "#123446", "#1c4c5a", "#346a6c", "#6a8a78", "#b0a480" });
    const wall_c = try p.ramp(&.{ "#120a12", "#22101c", "#3a1826", "#5a2430", "#84363a", "#b4543e", "#e08850" });
    const wall_d = try p.ramp(&.{ "#070c1e", "#0c1634", "#14264e", "#203c6c", "#3a5a8c", "#6a7ea8", "#b0a0b8" });
    const wall_e = try p.ramp(&.{ "#1a1434", "#2a1c4a", "#44285e", "#6a366e", "#96487a", "#c8607a", "#f08a6a" });
    const warm = try p.ramp(&.{ "#3a1408", "#8a3410", "#d87020", "#ffb040", "#ffe890" });
    const cyan = try p.ramp(&.{ "#06242e", "#0a5460", "#12a0a8", "#5ae8e0", "#d8fff8" });
    const mag = try p.ramp(&.{ "#2a0828", "#701460", "#c82890", "#ff60b8", "#ffc8ec" });
    const metal = try p.ramp(&.{ "#0a0c14", "#161a28", "#262e42", "#3e4a60", "#607088", "#90a4b8", "#c8dce8" });
    const white = try p.ramp(&.{ "#2a2a44", "#5a5a7c", "#9a9ab8", "#d8d8ec", "#ffffff" });
    const red = try p.ramp(&.{ "#3a0812", "#8a1420", "#e02830", "#ff7050" });
    const green = try p.ramp(&.{ "#062414", "#0c5a2a", "#20b050", "#80f890" });
    const deck = try p.ramp(&.{ "#08080f", "#10101c", "#1a1a2c", "#28283e", "#3c3a54", "#58506c", "#806a80" });
    const vend = try p.ramp(&.{ "#0a1220", "#12243a", "#1c3c5c", "#2c5c84", "#4a88b0", "#8ac0d8" });
    const coat = try p.ramp(&.{ "#0c1420", "#18283a", "#2a4258", "#4a6a80", "#8ab0c0" });
    const umb = try p.ramp(&.{ "#3a0a18", "#7a1428", "#c8283c", "#ff6a5a", "#ffb090" });
    const wood = try p.ramp(&.{ "#1c0e10", "#3c1c14", "#6a341a", "#a05a28", "#d89048", "#ffd088" });
    const cream = try p.ramp(&.{ "#5a4a50", "#a08878", "#e0c8a8", "#fff0d0" });
    // What moves: each of these runs is turned by a palette cycle.
    const head = try p.ramp(&.{ "#fff8d0", "#ffd060", "#a06820", "#402808" });
    try doc.cycles.append(gpa, .{ .from = head.first, .to = head.first + head.len - 1, .ms = 150, .mode = .forward, .smooth = true });
    const tail = try p.ramp(&.{ "#ff4040", "#a01020", "#400810", "#200408" });
    try doc.cycles.append(gpa, .{ .from = tail.first, .to = tail.first + tail.len - 1, .ms = 170, .mode = .reverse, .smooth = true });
    const holo = try p.ramp(&.{ "#40f0ff", "#60a0ff", "#b060ff", "#ff50d0", "#ff80a0", "#80ffd0" });
    try doc.cycles.append(gpa, .{ .from = holo.first, .to = holo.first + holo.len - 1, .ms = 260, .mode = .forward, .smooth = true });
    const flick = try p.ramp(&.{ "#ff60b8", "#ff60b8", "#ff60b8", "#3a1030", "#ff60b8", "#3a1030", "#ff60b8", "#ff60b8" });
    try doc.cycles.append(gpa, .{ .from = flick.first, .to = flick.first + flick.len - 1, .ms = 120, .mode = .forward, .smooth = false });
    const beacon = try p.ramp(&.{ "#ff3838", "#a01420", "#3a0810" });
    try doc.cycles.append(gpa, .{ .from = beacon.first, .to = beacon.first + beacon.len - 1, .ms = 420, .mode = .pingpong, .smooth = true });

    // Lights that are their own lamp: opaque at the heart, so the cell they take is not left
    // empty, and so light that they count for almost nothing in the colour of their neighbours.
    const lampglow = try p.add(.{ .name = "lamp", .shape = bd.disc, .size = 9.0, .core = 0.0, .power = 3.0, .glow = 1.0, .body = 1, .weight = 0.12 });
    const lampdot = try p.add(.{ .name = "lamp dot", .shape = bd.disc, .size = 2.8, .core = 0.0, .power = 2.2, .glow = 0.6, .body = 1, .weight = 0.2 });
    const glint = try p.add(.{ .name = "glint", .shape = bd.sparkle, .size = 3.0, .core = 0.0, .power = 1.5, .glow = 0.9, .body = 1, .weight = 0.3 });

    var c: Ctx = .{
        .p = &p,
        .k = k,
        .warm = k.panes(warm),
        .cyan = k.panes(cyan),
        .mag = k.panes(mag),
        .white = k.smooth(white),
        .red = k.panes(red),
        .metal = k.smooth(metal),
        .far_wall = .{ .ramp = wall_e, .set = .one(k.tile), .grain = 0.05 },
        .hazy = k.haze(sky),
        .slab_teal = k.slabs(wall_b),
        .concrete = undefined,
        .front = undefined,
        .teal = undefined,
        .rust = undefined,
        .glass = undefined,
        .far = undefined,
    };
    const m_a: Mat = .{ .ramp = wall_a, .set = .one(k.tile), .grain = 0.05 };
    const m_b: Mat = .{ .ramp = wall_b, .set = .one(k.tile), .grain = 0.05 };
    const m_c: Mat = .{ .ramp = wall_c, .set = .one(k.tile), .grain = 0.06 };
    const m_d: Mat = .{ .ramp = wall_d, .set = .one(k.tile), .grain = 0.04 };
    c.concrete = .{ .wall = &m_a, .glass = &m_d, .base = 0.3, .pw = 6, .ph = 4, .u0 = 0.14, .u1 = 0.86, .v0 = 0.28, .v1 = 0.8, .lit = 0.3, .cyan = 0.2, .mag = 0.12, .salt = 100, .service = 7, .rib = 0.1, .boxes = 0.3 };
    c.teal = .{ .wall = &m_b, .glass = &m_d, .base = 0.34, .pw = 9, .ph = 5, .u0 = 0.06, .u1 = 0.94, .v0 = 0.4, .v1 = 0.78, .lit = 0.34, .cyan = 0.5, .mag = 0.05, .salt = 200, .service = 5 };
    c.rust = .{ .wall = &m_c, .glass = &m_d, .base = 0.3, .pw = 5, .ph = 4.5, .u0 = 0.2, .u1 = 0.8, .v0 = 0.22, .v1 = 0.74, .lit = 0.28, .cyan = 0.1, .mag = 0.2, .salt = 300, .service = 8, .boxes = 0.2, .balcony = 3 };
    c.glass = .{ .wall = &m_d, .glass = &m_d, .base = 0.42, .pw = 7, .ph = 4, .u0 = 0.05, .u1 = 0.95, .v0 = 0.12, .v1 = 0.9, .lit = 0.2, .cyan = 0.5, .mag = 0.12, .salt = 400, .rib = 0.14 };
    c.front = .{ .wall = &c.far_wall, .glass = &m_d, .base = 0.05, .pw = 4.6, .ph = 5, .u0 = 0.16, .u1 = 0.84, .v0 = 0.3, .v1 = 0.76, .lit = 0.22, .cyan = 0.2, .mag = 0.3, .salt = 600, .service = 6 };
    c.far = .{ .wall = &c.far_wall, .glass = &c.far_wall, .base = 0.3, .pw = 8, .ph = 5, .u0 = 0.1, .u1 = 0.9, .v0 = 0.3, .v1 = 0.75, .lit = 0.3, .cyan = 0.25, .mag = 0.2, .salt = 500 };

    // ---- the sky: teal above, magenta, then the glow of the city ----
    const sky_m = k.strokes(sky);
    p.rect(0, 0, N, 120, &sky_m, .{ .lin = .{ 0, 0, 0.02, 0, 118, 0.93 } });
    for ([_][2]i32{ .{ 98, 5 }, .{ 110, 3 }, .{ 160, 4 }, .{ 172, 9 }, .{ 178, 22 }, .{ 97, 24 }, .{ 88, 12 }, .{ 168, 30 } }) |st| p.put(st[0], st[1], white.at(3), k.twinkle);

    // ---- a ringed giant low in the murk, lit from the upper left, dissolving into the glow ----
    const orb_dot = try p.add(.{ .name = "orb", .shape = bd.disc, .size = 1.0, .core = 0.5, .power = 1.5, .glow = 0.1, .body = 1 });
    const orb_m: Mat = .{ .ramp = orb, .set = .one(orb_dot), .lit = 0 };
    {
        const ox: f32 = 133;
        const oy: f32 = 44;
        const r: f32 = 31;
        const ca = @cos(-0.28);
        const sa = @sin(-0.28);
        var oyi: i32 = 4;
        while (oyi < 90) : (oyi += 1) {
            var oxi: i32 = 78;
            while (oxi < 190) : (oxi += 1) {
                const sx = fi(oxi) + 0.5;
                const sy = fi(oyi) + 0.5;
                const nx = (sx - ox) / r;
                const ny = (sy - oy) / r;
                const d2 = nx * nx + ny * ny;
                const fade = clamp01((sy - 48) / 34);
                const th = (bd.bayer4[@intCast(@mod(oyi, 4) * 4 + @mod(oxi, 4))] + 0.5) / 16.0;
                // The ring, in its own tilted frame: in front of the globe below, behind it above.
                const px = (sx - ox) * ca + (sy - oy) * sa;
                const py = -(sx - ox) * sa + (sy - oy) * ca;
                const e = (px / 50) * (px / 50) + (py / 8.5) * (py / 8.5);
                const ring = (e > 0.66 and e < 1.0) or (e > 0.5 and e < 0.57);
                if (ring and (d2 > 1 or py > 0)) {
                    if (th < fade * 0.95) continue;
                    // The globe's shadow lies across the far side of the ring.
                    const shadowed = py < 0 and px > 8 and px < 36;
                    p.dab(oxi, oyi, &orb_m, if (shadowed) 0.12 else (if (e < 0.6) @as(f32, 0.5) else 0.72 - 0.25 * (e - 0.66) / 0.34) - 0.3 * fade);
                    continue;
                }
                if (d2 > 1) continue;
                if (th < fade * 0.95) continue;
                const nz = @sqrt(1 - d2);
                const lam = clamp01(-0.5 * nx - 0.55 * ny + 0.62 * nz);
                const bands = 0.11 * @sin(sy * 0.62 + 2.4 * noise(sx, sy, 14, 9)) + 0.14 * (noise(sx * 0.5, sy * 2.0, 5, 3) - 0.5);
                p.dab(oxi, oyi, &orb_m, mix(0.1 + 0.86 * lam + bands, 0.5, fade * 0.6));
            }
        }
    }

    // ---- the city beyond the canyon, three depths of it, each paler than the one in front ----
    {
        const Tower = struct { x0: i32, x1: i32, top: i32, layer: u8 };
        const towers = [_]Tower{
            .{ .x0 = 118, .x1 = 124, .top = 62, .layer = 0 },  .{ .x0 = 127, .x1 = 131, .top = 70, .layer = 0 },
            .{ .x0 = 136, .x1 = 143, .top = 57, .layer = 0 },  .{ .x0 = 146, .x1 = 152, .top = 73, .layer = 0 },
            .{ .x0 = 104, .x1 = 112, .top = 76, .layer = 0 },  .{ .x0 = 155, .x1 = 164, .top = 66, .layer = 0 },
            .{ .x0 = 112, .x1 = 119, .top = 83, .layer = 1 },  .{ .x0 = 122, .x1 = 128, .top = 77, .layer = 1 },
            .{ .x0 = 131, .x1 = 137, .top = 87, .layer = 1 },  .{ .x0 = 140, .x1 = 148, .top = 79, .layer = 1 },
            .{ .x0 = 150, .x1 = 158, .top = 89, .layer = 1 },  .{ .x0 = 100, .x1 = 108, .top = 91, .layer = 1 },
            .{ .x0 = 108, .x1 = 116, .top = 98, .layer = 2 },  .{ .x0 = 118, .x1 = 123, .top = 93, .layer = 2 },
            .{ .x0 = 126, .x1 = 133, .top = 101, .layer = 2 }, .{ .x0 = 136, .x1 = 141, .top = 95, .layer = 2 },
            .{ .x0 = 143, .x1 = 152, .top = 103, .layer = 2 }, .{ .x0 = 154, .x1 = 162, .top = 99, .layer = 2 },
        };
        for (towers, 0..) |t, ti| {
            const base: f32 = switch (t.layer) {
                0 => 0.7,
                1 => 0.55,
                else => 0.4,
            };
            var ty: i32 = t.top;
            while (ty < 120) : (ty += 1) {
                // A stepped crown: the top rows are narrower.
                const inset: i32 = @max(0, 2 - @divFloor(ty - t.top, 3));
                var tx: i32 = t.x0 + inset;
                while (tx < t.x1 - inset) : (tx += 1) {
                    const rise = 0.24 * clamp01(fi(ty - t.top) / 40);
                    const edge: f32 = if (tx == t.x0 + inset) 0.07 else 0;
                    if (@mod(ty, 2) == 0 and hash(tx, ty, 900 + @as(u32, @intCast(ti))) < 0.13) {
                        c.lamp(tx, ty, hash(tx, ty, 901), 0.4 + 0.2 * fi(t.layer) / 2);
                    } else p.dab(tx, ty, &c.far_wall, base + rise + edge);
                }
            }
            if (ti % 3 == 0) {
                const mx = @divFloor(t.x0 + t.x1, 2);
                var my: i32 = t.top - 6;
                while (my < t.top) : (my += 1) p.dab(mx, my, &c.far_wall, base);
            }
        }
    }

    // ---- the canyon ----
    @memset(&zbuf, 1e9);
    var y: i32 = 0;
    while (y < 212) : (y += 1) {
        var x: i32 = 0;
        while (x < N) : (x += 1) {
            const sx = fi(x) + 0.5;
            const sy = fi(y) + 0.5;
            const hit = cast((sx - vx) / focal, -(sy - vy) / focal) orelse {
                if (sy > vy) {
                    // Between the walls, far below: the street, as a glow.
                    const band = @exp(-((sy - 127) / 11) * ((sy - 127) / 11));
                    var t = 0.66 + 0.2 * band - 0.5 * clamp01((sy - 132) / 80) - 0.012 * @abs(sx - 127);
                    if (hash(x, 0, 31) < 0.3) t += 0.07;
                    if (sy < 152 and hash(x, y, 32) < 0.05) c.lamp(x, y, 0.4 + 0.6 * hash(x, y, 33), 0.8) else p.dab(x, y, &c.hazy, t);
                }
                continue;
            };
            zbuf[@intCast(y * N + x)] = hit.z;
            const b = hit.box;
            switch (b.kind) {
                .concrete => {
                    const cell_z = hit.z * hit.z / (focal * 46);
                    const half = @max(0.55, cell_z * 0.55);
                    if (@abs(hit.z - 63) < half or @abs(hit.z - 66) < half) {
                        // Two risers, with a collar every few metres.
                        const collar = frac(hit.y / 9) < 0.07;
                        p.dab(x, y, &c.metal, hazed(if (collar) @as(f32, 0.62) else if (hit.z < 64.5) 0.44 else 0.32, hit.z, sy));
                    } else if (hit.y > -10.4 and hit.y < -9.3 and hit.z > 50 and hit.z < 63) {
                        p.dab(x, y, &c.metal, 0.4);
                    } else c.sideWall(x, y, hit, &c.concrete, 46);
                },
                .rust => {
                    const cell_z = hit.z * hit.z / (focal * 40);
                    if (@abs(hit.z - 77.5) < @max(0.6, cell_z * 0.55)) {
                        p.dab(x, y, &c.metal, hazed(if (frac(hit.y / 7) < 0.08) @as(f32, 0.58) else 0.36, hit.z, sy));
                    } else c.sideWall(x, y, hit, &c.rust, 40);
                },
                .teal => if (hit.face == .side) c.sideWall(x, y, hit, &c.teal, 30) else {
                    // The face it turns to us: plates, a seam every few metres, a gutter down each edge.
                    var t: f32 = 0.2 + 0.14 * clamp01((sy - 40) / 150) + 0.1 * (noise(hit.x, hit.y * 0.4, 6, 21) - 0.5);
                    if (frac(hit.y / 6) < 0.09) t -= 0.1;
                    if (frac(hit.y / 6) > 0.91) t += 0.08;
                    if (hit.x > -32.2) t += 0.16;
                    if (hit.x < -44.6) t -= 0.08;
                    p.dab(x, y, c.teal.wall, hazed(t, hit.z, sy));
                },
                .glass => c.sideWall(x, y, hit, &c.glass, 52),
                .far => if (hit.face == .side) c.sideWall(x, y, hit, &c.far, @abs(if (hit.x < 0) b.x1 else b.x0)) else c.frontWall(x, y, hit, &c.front),
                .skywalk => {
                    if (hit.face == .bottom) {
                        // Lit from the street: its girders show.
                        const girder = frac(hit.x / 5) < 0.2;
                        p.dab(x, y, &c.far_wall, hazed(if (girder) @as(f32, 0.3) else 0.52, hit.z, sy));
                    } else {
                        const vn = (hit.y - b.y0) / (b.y1 - b.y0);
                        const bay = fl(hit.x / 5);
                        const fu = frac(hit.x / 5);
                        if (vn > 0.82) {
                            p.dab(x, y, &c.metal, if (vn > 0.92) @as(f32, 0.62) else 0.3);
                        } else if (vn > 0.27) {
                            const r = hash(bay, 7, 71);
                            if (fu < 0.16) {
                                p.dab(x, y, &c.metal, 0.2);
                            } else if (vn < 0.62 and hash(x, 3, 72) < 0.07) {
                                p.dab(x, y, &c.metal, 0.08); // someone crossing
                            } else if (r < 0.16) {
                                p.dab(x, y, &c.metal, 0.16);
                            } else p.dab(x, y, if (r < 0.34) &c.cyan else &c.warm, 0.62 + 0.3 * vn);
                        } else {
                            if (fu > 0.45 and fu < 0.62 and vn > 0.08 and vn < 0.2) p.dab(x, y, &c.red, 0.8) else p.dab(x, y, &c.metal, 0.22 + 0.1 * vn);
                        }
                    }
                },
                .track => {
                    if (hit.face == .top) {
                        p.dab(x, y, &c.metal, 0.6);
                    } else {
                        const vn = (hit.y - b.y0) / (b.y1 - b.y0);
                        if (vn > 0.3 and vn < 0.6 and frac(hit.x / 8) < 0.14) p.dab(x, y, &c.cyan, 0.7) else p.dab(x, y, &c.metal, if (vn > 0.75) @as(f32, 0.42) else 0.2 + 0.1 * frac(hit.x / 4));
                    }
                },
                .train => {
                    if (hit.face == .top) {
                        p.dab(x, y, &c.white, 0.5);
                    } else {
                        const vn = (hit.y - b.y0) / (b.y1 - b.y0);
                        const un = (hit.x - b.x0) / (b.x1 - b.x0);
                        const car = frac(un * 3);
                        const ncar = fl(un * 3);
                        if (car < 0.025 or car > 0.975) {
                            p.dab(x, y, &c.metal, 0.06);
                        } else if (vn > 0.88) {
                            p.dab(x, y, &c.white, 0.42);
                        } else if (vn > 0.46 and vn < 0.8 and car > 0.07 and car < 0.93) {
                            const pane = frac(car * 5.2);
                            if (pane < 0.2) {
                                p.dab(x, y, &c.white, 0.55);
                            } else if (ncar == 0 and car < 0.2) {
                                p.dab(x, y, &c.metal, 0.12); // the cab
                            } else p.dab(x, y, &c.cyan, if (hash(x, 5, 75) < 0.2) @as(f32, 0.45) else 0.92);
                        } else if (vn > 0.27 and vn < 0.4) {
                            p.dab(x, y, &c.red, 0.72);
                        } else if (vn < 0.13) {
                            p.dab(x, y, &c.metal, 0.12);
                        } else p.dab(x, y, &c.white, 0.74 - 0.2 * (0.5 - vn));
                    }
                },
                .far_bridge => {
                    const vn = (hit.y - b.y0) / (b.y1 - b.y0);
                    if (hit.face == .front and @mod(x, 3) == 0 and vn > 0.35 and vn < 0.75) p.dab(x, y, &c.warm, 0.6) else p.dab(x, y, &c.far_wall, hazed(if (hit.face == .bottom) @as(f32, 0.45) else 0.2, hit.z, sy));
                },
                .low_bridge => {
                    if (hit.face == .top) {
                        const edge = hit.z < b.z0 + 2.2 or hit.z > b.z1 - 2.2;
                        if (edge and frac(hit.x / 7) < 0.24) p.dab(x, y, &c.warm, 0.85) else p.dab(x, y, &c.far_wall, hazed(if (edge) @as(f32, 0.16) else 0.34, hit.z, sy));
                    } else {
                        // A truss: diagonals between two chords.
                        const vn = (hit.y - b.y0) / (b.y1 - b.y0);
                        const d = frac(hit.x / 6);
                        const chord = vn > 0.8 or vn < 0.2;
                        const diagonal = @abs(d - vn) < 0.16 or @abs(d - (1 - vn)) < 0.16;
                        p.dab(x, y, &c.far_wall, hazed(if (chord) @as(f32, 0.3) else if (diagonal) 0.24 else 0.08, hit.z, sy));
                    }
                },
                .tank => {
                    const un = if (hit.face == .side) (hit.z - b.z0) / (b.z1 - b.z0) else (hit.x - b.x0) / (b.x1 - b.x0);
                    const vn = (hit.y - b.y0) / (b.y1 - b.y0);
                    var t: f32 = if (hit.face == .side) 0.5 else 0.3;
                    t += 0.12 * @sin(un * 9.4);
                    if (vn > 0.86) t += 0.16;
                    if (@abs(vn - 0.5) < 0.06) t -= 0.14;
                    p.dab(x, y, &c.metal, hazed(t, hit.z, sy) - 0.12);
                },
                .mast => p.dab(x, y, &c.metal, if (@mod(y, 4) == 0) @as(f32, 0.55) else 0.28),
            }
        }
    }

    // ---- what hangs in the canyon: signs, a hologram, the traffic ----
    c.panel = .{ .ramp = metal, .set = .one(k.tile), .grain = 0.04 };
    try c.neonSign(46, 47, 62, 104, mag, &.{ bd.disc, bd.triangle, bd.plus, bd.diamond }, &.{ 0.78, 0.7, 0, 0.72 }, 5.4, flick.first, false);
    try c.neonSign(188, 30, 208, 90, cyan, &.{ bd.hexagon, bd.disc, bd.square, bd.triangle }, &.{ 0.76, 0.78, 0.74, 0.7 }, 6.4, null, false);
    try c.neonSign(78, 38, 90, 112, warm, &.{ bd.diamond, bd.disc, bd.plus, bd.triangle, bd.square }, &.{ 0.72, 0.78, 0, 0.7, 0.74 }, 4.4, null, false);
    try c.neonSign(148, 122, 160, 172, cyan, &.{ bd.triangle, bd.hexagon, bd.disc, bd.plus }, &.{ 0.7, 0.76, 0.78, 0 }, 4.3, null, false);
    try c.neonSign(24, 124, 37, 150, green, &.{ bd.plus, bd.disc }, &.{ 0, 0.78 }, 4.6, null, false);
    try c.neonSign(212, 96, 238, 110, warm, &.{ bd.square, bd.diamond }, &.{ 0.74, 0.72 }, 4.6, null, true);

    {
        // The hologram: an advertisement of light, a line of it then a line of what is behind.
        const beam = try p.add(.{ .name = "holo", .shape = bd.squircle, .size = 0.95, .stretch = 0.6, .core = 0.4, .power = 1.3, .glow = 0.9, .body = 0.8, .weight = 2 });
        const faint = try p.add(.{ .name = "holo faint", .shape = bd.squircle, .size = 0.95, .stretch = 0.6, .core = 0.2, .power = 1.6, .glow = 0.1, .body = 0.22 });
        var hy: i32 = 92;
        while (hy < 115) : (hy += 1) {
            var hx: i32 = 148;
            while (hx < 180) : (hx += 1) {
                const dx = fi(hx) - 158.5;
                const dy = fi(hy) - 103;
                const r = @sqrt(dx * dx + dy * dy);
                const row = @divFloor(hy - 93, 3);
                const bar = hx >= 171 and hy >= 94 and hy < 113 and @mod(hy - 93, 3) != 0 and hx < 171 + @as(i32, @intCast(([_]u8{ 8, 5, 7, 3, 8, 6, 4 })[@intCast(@min(row, 6))]));
                const on = @abs(r - 8.6) < 1.5 or @abs(dx) + @abs(dy) < 4.2 or bar;
                const col = holo.first + @as(u8, @intCast(@mod(hx + hy, 6)));
                p.put(hx, hy, col, if (on) beam else faint);
            }
        }
        for ([_][2]i32{ .{ 147, 91 }, .{ 148, 91 }, .{ 147, 92 }, .{ 180, 91 }, .{ 179, 91 }, .{ 180, 92 }, .{ 147, 115 }, .{ 148, 115 }, .{ 147, 114 }, .{ 180, 115 }, .{ 179, 115 }, .{ 180, 114 } }) |q| p.put(q[0], q[1], cyan.at(3), k.pix);
        // Its projector arm, from the glass tower.
        var ax: i32 = 181;
        while (ax < 186) : (ax += 1) p.put(ax, 103, metal.at(4), k.pix);
    }

    {
        // Traffic, in lanes that run to the vanishing point. The cycle moves the lights along.
        const Lane = struct { x: f32, y: f32, z0: f32, ratio: f32, n: usize, ramp: Ramp };
        for ([_]Lane{
            .{ .x = -10, .y = 22, .z0 = 64, .ratio = 1.2, .n = 14, .ramp = head },
            .{ .x = 14, .y = -10, .z0 = 58, .ratio = 1.22, .n = 13, .ramp = tail },
            .{ .x = 5, .y = 47, .z0 = 84, .ratio = 1.25, .n = 10, .ramp = head },
            .{ .x = -17, .y = -52, .z0 = 92, .ratio = 1.2, .n = 12, .ramp = tail },
        }) |lane| {
            var z = lane.z0;
            for (0..lane.n) |i| {
                const q = proj(lane.x, lane.y, z);
                const qx = fl(q[0]);
                const qy = fl(q[1]);
                if (p.inside(qx, qy) and qy < 174 and zbuf[@intCast(qy * N + qx)] > z) {
                    const col = lane.ramp.first + @as(u8, @intCast(i % lane.ramp.len));
                    if (z < 120) {
                        // Near enough to be a craft: a dark hull, and its lights.
                        p.put(qx - 1, qy, metal.at(1), k.tile);
                        p.put(qx, qy, metal.at(2), k.tile);
                        p.put(qx + 1, qy, col, lampdot);
                    } else p.put(qx, qy, col, k.pane);
                }
                z *= lane.ratio;
            }
        }
        // Red lights on whatever stands highest.
        for ([_][2]i32{ .{ 92, 8 }, .{ 161, 45 }, .{ 110, 57 }, .{ 121, 55 }, .{ 139, 50 }, .{ 115, 76 }, .{ 144, 72 }, .{ 87, 21 } }) |q| p.put(q[0], q[1], beacon.first, lampdot);
    }

    {
        // Steam from a vent in the concrete, the colour of the air it rises into.
        const steam: Mat = .{ .ramp = wall_e, .set = .one(k.soft), .lit = 0, .cloud = 0.3, .cloud_scale = 3, .dither = .noise, .salt = 41 };
        for ([_][4]f32{ .{ 12, 166, 3.5, 2.5 }, .{ 15, 160, 4.5, 3.5 }, .{ 19, 152, 5, 4 }, .{ 17, 143, 4, 4.5 }, .{ 21, 134, 3, 3.5 } }) |b| {
            p.blob(b[0], b[1], b[2], b[3], 0.5, &steam, .{ .lin = .{ 0, 170, 0.62, 0, 130, 0.36 } });
        }
        p.rect(6, 168, 14, 171, &c.metal, .{ .flat = 0.45 });
    }
    // The lamp on the bridge lights the rain under it; the signs light their walls.
    {
        // The teal face under its sign: a bank of louvres, and the owner's mark stencilled large.
        var ly: i32 = 138;
        while (ly < 150) : (ly += 2) p.gainShape(.{ .rect = .{ 77, @floatFromInt(ly), 90, @floatFromInt(ly + 1) } }, -0.16);
        p.gainShape(.{ .rect = .{ 76, 137, 91, 138 } }, 0.14);
        const stencil = try p.add(.{ .name = "stencil", .shape = bd.hexagon, .size = 6.2, .core = 0.85, .power = 4, .hole = 0.8, .glow = 0, .body = 1, .weight = 4, .dx = 0.5 });
        p.put(83, 164, wall_b.at(5), stencil);
        // A wire across the canyon, with a few bulbs on it.
        var wx0: i32 = 93;
        while (wx0 < 189) : (wx0 += 1) {
            const u = fi(wx0 - 93) / 95;
            const wy0 = fl(50 - 6 * u + 11 * (1 - (2 * u - 1) * (2 * u - 1)));
            if (zbuf[@intCast(wy0 * N + wx0)] < 96) continue;
            p.put(wx0, wy0, metal.at(1), k.pix);
            if (@mod(wx0, 17) == 9) p.put(wx0, wy0 + 1, ([_]u8{ warm.at(3), cyan.at(3), mag.at(3) })[@intCast(@mod(@divFloor(wx0, 17), 3))], k.pane);
        }
        // A courier drone, working late.
        p.sprite(165, 57, &.{
            "=..#..=",
            ".#####.",
            "..###..",
        }, &.{ .{ .ch = '=', .color = metal.at(5), .splat = k.pix }, .{ .ch = '#', .color = metal.at(1), .splat = k.pix } });
        p.put(166, 60, beacon.first, lampdot);
        p.put(170, 60, white.at(4), lampdot);
    }
    p.gainPoly(&.{ .{ 77, 131 }, .{ 86, 131 }, .{ 104, 176 }, .{ 60, 176 } }, 0.14);
    // The glow of the street reaches the walls on either side of it.
    p.gainBlob(127, 128, 34, 20, 0.22);
    p.finish();

    // ---- the bridge we stand on ----
    p.light_count = 0;
    p.light(28, 184, 58, 0.42);
    p.light(214, 192, 72, 0.5);
    p.light(84, 208, 48, 0.3);
    const rail = k.flat(metal);
    var body = k.smooth(metal);
    body.bevel = 0.16;

    const plate = try p.add(.{ .name = "plate", .shape = bd.squircle, .size = 2.92, .stretch = 0.46, .core = 0.86, .power = 1.2, .glow = 0, .body = 1, .dx = 0.5 });
    const deck_m: Mat = .{ .ramp = deck, .set = .one(plate), .bw = 6, .bh = 3, .stagger = 3, .jitter = 0.1, .dither = .none, .cloud = 0.22, .cloud_scale = 14 };
    p.rect(0, 208, N, N, &deck_m, .{ .lin = .{ 0, 208, 0.52, 0, 256, 0.26 } });
    {
        // The joints of the decking run to the vanishing point.
        var j: i32 = -5;
        while (j <= 5) : (j += 1) {
            const mx = 1.5 * fi(j) + 0.4;
            p.gainShape(.{ .line = .{ vx + 30 * mx, 208, vx + 46 * mx, 256, 1.1 } }, -0.14);
        }
        p.gainBlob(30, 224, 48, 15, 0.32);
        p.gainBlob(214, 240, 64, 18, 0.36);
        p.gainBlob(86, 220, 42, 11, 0.24);
        p.finish();
    }

    // The railing: a wet top rail, two wires, a kick plate, posts.
    p.rect(0, 175, N, 176, &rail, .{ .flat = 0.92 });
    p.rect(0, 176, N, 178, &rail, .{ .flat = 0.5 });
    p.rect(0, 186, N, 187, &rail, .{ .flat = 0.42 });
    p.rect(0, 195, N, 196, &rail, .{ .flat = 0.42 });
    p.rect(0, 204, N, 208, &body, .{ .lin = .{ 0, 204, 0.42, 0, 208, 0.24 } });
    for ([_]i32{ 16, 61, 106, 151, 196, 241 }) |px| {
        p.rect(px, 178, px + 1, 204, &rail, .{ .flat = 0.66 });
        p.rect(px + 1, 178, px + 2, 204, &rail, .{ .flat = 0.3 });
        p.rect(px - 1, 173, px + 3, 175, &rail, .{ .flat = 0.6 });
    }
    for ([_]i32{ 54, 73, 91, 133, 142, 160, 168 }) |gx| p.put(gx, 175, white.at(4), k.pix);

    {
        // A cat on the rail, watching the trains.
        const fur = metal.at(1);
        const lit_fur = wall_e.at(5);
        p.sprite(134, 168, &.{
            ".o...#.",
            ".o####.",
            ".o####.",
            "..o##..",
            ".o####.",
            "o######",
            "o######",
        }, &.{ .{ .ch = '#', .color = fur, .splat = k.pix }, .{ .ch = 'o', .color = lit_fur, .splat = k.pix } });
        for ([_][2]i32{ .{ 140, 175 }, .{ 141, 176 }, .{ 141, 177 }, .{ 141, 178 }, .{ 140, 179 } }) |q| p.put(q[0], q[1], fur, k.pix);
    }

    {
        // A lamp post: the one cold-white light on the bridge.
        p.rect(59, 199, 65, 208, &body, .{ .flat = 0.42 });
        p.rect(61, 127, 62, 199, &rail, .{ .flat = 0.72 });
        p.rect(62, 127, 63, 199, &rail, .{ .flat = 0.34 });
        p.rect(63, 126, 78, 127, &rail, .{ .flat = 0.6 });
        p.rect(63, 127, 78, 128, &rail, .{ .flat = 0.3 });
        p.line(63.5, 134.5, 70.5, 127.5, 1.0, &rail, .{ .flat = 0.4 });
        p.rect(75, 127, 87, 129, &body, .{ .flat = 0.36 });
        p.rect(77, 129, 85, 130, &c.white, .{ .flat = 1.0 });
        p.put(81, 130, white.at(4), lampglow);
        p.put(79, 130, white.at(4), glint);
    }

    {
        // The vending machine: a lit window of cans, a keypad, a slot.
        p.poly(&.{ .{ 44, 152 }, .{ 50, 155.5 }, .{ 50, 208.5 }, .{ 44, 212 } }, &c.metal, .{ .lin = .{ 0, 152, 0.26, 0, 212, 0.14 } });
        var vend_m = k.smooth(vend);
        vend_m.bevel = 0.16;
        p.rect(12, 152, 44, 212, &vend_m, .{ .lin = .{ 12, 0, 0.56, 44, 0, 0.4 } });
        p.rect(11, 150, 45, 152, &rail, .{ .flat = 0.7 });
        p.rect(14, 154, 42, 159, &c.cyan, .{ .lin = .{ 0, 154, 0.5, 0, 159, 0.32 } });
        const tiny = [_]u16{ bd.disc, bd.triangle, bd.plus, bd.diamond };
        for (tiny, 0..) |sh, i| {
            const id = try p.add(.{ .name = "brand", .shape = sh, .size = 1.9, .core = 0.7, .power = 1.3, .hole = if (sh == bd.plus) 0 else 0.5, .glow = 0.8, .body = 1, .weight = 30 });
            p.put(18 + @as(i32, @intCast(i)) * 6, 156, white.at(4), id);
        }
        const window = k.panes(cyan);
        p.rect(15, 161, 37, 195, &window, .{ .lin = .{ 0, 161, 0.36, 0, 195, 0.6 } });
        const cans = [_]u8{ warm.at(3), mag.at(3), green.at(2), white.at(3), red.at(2), warm.at(2), cyan.at(4), mag.at(2) };
        var shelf: i32 = 0;
        while (shelf < 4) : (shelf += 1) {
            const sy0 = 162 + shelf * 8;
            p.rect(15, sy0 + 6, 37, sy0 + 7, &vend_m, .{ .flat = 0.2 });
            var can: i32 = 0;
            while (can < 7) : (can += 1) {
                const cxn = 16 + can * 3;
                const col = cans[@intFromFloat(hash(can, shelf, 61) * 7.99)];
                if (hash(can, shelf, 62) < 0.12) continue; // sold out
                p.put(cxn, sy0 + 1, white.at(3), k.tile);
                p.put(cxn + 1, sy0 + 1, white.at(2), k.tile);
                var cyn = sy0 + 2;
                while (cyn < sy0 + 6) : (cyn += 1) {
                    p.put(cxn, cyn, col, k.tile);
                    p.put(cxn + 1, cyn, col, k.tile);
                }
            }
        }
        p.rect(38, 161, 42, 195, &vend_m, .{ .flat = 0.16 });
        for ([_]i32{ 164, 166, 168, 170, 172 }) |by| {
            p.put(39, by, green.at(3), k.pix);
            p.put(40, by, white.at(2), k.pix);
        }
        p.rect(39, 177, 41, 178, &rail, .{ .flat = 0.05 });
        p.put(40, 181, red.at(2), k.pane);
        p.rect(39, 185, 41, 190, &rail, .{ .flat = 0.5 });
        p.rect(16, 198, 38, 207, &vend_m, .{ .flat = 0.04 });
        p.rect(16, 198, 38, 199, &rail, .{ .flat = 0.7 });
        p.rect(18, 205, 36, 206, &c.cyan, .{ .flat = 0.3 });
        p.rect(13, 212, 17, 214, &rail, .{ .flat = 0.1 });
        p.rect(39, 212, 43, 214, &rail, .{ .flat = 0.1 });
    }

    {
        // The noodle stall: a striped awning, a lit hatch, a cook at work, a counter.
        var timber = k.smooth(wood);
        timber.bevel = 0.14;
        var planks = k.planks(wood);
        planks.jitter = 0.2;
        p.poly(&.{ .{ 172, 152 }, .{ 180, 147 }, .{ 180, 224 }, .{ 172, 215 } }, &timber, .{ .lin = .{ 0, 150, 0.14, 0, 220, 0.3 } });
        const lit_wall = try p.ramp(&.{ "#6a2a10", "#a04a18", "#c86a20", "#e08a30", "#f0a848", "#f8c468", "#ffe090" });
        var inner = k.smooth(lit_wall);
        inner.lit = 0;
        p.rect(183, 160, 250, 197, &inner, .{ .rad = .{ 216, 168, 46, 0.86, 0.36 } });
        // shelves of bottles behind
        for ([_]i32{ 172, 181 }) |sy0| {
            p.rect(186, sy0, 247, sy0 + 1, &timber, .{ .flat = 0.2 });
            var bx: i32 = 188;
            while (bx < 246) : (bx += 3) {
                if (bx > 208 and bx < 230 and sy0 == 181) continue;
                if (hash(bx, sy0, 66) < 0.2) continue;
                const col = ([_]u8{ green.at(2), cyan.at(2), white.at(3), red.at(2), wood.at(4), mag.at(2) })[@intFromFloat(hash(bx, sy0, 67) * 5.99)];
                p.put(bx, sy0 - 3, col, k.tile);
                p.put(bx, sy0 - 2, col, k.tile);
                p.put(bx, sy0 - 1, col, k.tile);
            }
        }
        // the cook, against the light
        const shade = k.flat(wood);
        p.fill(.{ .blob = .{ .cx = 220, .cy = 180.5, .rx = 3.6, .ry = 4 } }, &shade, .{ .flat = 0.1 });
        p.rect(217, 177, 224, 178, &c.white, .{ .flat = 0.8 });
        p.poly(&.{ .{ 213, 186 }, .{ 227, 186 }, .{ 230, 197 }, .{ 210, 197 } }, &shade, .{ .flat = 0.12 });
        p.rect(215, 185, 226, 186, &shade, .{ .flat = 0.3 });
        // a pot, and its steam
        p.rect(194, 190, 205, 197, &body, .{ .lin = .{ 194, 0, 0.6, 205, 0, 0.3 } });
        p.rect(193, 189, 206, 190, &rail, .{ .flat = 0.8 });
        const vapour: Mat = .{ .ramp = cream, .set = .one(k.soft), .lit = 0, .cloud = 0.3, .cloud_scale = 3, .dither = .noise, .salt = 43 };
        for ([_][4]f32{ .{ 199, 185, 3.5, 2.5 }, .{ 201, 179, 4, 3 }, .{ 198, 172, 3.5, 3.2 }, .{ 201, 166, 3, 2.6 } }) |b| p.blob(b[0], b[1], b[2], b[3], 0.5, &vapour, .{ .lin = .{ 0, 188, 0.95, 0, 164, 0.6 } });
        // bowls on the counter
        const china = k.smooth(cream);
        for ([_]i32{ 234, 243 }) |bx| {
            p.rect(bx, 194, bx + 6, 195, &china, .{ .flat = 1.0 });
            p.rect(bx + 1, 195, bx + 5, 197, &china, .{ .flat = 0.7 });
        }
        p.rect(186, 193, 188, 197, &c.red, .{ .flat = 0.7 });
        p.rect(189, 192, 191, 197, &c.cyan, .{ .flat = 0.45 });
        // posts, counter
        p.rect(180, 160, 183, 201, &timber, .{ .lin = .{ 180, 0, 0.3, 183, 0, 0.5 } });
        p.rect(250, 160, 253, 201, &timber, .{ .lin = .{ 250, 0, 0.5, 253, 0, 0.3 } });
        p.rect(180, 201, 253, 224, &planks, .{ .lin = .{ 0, 201, 0.52, 0, 224, 0.3 } });
        var top = k.smooth(wood);
        top.bevel = 0.12;
        p.rect(178, 197, 255, 201, &top, .{ .lin = .{ 0, 197, 0.9, 0, 201, 0.6 } });
        // menu tags
        for ([_]i32{ 187, 201, 215, 229, 241 }, 0..) |tx, ti| {
            p.rect(tx, 204, tx + 7, 216, &china, .{ .lin = .{ 0, 204, 0.9, 0, 216, 0.6 } });
            const mark = ([_]u8{ red.at(2), wood.at(1), red.at(2), wood.at(1), red.at(2) })[ti];
            for ([_][2]i32{ .{ 2, 2 }, .{ 3, 2 }, .{ 4, 2 }, .{ 3, 3 }, .{ 2, 5 }, .{ 4, 5 }, .{ 3, 6 }, .{ 2, 8 }, .{ 3, 8 }, .{ 4, 8 }, .{ 4, 9 } }) |m| {
                if (hash(tx + m[0], m[1], 68) < 0.3) continue;
                p.put(tx + m[0], 204 + m[1], mark, k.pix);
            }
        }
        // the awning: stripes, lit from under, a scalloped edge
        const stripe_a = k.smooth(red);
        const stripe_b = k.smooth(cream);
        var ax: i32 = 175;
        while (ax < N) : (ax += 1) {
            const band = @divFloor(ax - 175, 6);
            const m = if (@mod(band, 2) == 0) &stripe_a else &stripe_b;
            const in_band = @mod(ax - 175, 6);
            const drop: i32 = if (in_band == 0 or in_band == 5) 161 else if (in_band == 1 or in_band == 4) 163 else 164;
            var ay: i32 = 146;
            while (ay < drop) : (ay += 1) {
                var t = 0.3 + 0.55 * fi(ay - 146) / 16;
                if (ay == 146) t += 0.25;
                if (in_band == 0) t -= 0.12;
                p.dab(ax, ay, m, t);
            }
        }
        p.rect(174, 144, N, 146, &rail, .{ .flat = 0.35 });
        // its board, on two stays
        p.rect(196, 140, 198, 144, &rail, .{ .flat = 0.4 });
        p.rect(236, 140, 238, 144, &rail, .{ .flat = 0.4 });
        try c.neonSign(188, 126, 246, 140, warm, &.{ bd.disc, bd.plus, bd.triangle, bd.diamond, bd.hexagon }, &.{ 0.78, 0, 0.7, 0.72, 0.76 }, 4.6, null, true);
        // paper lanterns under the awning
        const paper = k.panes(red);
        for ([_]f32{ 187.5, 246.5 }) |lx| {
            p.rect(@intFromFloat(lx), 164, @as(i32, @intFromFloat(lx)) + 1, 166, &rail, .{ .flat = 0.2 });
            p.fill(.{ .blob = .{ .cx = lx, .cy = 170, .rx = 3.2, .ry = 4 } }, &paper, .{ .rad = .{ lx, 170, 4, 1.0, 0.5 } });
            p.put(@intFromFloat(lx), 170, warm.at(4), lampdot);
        }
        p.put(216, 163, warm.at(4), lampglow);
    }

    {
        // Someone with time, and an umbrella, leaning on the rail.
        var cloth = k.smooth(coat);
        cloth.bevel = 0.12;
        cloth.dither = .none;
        cloth.grain = 0;
        const dim = k.flat(coat);
        p.rect(107, 199, 111, 212, &dim, .{ .flat = 0.1 });
        p.rect(113, 199, 117, 212, &dim, .{ .flat = 0.2 });
        p.rect(106, 211, 112, 214, &rail, .{ .flat = 0.12 });
        p.rect(113, 211, 119, 214, &rail, .{ .flat = 0.12 });
        p.poly(&.{ .{ 104, 168 }, .{ 120, 168 }, .{ 124, 202 }, .{ 100, 202 } }, &cloth, .{ .lin = .{ 101, 0, 0.62, 123, 0, 0.3 } });
        p.fill(.{ .blob = .{ .cx = 112, .cy = 168.5, .rx = 9.5, .ry = 3.2 } }, &cloth, .{ .lin = .{ 103, 0, 0.7, 121, 0, 0.36 } });
        // sleeves, down to the rail they rest on
        p.poly(&.{ .{ 101.5, 169 }, .{ 105, 169 }, .{ 104.5, 181 }, .{ 99.5, 181 } }, &cloth, .{ .flat = 0.66 });
        p.poly(&.{ .{ 119, 169 }, .{ 122.5, 169 }, .{ 124.5, 181 }, .{ 119.5, 181 } }, &cloth, .{ .flat = 0.36 });
        // a seam, two folds, a belt, a collar
        p.rect(112, 172, 113, 201, &dim, .{ .flat = 0.2 });
        p.rect(107, 187, 108, 202, &dim, .{ .flat = 0.3 });
        p.rect(117, 185, 118, 202, &dim, .{ .flat = 0.14 });
        p.rect(101, 183, 123, 184, &dim, .{ .flat = 0.1 });
        p.put(112, 183, metal.at(5), k.pix);
        p.rect(108, 166, 117, 168, &dim, .{ .flat = 0.8 });
        p.fill(.{ .blob = .{ .cx = 112.5, .cy = 163.5, .rx = 3.4, .ry = 3.8 } }, &dim, .{ .flat = 0.1 });
        // light from the machine on one side of them, from the stall on the other
        var ry: i32 = 169;
        while (ry < 202) : (ry += 1) {
            const lx: i32 = @intFromFloat(@floor(if (ry < 181) 100.6 - 1.4 * fi(ry - 169) / 12 else 102.6 - 2.6 * fi(ry - 168) / 34));
            const rx: i32 = @intFromFloat(@floor(if (ry < 181) 122.4 + 1.6 * fi(ry - 169) / 12 else 121.2 + 2.6 * fi(ry - 168) / 34));
            if (@mod(ry, 5) != 0) p.put(lx, ry, cyan.at(2), k.tile);
            if (@mod(ry, 4) != 0) p.put(rx, ry, warm.at(2), k.tile);
        }
        // a satchel, on a strap across the back
        p.line(119.5, 169.5, 104.5, 190.5, 1.0, &dim, .{ .flat = 0.1 });
        var leather = k.smooth(wood);
        leather.bevel = 0.14;
        leather.dither = .none;
        p.rect(99, 189, 107, 198, &leather, .{ .lin = .{ 99, 0, 0.56, 107, 0, 0.36 } });
        p.rect(99, 189, 107, 190, &dim, .{ .flat = 0.2 });
        p.rect(99, 192, 107, 193, &leather, .{ .flat = 0.72 });
        p.put(103, 194, metal.at(5), k.pix);
        // the umbrella: a dome of eight gores, wet, lit from the lamp on their left
        var silk = k.smooth(umb);
        silk.grain = 0.03;
        var uy: i32 = 145;
        while (uy < 161) : (uy += 1) {
            var ux: i32 = 91;
            while (ux < 134) : (ux += 1) {
                const dx = (fi(ux) + 0.5 - 112.5) / 20;
                const dy = (fi(uy) + 0.5 - 160) / 13.5;
                if (dy > 0 or dx * dx + dy * dy > 1) continue;
                // Where on the dome: q runs across it along the curve, so the ribs bend with it.
                const q = dx / @sqrt(@max(1 - dy * dy, 0.02));
                const gore = frac((q * 0.5 + 0.5) * 4.0);
                if (uy == 159 and @abs(gore - 0.5) < 0.2) continue;
                var t = 0.86 - 0.62 * @sqrt((dx + 0.5) * (dx + 0.5) + (dy + 0.8) * (dy + 0.8));
                if (gore < 0.07 or gore > 0.93) t -= 0.16;
                if (uy >= 158) t -= 0.1;
                p.dab(ux, uy, &silk, t);
            }
        }
        p.put(112, 144, metal.at(5), k.pix);
        p.put(112, 145, metal.at(4), k.pix);
        p.put(103, 149, white.at(4), k.pix);
        p.put(104, 149, white.at(3), k.pix);
        p.put(100, 152, umb.at(4), k.pix);
    }

    {
        // The wet deck: what stands above it, upside down and broken, more whole in the puddles.
        const sheet = try p.add(.{ .name = "sheet", .shape = bd.disc, .size = 1.3, .stretch = 0.75, .core = 0.4, .power = 1.5, .glow = 0.16, .body = 1 });
        const puddles = [_][4]f32{ .{ 78, 232, 22, 5 }, .{ 146, 246, 26, 5 }, .{ 30, 244, 18, 4 }, .{ 136, 222, 14, 3 }, .{ 222, 248, 18, 4 } };
        var wy: i32 = 214;
        while (wy < N) : (wy += 1) {
            var wx: i32 = 0;
            while (wx < N) : (wx += 1) {
                const mirror: i32 = if (wx >= 172 and wx < 255) 226 else 214;
                if (wy < mirror) continue;
                var pooled = false;
                for (puddles) |q| {
                    const dx = (fi(wx) + 0.5 - q[0]) / q[2];
                    const dy = (fi(wy) + 0.5 - q[1]) / q[3];
                    if (dx * dx + dy * dy < 1 + 0.3 * (noise(fi(wx), fi(wy), 4, 81) - 0.5)) pooled = true;
                }
                if (!pooled and @mod(wx + wy, 2) != 0) continue;
                const wobble: i32 = @intFromFloat(@sin(fi(wy) * 1.9) * (if (pooled) @as(f32, 0.8) else 1.7));
                const src_x = wx + wobble;
                const src_y = mirror - 1 - @as(i32, @intFromFloat(fi(wy - mirror) * 1.7 + hash(wx, wy, 77) * 2));
                const src = p.colorAt(src_x, src_y);
                if (src == 0) continue;
                const col = doc.palette.items[src];
                const lum = @as(u32, col.r) * 3 + @as(u32, col.g) * 6 + @as(u32, col.b);
                if (!pooled and (lum < 900 or hash(wx, wy, 78) < 0.2)) continue;
                if (pooled and lum < 250) continue;
                p.put(wx, wy, src, if (pooled) sheet else k.dash);
            }
        }
    }

    {
        // Stools at the counter.
        for ([_]i32{ 190, 213, 236 }) |sx0| {
            p.rect(sx0 + 3, 230, sx0 + 5, 245, &rail, .{ .flat = 0.5 });
            p.rect(sx0 + 4, 230, sx0 + 5, 245, &rail, .{ .flat = 0.25 });
            p.rect(sx0, 244, sx0 + 8, 246, &body, .{ .flat = 0.3 });
            p.rect(sx0 + 1, 237, sx0 + 7, 238, &rail, .{ .flat = 0.42 });
            p.rect(sx0 - 1, 227, sx0 + 9, 230, &c.red, .{ .lin = .{ 0, 227, 0.75, 0, 230, 0.4 } });
            p.rect(sx0 - 1, 227, sx0 + 9, 228, &rail, .{ .flat = 0.85 });
        }
    }

    {
        // A cable across, and lanterns on it.
        var cx0: i32 = 0;
        while (cx0 < N) : (cx0 += 1) {
            const u = fi(cx0) / 255;
            const cy0 = fl(5 - 3 * u + 13 * (1 - (2 * u - 1) * (2 * u - 1)));
            p.put(cx0, cy0, metal.at(1), k.pix);
            if (@mod(cx0, 26) == 13) {
                const hot = @mod(@divFloor(cx0, 26), 2) == 0;
                const r = if (hot) warm else red;
                p.put(cx0, cy0 + 1, metal.at(2), k.pix);
                p.put(cx0, cy0 + 2, r.at(r.len - 2), k.pane);
                p.put(cx0, cy0 + 3, r.at(r.len - 1), lampdot);
                p.put(cx0 - 1, cy0 + 3, r.at(r.len - 2), k.pane);
                p.put(cx0 + 1, cy0 + 3, r.at(r.len - 2), k.pane);
                p.put(cx0 - 1, cy0 + 4, r.at(r.len - 3), k.pane);
                p.put(cx0, cy0 + 4, r.at(r.len - 2), k.pane);
                p.put(cx0 + 1, cy0 + 4, r.at(r.len - 3), k.pane);
                p.put(cx0, cy0 + 5, r.at(r.len - 3), k.pane);
            }
        }
    }

    {
        // Rain. A drop is the cell it crosses, drawn out into a streak of its own colour, a step
        // brighter: it shows against the lights and is lost against the dark, as rain is.
        const drop_shape = try p.shape("drop", &.{ .{ .x = 0, .y = -1 }, .{ .x = 0.05, .y = -0.2 }, .{ .x = 0.17, .y = -0.17 }, .{ .x = 0.17, .y = 0.17 }, .{ .x = 0.05, .y = 0.2 }, .{ .x = 0, .y = 1 }, .{ .x = -0.05, .y = 0.2 }, .{ .x = -0.17, .y = 0.17 }, .{ .x = -0.17, .y = -0.17 }, .{ .x = -0.05, .y = -0.2 } }, 0);
        const drop = try p.add(.{ .name = "drop", .shape = drop_shape, .size = 3.1, .rotation = 12, .core = 0.8, .power = 1.2, .glow = 0.3, .body = 1, .weight = 0.5 });
        var n: i32 = 0;
        var placed: usize = 0;
        while (placed < 300 and n < 4000) : (n += 1) {
            const rx: i32 = @intFromFloat(hash(n, 1, 91) * 255.99);
            const ry: i32 = @intFromFloat(hash(n, 2, 92) * 210);
            const i: usize = @intCast(ry * N + rx);
            if (p.splat[i] != k.tile and p.splat[i] != k.soft) continue;
            const r = p.ramps[i];
            if (r.len == 0) continue;
            var step: u8 = 0;
            while (step < r.len and r.at(step) != p.color[i]) step += 1;
            p.color[i] = r.at(@min(@as(usize, step) + 2, r.len - 1));
            p.splat[i] = drop;
            placed += 1;
        }
        // and where it lands
        for ([_][2]i32{ .{ 96, 149 }, .{ 124, 151 }, .{ 115, 146 }, .{ 30, 149 }, .{ 68, 97 }, .{ 200, 145 }, .{ 228, 145 }, .{ 84, 174 }, .{ 138, 174 }, .{ 165, 174 } }) |q| p.put(q[0], q[1], white.at(3), k.twinkle);
    }
    return doc;
}

pub fn main(init: std.process.Init) !void {
    try bd.emit(init, "skybridge", make);
}
