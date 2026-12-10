//! Generates the example sprites in `samples/` (`zig build samples`). They are written from code
//! so they stay valid as the format grows, and so each one doubles as a worked example of the
//! model API: palette cycles, custom splats, eased transitions between frames.
const std = @import("std");
const glow = @import("glow");
const Document = glow.Document;
const Color = glow.Color;
const Splat = glow.Splat;

// Stock splat indices (see `model.stock_splats`).
const phosphor = 0;
const pixel = 1;
const soft = 2;
const shadow = 3;
const shard = 4;
const sparkle = 5;
const ring = 6;
const bloom = 7;

// Stock shape indices (see `model.stock_shapes`).
const disc = 0;
const square = 1;
const diamond = 2;
const triangle = 3;
const hexagon = 4;
const sparkle_shape = 5;
const star = 6;
const plus = 7;
const heart = 8;
const squircle = 9;

const Key = struct { ch: u8, color: u8, splat: u8 };

/// Paint a frame from rows of characters; anything not in `keys` is an empty cell.
fn paint(doc: *Document, frame: usize, rows: []const []const u8, keys: []const Key) void {
    const f = &doc.frames.items[frame];
    @memset(f.color, 0);
    @memset(f.splat, 0);
    for (rows, 0..) |row, y| {
        if (y >= doc.height) break;
        for (row, 0..) |ch, x| {
            if (x >= doc.width) break;
            for (keys) |k| {
                if (k.ch != ch) continue;
                const i = doc.index(@intCast(x), @intCast(y));
                f.color[i] = k.color;
                f.splat[i] = k.splat;
                break;
            }
        }
    }
}

fn addColor(doc: *Document, hex: []const u8) !u8 {
    try doc.palette.append(doc.gpa, try Color.parse(hex));
    return @intCast(doc.palette.items.len - 1);
}

fn addSplat(doc: *Document, splat: Splat) !u8 {
    return @intCast(try doc.addSplat(splat));
}

fn addFrames(doc: *Document, count: usize) !void {
    while (doc.frames.items.len < count) _ = try doc.insertFrame(doc.frames.items.len - 1, false);
}

/// A figure that is almost black on an almost black ground. Its one eye is a tall diamond that
/// breathes, flares, and blinks — all of it interpolation between four frames of the same cell.
fn shade(gpa: std.mem.Allocator) !Document {
    var doc = try Document.init(gpa, 16, 16);
    errdefer doc.deinit();
    doc.background = try Color.parse("#1b1e2e");
    doc.bloom = 0.8;

    const body = try addColor(&doc, "#0b0c12");
    const edge = try addColor(&doc, "#12141f");
    // The eye's colour is the first entry of a ramp that a pingpong cycle sweeps: a shimmer.
    const eye = try addColor(&doc, "#35e0ff");
    _ = try addColor(&doc, "#7af0ff");
    _ = try addColor(&doc, "#c8fbff");
    const eye_last = try addColor(&doc, "#59b8ff");
    try doc.cycles.append(gpa, .{ .from = eye, .to = eye_last, .ms = 260, .mode = .pingpong, .smooth = true });

    const eye_idle = try addSplat(&doc, .{ .name = "eye idle", .shape = diamond, .size = 0.62, .stretch = 2.3, .core = 0.05, .power = 1.7, .glow = 1.5 });
    const eye_flare = try addSplat(&doc, .{ .name = "eye flare", .shape = diamond, .size = 1.0, .stretch = 2.7, .core = 0.1, .power = 2.0, .glow = 2.6 });
    const eye_slit = try addSplat(&doc, .{ .name = "eye slit", .shape = diamond, .size = 0.75, .stretch = 0.16, .core = 0.0, .power = 1.2, .glow = 0.9 });

    const rows = [_][]const u8{
        "................",
        "......####......",
        "....e######e....",
        "...e########e...",
        "...##########...",
        "...#####O####...",
        "...##########...",
        "...e########e...",
        "....########....",
        "...e########e...",
        "..e##########e..",
        "..############..",
        "..############..",
        "..############..",
        "..e###e##e###e..",
        "................",
    };
    try addFrames(&doc, 4);
    const eyes = [_]u8{ eye_idle, eye_flare, eye_idle, eye_slit };
    for (eyes, 0..) |e, i| {
        paint(&doc, i, &rows, &.{
            .{ .ch = '#', .color = body, .splat = shadow },
            .{ .ch = 'e', .color = edge, .splat = shadow },
            .{ .ch = 'O', .color = eye, .splat = e },
        });
    }
    const f = doc.frames.items;
    f[0].hold = 500;
    f[0].ms = 520;
    f[0].ease = .{ .kind = .in };
    f[1].hold = 60;
    f[1].ms = 900;
    f[1].ease = .{ .kind = .out };
    f[2].hold = 700;
    f[2].ms = 90;
    f[2].ease = .{ .kind = .inout };
    f[3].hold = 40;
    f[3].ms = 140;
    // Overshoots on the way back open: the eye snaps a little too wide, then settles.
    f[3].ease = .{ .kind = .bezier, .p = .{ 0.3, 1.9, 0.6, 1.0 } };
    return doc;
}

/// A phosphor-dot alien. Two frames; the tentacles do not jump, their dots fade across.
fn alien(gpa: std.mem.Allocator) !Document {
    var doc = try Document.init(gpa, 14, 11);
    errdefer doc.deinit();
    doc.background = try Color.parse("#04060a");
    doc.scanlines = 0.25;
    const green = 5;
    const pink = 2;
    const eye = try addSplat(&doc, .{ .name = "eye", .shape = disc, .size = 0.8, .core = 0.7, .power = 1.4, .hole = 0.55, .glow = 1.5 });
    const a = [_][]const u8{
        "......##......",
        ".....####.....",
        "....######....",
        "...########...",
        "..##o####o##..",
        "..##########..",
        "..##########..",
        "...##.##.##...",
        "..#..#..#..#..",
        ".#..#....#..#.",
        "..............",
    };
    const b = [_][]const u8{
        "......##......",
        ".....####.....",
        "....######....",
        "...########...",
        "..##o####o##..",
        "..##########..",
        "..##########..",
        "...##.##.##...",
        "...#..##..#...",
        "..#..#..#..#..",
        "..............",
    };
    try addFrames(&doc, 2);
    const keys = [_]Key{
        .{ .ch = '#', .color = green, .splat = phosphor },
        .{ .ch = 'o', .color = pink, .splat = eye },
    };
    paint(&doc, 0, &a, &keys);
    paint(&doc, 1, &b, &keys);
    for (doc.frames.items) |*f| {
        f.hold = 260;
        f.ms = 160;
        f.ease = .{ .kind = .inout };
    }
    return doc;
}

/// A heartbeat: the same cells, a calm splat in one frame and a swollen, brighter one in the next.
fn heartSprite(gpa: std.mem.Allocator) !Document {
    var doc = try Document.init(gpa, 9, 8);
    errdefer doc.deinit();
    doc.background = try Color.parse("#0a0509");
    doc.loop = .pingpong;
    const red = try addColor(&doc, "#ff2348");
    const deep = try addColor(&doc, "#c2123a");
    const calm = try addSplat(&doc, .{ .name = "calm", .shape = squircle, .size = 0.55, .core = 0.55, .power = 1.6, .glow = 0.7, .body = 0.5 });
    const beat = try addSplat(&doc, .{ .name = "beat", .shape = heart, .size = 0.95, .core = 0.2, .power = 1.8, .glow = 1.25, .body = 0.3 });
    const shine = try addSplat(&doc, .{ .name = "shine", .shape = sparkle_shape, .size = 0.9, .core = 0.0, .power = 1.6, .glow = 0.9 });
    const shine_hot = try addSplat(&doc, .{ .name = "shine hot", .shape = sparkle_shape, .size = 1.9, .rotation = 45, .core = 0.0, .power = 1.5, .glow = 1.6 });
    const rows = [_][]const u8{
        ".##...##.",
        "#*##.####",
        "#########",
        "#########",
        ".#######.",
        "..ddddd..",
        "...ddd...",
        "....d....",
    };
    try addFrames(&doc, 2);
    paint(&doc, 0, &rows, &.{
        .{ .ch = '#', .color = red, .splat = calm },
        .{ .ch = 'd', .color = deep, .splat = calm },
        .{ .ch = '*', .color = 1, .splat = shine },
    });
    paint(&doc, 1, &rows, &.{
        .{ .ch = '#', .color = red, .splat = beat },
        .{ .ch = 'd', .color = deep, .splat = beat },
        .{ .ch = '*', .color = 1, .splat = shine_hot },
    });
    doc.frames.items[0].hold = 420;
    doc.frames.items[0].ms = 170;
    doc.frames.items[0].ease = .{ .kind = .out };
    doc.frames.items[1].hold = 30;
    return doc;
}

/// One frame, and it burns: the flame is a ramp of palette entries, banded by height, that a
/// cycle rolls upward. No pixel is ever redrawn.
fn torch(gpa: std.mem.Allocator) !Document {
    var doc = try Document.init(gpa, 9, 15);
    errdefer doc.deinit();
    doc.background = try Color.parse("#07050a");
    doc.bloom = 0.9;
    const wood = try addColor(&doc, "#6b4630");
    const wood_dark = try addColor(&doc, "#3d2a22");
    const iron = try addColor(&doc, "#8d93a6");
    const fire0 = try addColor(&doc, "#7a1408");
    _ = try addColor(&doc, "#c8300c");
    _ = try addColor(&doc, "#ff6a14");
    _ = try addColor(&doc, "#ffab2e");
    _ = try addColor(&doc, "#ffe27a");
    const fire5 = try addColor(&doc, "#ff8a1e");
    try doc.cycles.append(gpa, .{ .from = fire0, .to = fire5, .ms = 110, .mode = .reverse, .smooth = true });
    const ember = try addSplat(&doc, .{ .name = "ember", .shape = disc, .size = 1.25, .stretch = 1.25, .core = 0.0, .power = 2.4, .glow = 0.8 });
    const spark = try addSplat(&doc, .{ .name = "spark", .shape = sparkle_shape, .size = 1.0, .core = 0.0, .power = 1.6, .glow = 1.2 });
    const rows = [_][]const u8{
        "....s....",
        ".........",
        "....5..s.",
        "...454...",
        "...343...",
        "..23432..",
        "..12321..",
        ".0121210.",
        "..01010..",
        "..iiiii..",
        "...www...",
        "...wdw...",
        "...wdw...",
        "...wdw...",
        "...ddd...",
    };
    paint(&doc, 0, &rows, &.{
        .{ .ch = '0', .color = fire0, .splat = ember },
        .{ .ch = '1', .color = fire0 + 1, .splat = ember },
        .{ .ch = '2', .color = fire0 + 2, .splat = ember },
        .{ .ch = '3', .color = fire0 + 3, .splat = ember },
        .{ .ch = '4', .color = fire0 + 4, .splat = ember },
        .{ .ch = '5', .color = fire0 + 5, .splat = ember },
        .{ .ch = 's', .color = fire0 + 3, .splat = spark },
        .{ .ch = 'i', .color = iron, .splat = pixel },
        .{ .ch = 'w', .color = wood, .splat = pixel },
        .{ .ch = 'd', .color = wood_dark, .splat = pixel },
    });
    return doc;
}

/// Ordinary hard-pixel art with glow only where the fiction has a light: a visor and an antenna.
fn bot(gpa: std.mem.Allocator) !Document {
    var doc = try Document.init(gpa, 12, 14);
    errdefer doc.deinit();
    doc.background = try Color.parse("#0c0f18");
    const steel = try addColor(&doc, "#aeb6c9");
    const steel_dark = try addColor(&doc, "#5d667d");
    const rubber = try addColor(&doc, "#2b2f3d");
    const visor = try addColor(&doc, "#34f5c5");
    const lamp0 = try addColor(&doc, "#ff2e63");
    _ = try addColor(&doc, "#ff7a9a");
    const lamp2 = try addColor(&doc, "#ffd0dc");
    try doc.cycles.append(gpa, .{ .from = lamp0, .to = lamp2, .ms = 150, .mode = .pingpong, .smooth = true });
    const lamp = try addSplat(&doc, .{ .name = "lamp", .shape = sparkle_shape, .size = 1.5, .core = 0.0, .power = 1.5, .glow = 1.4 });
    const lamp_spin = try addSplat(&doc, .{ .name = "lamp spin", .shape = sparkle_shape, .size = 1.9, .rotation = 90, .core = 0.0, .power = 1.3, .glow = 1.7 });
    const screen = try addSplat(&doc, .{ .name = "screen", .shape = square, .size = 0.6, .core = 0.6, .power = 1.3, .glow = 1.0, .body = 0.6 });
    const a = [_][]const u8{
        ".....*......",
        ".....d......",
        "...######...",
        "..########..",
        "..#vvvvvv#..",
        "..#vvvvvv#..",
        "..########..",
        "...dddddd...",
        "..r######r..",
        "..r.####.r..",
        "....#..#....",
        "....d..d....",
        "...rr..rr...",
        "............",
    };
    const b = [_][]const u8{
        ".....*......",
        ".....d......",
        "...######...",
        "..########..",
        "..#vvvvvv#..",
        "..#vvvvvv#..",
        "..########..",
        "...dddddd...",
        ".r.######.r.",
        ".r..####..r.",
        "....#..#....",
        "...d....d...",
        "..rr....rr..",
        "............",
    };
    try addFrames(&doc, 2);
    paint(&doc, 0, &a, &.{
        .{ .ch = '#', .color = steel, .splat = pixel },
        .{ .ch = 'd', .color = steel_dark, .splat = pixel },
        .{ .ch = 'r', .color = rubber, .splat = pixel },
        .{ .ch = 'v', .color = visor, .splat = screen },
        .{ .ch = '*', .color = lamp0, .splat = lamp },
    });
    paint(&doc, 1, &b, &.{
        .{ .ch = '#', .color = steel, .splat = pixel },
        .{ .ch = 'd', .color = steel_dark, .splat = pixel },
        .{ .ch = 'r', .color = rubber, .splat = pixel },
        .{ .ch = 'v', .color = visor, .splat = screen },
        .{ .ch = '*', .color = lamp0, .splat = lamp_spin },
    });
    for (doc.frames.items) |*f| {
        f.hold = 180;
        f.ms = 140;
        f.ease = .{ .kind = .inout };
    }
    return doc;
}

/// Every stock shape turning into another one: what "any shape morphs into any shape" looks like.
fn morphs(gpa: std.mem.Allocator) !Document {
    var doc = try Document.init(gpa, 13, 5);
    errdefer doc.deinit();
    doc.background = try Color.parse("#05060b");
    doc.loop = .pingpong;
    doc.cell = 24;
    const Pair = struct { from: u16, to: u16, color: u8, spin: f32 = 0, hole: f32 = 0 };
    const pairs = [_]Pair{
        .{ .from = disc, .to = diamond, .color = 2 },
        .{ .from = square, .to = star, .color = 3, .spin = 36 },
        .{ .from = sparkle_shape, .to = disc, .color = 4, .hole = 0.6 },
        .{ .from = heart, .to = hexagon, .color = 5 },
        .{ .from = triangle, .to = plus, .color = 6, .spin = 60 },
        .{ .from = squircle, .to = sparkle_shape, .color = 7, .spin = 45 },
        .{ .from = diamond, .to = square, .color = 8, .spin = 90 },
        .{ .from = star, .to = heart, .color = 2 },
        .{ .from = hexagon, .to = triangle, .color = 3, .spin = 180 },
        .{ .from = plus, .to = disc, .color = 4 },
        .{ .from = disc, .to = star, .color = 5, .hole = 0.5 },
        .{ .from = square, .to = diamond, .color = 6 },
    };
    try addFrames(&doc, 2);
    for (pairs, 0..) |p, n| {
        const x: u32 = @intCast(1 + (n % 6) * 2);
        const y: u32 = @intCast(1 + (n / 6) * 2);
        const from = try addSplat(&doc, .{ .name = "from", .shape = p.from, .size = 0.62, .core = 0.5, .power = 1.5, .glow = 1.0 });
        const to = try addSplat(&doc, .{ .name = "to", .shape = p.to, .size = 0.9, .rotation = p.spin, .core = 0.15, .power = 1.8, .hole = p.hole, .glow = 1.2 });
        const i = doc.index(x, y);
        doc.frames.items[0].color[i] = p.color;
        doc.frames.items[0].splat[i] = from;
        doc.frames.items[1].color[i] = p.color;
        doc.frames.items[1].splat[i] = to;
    }
    doc.frames.items[0].hold = 250;
    doc.frames.items[0].ms = 900;
    doc.frames.items[0].ease = .{ .kind = .inout };
    doc.frames.items[1].hold = 250;
    return doc;
}

// ---- 16-bit sprites, seen on a CRT --------------------------------------------------------------
//
// The art below is drawn the way a 16-bit console's was: a dozen colours, and the tones between
// them made by dithering, counting on the tube to mix what the palette could not hold. The mixing
// is the splat: each cell is a dot wider than its cell, so it overlaps its neighbours, and where
// dots overlap their colours average. A checkerboard of two blues becomes a third blue; a dithered
// band becomes a gradient. The dot is flatter than it is wide, which leaves the rows faintly
// apart, as scanlines.

const Crt = struct { dot: u8, hot: u8 };

/// The phosphor dot, and a brighter one for what should bloom.
fn addCrt(doc: *Document) !Crt {
    return .{
        .dot = try addSplat(doc, .{ .name = "crt dot", .shape = disc, .size = 1.55, .stretch = 0.54, .core = 0.0, .power = 1.6, .glow = 0.16, .body = 1.0 }),
        .hot = try addSplat(doc, .{ .name = "crt hot", .shape = disc, .size = 1.55, .stretch = 0.54, .core = 0.0, .power = 1.6, .glow = 0.38, .body = 1.0 }),
    };
}

const bayer2 = [4]f32{ 0.125, 0.625, 0.875, 0.375 };
const bayer4 = [16]f32{ 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };

/// Which of `n` steps of a ramp a tone `v` (0..1) falls on at this cell, dithered with a 2x2
/// pattern: flat tones, quarter tones and the checkerboard, which is all a sprite's shading used.
fn step2(v: f32, x: usize, y: usize, n: usize) usize {
    return stepAt(v, bayer2[(y & 1) * 2 + (x & 1)], n);
}

/// The same with a 4x4 pattern: sixteen tones between two colours, for skies.
fn step4(v: f32, x: usize, y: usize, n: usize) usize {
    return stepAt(v, (bayer4[(y & 3) * 4 + (x & 3)] + 0.5) / 16.0, n);
}

fn stepAt(v: f32, threshold: f32, n: usize) usize {
    const s = std.math.clamp(v, 0, 1) * @as(f32, @floatFromInt(n - 1));
    const lo = @floor(s);
    var i: usize = @intFromFloat(lo);
    if (s - lo > threshold) i += 1;
    return @min(i, n - 1);
}

/// A part of a sprite that is shaded rather than drawn: every cell marked `ch` takes a colour of
/// `ramp` (dark to light) from where it sits across its row, as if the part were a rounded volume
/// lit from `peak` (0 the left edge, 1 the right).
const Volume = struct { ch: u8, ramp: []const u8, splat: u8, peak: f32 = 0.64 };

/// Paint rows of characters at `ox`, over what is there. `keys` are flat colours, `volumes` are
/// shaded. With `force`, every cell uses that splat whatever its key says.
fn stamp(doc: *Document, frame: usize, ox: usize, rows: []const []const u8, keys: []const Key, volumes: []const Volume, force: ?u8) void {
    const f = &doc.frames.items[frame];
    for (rows, 0..) |row, y| {
        if (y >= doc.height) break;
        cells: for (row, 0..) |ch, x| {
            if (ox + x >= doc.width) break;
            const i = doc.index(@intCast(ox + x), @intCast(y));
            for (keys) |k| {
                if (k.ch != ch) continue;
                f.color[i] = k.color;
                f.splat[i] = force orelse k.splat;
                continue :cells;
            }
            for (volumes) |vol| {
                if (vol.ch != ch) continue;
                const first = std.mem.indexOfScalar(u8, row, ch).?;
                const last = std.mem.lastIndexOfScalar(u8, row, ch).?;
                const u = (@as(f32, @floatFromInt(x - first)) + 0.5) / @as(f32, @floatFromInt(last - first + 1));
                const away = (u - vol.peak) / @max(vol.peak, 1 - vol.peak);
                f.color[i] = vol.ramp[step2(1.0 - away * away, x, y, vol.ramp.len)];
                f.splat[i] = force orelse vol.splat;
                continue :cells;
            }
        }
    }
}

const mage_w = 24;
const mage_h = 32;

// `c` is cloth and `y` the crystal: both shaded by `stamp`. The rest is drawn.
const mage_rows = [mage_h][]const u8{
    "........................",
    "......ooo...............",
    ".....occcoo.............",
    "......oocccoo.......oo..",
    "........occcco.....oyyo.",
    ".......occcccco...oyyyyo",
    ".......occcccco...oyyyyo",
    "......occcccccco...oyyo.",
    "......occcccccco....oo..",
    ".....occcccccccco...Tt..",
    ".....oGGgGGGGgGGo...Tt..",
    "...oooccccccccccooo.Tt..",
    "..occccccccccccccccoTt..",
    "..occccccccccccccccoTt..",
    "...ooHHssssssssHHoo.Tt..",
    "....oHhSSSSSSSShHo..Tt..",
    "....oHSEeSSSSEeSHo..Tt..",
    "....oHSEeSSSSEeSHo..Tt..",
    "....oHSbSSSSSSbSHo..Tt..",
    ".....oHSSSmmSSSHo...Tt..",
    "......oossSSSSsoo...Tt..",
    ".....orRRRRRRRRro...Tt..",
    "....occrrRRGRRrccoo.Tt..",
    "...occcccccGccccccoSSso.",
    "...occcccccGccccccoSSso.",
    "...occcccccGcccccco.Tt..",
    "..occccccccGcccccccoTt..",
    "..occccccccGcccccccoTt..",
    "..occccccccccccccccoTt..",
    "..oGGgGGGGGGgGGGGgGoTt..",
    "...oooBBBooooBBBooo.Tt..",
    "......ooo....ooo....tt..",
};

const MagePalette = struct {
    keys: [16]Key,
    cloth: [4]u8,
    crystal: [4]u8,
};

/// The mage's sixteen colours. `dot` draws everything but the crystal.
fn magePalette(doc: *Document, dot: u8) !MagePalette {
    const outline = try addColor(doc, "#1b1428");
    const cloth = [4]u8{ try addColor(doc, "#232a5c"), try addColor(doc, "#34489a"), try addColor(doc, "#4f7fd0"), try addColor(doc, "#8cc4f0") };
    const skin = try addColor(doc, "#f4cfa6");
    const skin_shade = try addColor(doc, "#cf9068");
    const blush = try addColor(doc, "#ea8f80");
    const hair = try addColor(doc, "#6e3f24");
    const hair_light = try addColor(doc, "#a86a36");
    const white = try addColor(doc, "#ffffff");
    const red = try addColor(doc, "#c2484c");
    const red_dark = try addColor(doc, "#7e2a3c");
    const gold = try addColor(doc, "#e8b83a");
    const crystal = [4]u8{ try addColor(doc, "#c8621a"), try addColor(doc, "#ff9a2e"), try addColor(doc, "#ffd45a"), try addColor(doc, "#fff6c8") };
    return .{
        .cloth = cloth,
        .crystal = crystal,
        .keys = .{
            .{ .ch = 'o', .color = outline, .splat = dot },
            .{ .ch = 'e', .color = outline, .splat = dot },
            .{ .ch = 'S', .color = skin, .splat = dot },
            .{ .ch = 's', .color = skin_shade, .splat = dot },
            .{ .ch = 'm', .color = skin_shade, .splat = dot },
            .{ .ch = 'b', .color = blush, .splat = dot },
            .{ .ch = 'H', .color = hair, .splat = dot },
            .{ .ch = 'h', .color = hair_light, .splat = dot },
            .{ .ch = 'B', .color = hair, .splat = dot },
            .{ .ch = 'T', .color = hair_light, .splat = dot },
            .{ .ch = 't', .color = hair, .splat = dot },
            .{ .ch = 'E', .color = white, .splat = dot },
            .{ .ch = 'R', .color = red, .splat = dot },
            .{ .ch = 'r', .color = red_dark, .splat = dot },
            .{ .ch = 'G', .color = gold, .splat = dot },
            .{ .ch = 'g', .color = crystal[3], .splat = dot },
        },
    };
}

/// A mage of the sixteen-bit kind, on a tube. Sixteen colours; the folds of the cloth and the
/// facets of the crystal are dither that the overlapping dots turn into gradients. It breathes
/// (the upper body sinks by a row, cross-faded, so it moves by less than a pixel at a time),
/// blinks, and the crystal swells with each breath.
fn mage(gpa: std.mem.Allocator) !Document {
    var doc = try Document.init(gpa, mage_w, mage_h);
    errdefer doc.deinit();
    doc.background = try Color.parse("#0a0812");
    doc.bloom = 0.5;
    const crt = try addCrt(&doc);
    const ember = try addSplat(&doc, .{ .name = "ember", .shape = disc, .size = 1.55, .stretch = 0.54, .core = 0.0, .power = 1.6, .glow = 0.22, .body = 1.0 });
    const ember_high = try addSplat(&doc, .{ .name = "ember high", .shape = disc, .size = 1.9, .stretch = 0.6, .core = 0.0, .power = 1.8, .glow = 0.7, .body = 1.0 });
    const pal = try magePalette(&doc, crt.dot);

    // Breathing in: everything from the hands up sinks one row, and the robe loses the row.
    var sunk: [mage_h][]const u8 = mage_rows;
    for (1..26) |y| sunk[y] = mage_rows[y - 1];
    var blink: [mage_h][]const u8 = mage_rows;
    blink[16] = "....oHSSSSSSSSSSHo..Tt..";
    blink[17] = "....oHSeeSSSSeeSHo..Tt..";

    try addFrames(&doc, 4);
    const poses = [_]struct { rows: []const []const u8, ember: u8 }{
        .{ .rows = &mage_rows, .ember = ember },
        .{ .rows = &sunk, .ember = ember_high },
        .{ .rows = &mage_rows, .ember = ember },
        .{ .rows = &blink, .ember = ember },
    };
    for (poses, 0..) |pose, i| {
        stamp(&doc, i, 0, pose.rows, &pal.keys, &.{
            .{ .ch = 'c', .ramp = &pal.cloth, .splat = crt.dot },
            .{ .ch = 'y', .ramp = &pal.crystal, .splat = pose.ember, .peak = 0.55 },
        }, null);
    }
    const f = doc.frames.items;
    f[0].hold = 250;
    f[0].ms = 800;
    f[0].ease = .{ .kind = .inout };
    f[1].hold = 150;
    f[1].ms = 800;
    f[1].ease = .{ .kind = .inout };
    f[2].hold = 600;
    f[2].ms = 60;
    f[3].hold = 70;
    f[3].ms = 90;
    return doc;
}

/// The mage twice: as the cells are, hard square pixels, and as a tube shows them. Same cells,
/// same sixteen colours; only the splat differs.
fn crtCompare(gpa: std.mem.Allocator) !Document {
    var doc = try Document.init(gpa, mage_w * 2 + 2, mage_h);
    errdefer doc.deinit();
    doc.background = try Color.parse("#0a0812");
    doc.bloom = 0.5;
    const crt = try addCrt(&doc);
    const pal = try magePalette(&doc, crt.dot);
    const hard = [_]Volume{ .{ .ch = 'c', .ramp = &pal.cloth, .splat = pixel }, .{ .ch = 'y', .ramp = &pal.crystal, .splat = pixel, .peak = 0.55 } };
    const tube = [_]Volume{ .{ .ch = 'c', .ramp = &pal.cloth, .splat = crt.dot }, .{ .ch = 'y', .ramp = &pal.crystal, .splat = crt.hot, .peak = 0.55 } };
    stamp(&doc, 0, 0, &mage_rows, &pal.keys, &hard, pixel);
    stamp(&doc, 0, mage_w + 2, &mage_rows, &pal.keys, &tube, null);
    return doc;
}

/// Dusk over a lake, from eighteen colours. The sky is six of them and a 4x4 dither; the water is
/// the sky again, upside down and in streaks; the glitter under the sun is a palette cycle.
fn dusk(gpa: std.mem.Allocator) !Document {
    const w = 48;
    const h = 32;
    const horizon = 20;
    var doc = try Document.init(gpa, w, h);
    errdefer doc.deinit();
    doc.background = try Color.parse("#07060f");
    doc.bloom = 0.6;
    const crt = try addCrt(&doc);
    const star_dot = try addSplat(&doc, .{ .name = "star", .shape = sparkle_shape, .size = 1.5, .core = 0.0, .power = 1.6, .glow = 1.2, .body = 0.5 });

    const sky = [6]u8{ try addColor(&doc, "#141433"), try addColor(&doc, "#3a1f5c"), try addColor(&doc, "#7a2d6e"), try addColor(&doc, "#c8465e"), try addColor(&doc, "#f08048"), try addColor(&doc, "#ffc45a") };
    const sun = try addColor(&doc, "#fff0a8");
    const rock = [3]u8{ try addColor(&doc, "#261f52"), try addColor(&doc, "#44387e"), try addColor(&doc, "#b0709a") };
    const pine = try addColor(&doc, "#0b0918");
    const pine_light = try addColor(&doc, "#5a2f5e");
    // Two runs that cycle: the glitter on the water, and the stars.
    const glitter = try addColor(&doc, "#fff0a8");
    _ = try addColor(&doc, "#ffc45a");
    _ = try addColor(&doc, "#f08048");
    const glitter_last = try addColor(&doc, "#c8465e");
    try doc.cycles.append(gpa, .{ .from = glitter, .to = glitter_last, .ms = 170, .mode = .forward, .smooth = true });
    const star_first = try addColor(&doc, "#f4f0ff");
    const star_last = try addColor(&doc, "#6a5a9a");
    try doc.cycles.append(gpa, .{ .from = star_first, .to = star_last, .ms = 900, .mode = .pingpong, .smooth = true });

    const f = &doc.frames.items[0];
    const sun_x: f32 = 31.0;
    const sun_y: f32 = 19.5;
    const sun_r: f32 = 5.2;

    // How far up the sky's ramp a point is: lighter toward the horizon, and around the sun.
    const tone = struct {
        fn at(x: f32, y: f32) f32 {
            const down = std.math.pow(f32, std.math.clamp(y / 19.0, 0, 1), 1.25);
            const dx = (x - 31.0) / 20.0;
            const dy = (y - 19.5) / 12.0;
            return std.math.clamp(down * 0.86 + 0.3 * @exp(-(dx * dx + dy * dy) * 2.2), 0, 1);
        }
    }.at;

    // Clouds: flat ellipses, dark above and lit from below.
    const clouds = [_][4]f32{ .{ 9, 6.5, 8, 1.6 }, .{ 15, 8, 6, 1.2 }, .{ 38, 4.5, 7, 1.3 }, .{ 43, 6, 5, 1.1 }, .{ 22, 12.5, 6, 0.9 }, .{ 6, 13.5, 5, 0.8 } };
    // The far range, in rows above the horizon.
    const range = [w]u8{ 2, 3, 4, 5, 6, 7, 6, 5, 4, 5, 6, 7, 8, 9, 8, 7, 6, 5, 4, 3, 3, 4, 5, 4, 3, 2, 2, 1, 1, 1, 1, 1, 1, 1, 2, 2, 3, 4, 5, 6, 5, 4, 5, 6, 7, 6, 5, 4 };

    for (0..h) |y| {
        for (0..w) |x| {
            const i = doc.index(@intCast(x), @intCast(y));
            const fx = @as(f32, @floatFromInt(x)) + 0.5;
            const fy = @as(f32, @floatFromInt(y)) + 0.5;
            f.splat[i] = crt.dot;
            if (y < horizon) {
                f.color[i] = sky[step4(tone(fx, fy), x, y, sky.len)];
                for (clouds) |c| {
                    const cx = (fx - c[0]) / c[2];
                    const cy = (fy - c[1]) / c[3];
                    if (cx * cx + cy * cy >= 1) continue;
                    // The underside takes the light of the horizon; the top stays in shadow.
                    const lit = std.math.clamp(0.5 + cy * 0.6, 0, 1) * (0.35 + 0.65 * tone(fx, fy + 6));
                    f.color[i] = sky[1 + step2(lit, x, y, 4)];
                }
                const sx = fx - sun_x;
                const sy = fy - sun_y;
                if (sx * sx + sy * sy < sun_r * sun_r) {
                    f.color[i] = if (sx * sx + sy * sy < (sun_r - 1.6) * (sun_r - 1.6)) sun else sky[5];
                    f.splat[i] = crt.hot;
                }
                const peak = range[x];
                if (horizon - y <= peak) {
                    // A slope that climbs toward the sun is lit; the top of the tall ones catches the last of it.
                    const next = range[@min(x + 1, w - 1)];
                    const rising = next > peak or (next == peak and x > 0 and range[x - 1] < peak);
                    const depth = peak - @as(u8, @intCast(horizon - y));
                    const light: f32 = if (rising) 0.75 - 0.25 * @as(f32, @floatFromInt(depth)) else 0.0;
                    var c = rock[step2(std.math.clamp(light, 0, 1) * 0.5, x, y, 3)];
                    if (depth == 0 and peak >= 7) c = rock[2];
                    f.color[i] = c;
                    f.splat[i] = crt.dot;
                }
            } else {
                // The sky again, mirrored and squeezed, broken into streaks that drift sideways.
                const depth = @as(f32, @floatFromInt(y - horizon)) + 0.5;
                const up = 19.5 - depth * 1.5;
                const drift = @sin(depth * 1.7) * 1.5;
                var v = tone(fx + drift, up) * (0.92 - depth * 0.035);
                const peak = range[@intFromFloat(std.math.clamp(fx + drift, 0, w - 1))];
                if (peak >= 2 and depth * 1.6 < @as(f32, @floatFromInt(peak))) v *= 0.3;
                // Only the row decides the threshold: the dither lies in lines, as water does.
                f.color[i] = sky[stepAt(v, bayer4[(y & 3) * 4 + ((x / 3 + y) & 3)] / 16.0 + 0.03, sky.len)];
                // The sun's path: short dashes that slide from row to row, wider toward the shore.
                const half = 1.6 + depth * 0.38;
                if (@abs(fx - sun_x) < half and (x + y * 3) % 4 < 2) {
                    f.color[i] = glitter + @as(u8, @intCast((x / 2 + y) % 4));
                    f.splat[i] = crt.hot;
                }
            }
        }
    }

    // Stars, where the sky is still dark.
    const stars = [_][2]u8{ .{ 3, 2 }, .{ 12, 1 }, .{ 20, 3 }, .{ 27, 1 }, .{ 33, 2 }, .{ 45, 1 }, .{ 24, 7 }, .{ 1, 9 }, .{ 30, 5 } };
    for (stars, 0..) |s, n| {
        const i = doc.index(s[0], s[1]);
        f.color[i] = if (n % 2 == 0) star_first else star_last;
        f.splat[i] = star_dot;
    }

    // The near shore: two banks and their pines, in silhouette.
    const pines = [_][3]u8{ .{ 3, 27, 13 }, .{ 8, 28, 9 }, .{ 12, 29, 6 }, .{ 44, 28, 11 }, .{ 40, 29, 7 } };
    for (0..h) |y| {
        for (0..w) |x| {
            const fx = @as(f32, @floatFromInt(x));
            const left = 26.0 + fx * 0.22;
            const right = 27.0 + (47.0 - fx) * (47.0 - fx) * 0.05;
            var dark = @as(f32, @floatFromInt(y)) >= @min(left, right);
            var edge = false;
            for (pines) |p| {
                if (y > p[1] or y + p[2] <= p[1]) continue;
                // From the tip down: tiers that widen, each a little wider than the last.
                const row = p[2] - (p[1] - @as(u8, @intCast(y))) - 1;
                const half = (row % 3) + row / 3;
                const dxp = @as(i32, @intCast(x)) - @as(i32, p[0]);
                if (@abs(dxp) <= half) {
                    dark = true;
                    edge = dxp == half and half > 0;
                }
            }
            if (!dark) continue;
            const i = doc.index(@intCast(x), @intCast(y));
            f.color[i] = if (edge) pine_light else pine;
            f.splat[i] = crt.dot;
        }
    }

    // Someone on the shore, watching: a pointed hat, and a staff whose ember keeps time with the water.
    const watcher = [_][]const u8{ ".x.", "xxx", ".x.", "xxx", "xxx" };
    for (watcher, 0..) |row, y| {
        for (row, 0..) |ch, x| {
            if (ch != 'x') continue;
            const i = doc.index(@intCast(17 + x), @intCast(25 + y));
            f.color[i] = pine;
            f.splat[i] = crt.dot;
        }
    }
    for (26..30) |y| {
        const i = doc.index(21, @intCast(y));
        f.color[i] = pine_light;
        f.splat[i] = crt.dot;
    }
    const ember = doc.index(21, 25);
    f.color[ember] = glitter;
    f.splat[ember] = crt.hot;
    return doc;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "samples";

    const Sample = struct { name: []const u8, make: *const fn (std.mem.Allocator) anyerror!Document };
    const samples = [_]Sample{
        .{ .name = "shade", .make = shade },
        .{ .name = "alien", .make = alien },
        .{ .name = "heart", .make = heartSprite },
        .{ .name = "torch", .make = torch },
        .{ .name = "bot", .make = bot },
        .{ .name = "morphs", .make = morphs },
        .{ .name = "mage", .make = mage },
        .{ .name = "crt-compare", .make = crtCompare },
        .{ .name = "dusk", .make = dusk },
    };
    for (samples) |s| {
        var doc = try s.make(gpa);
        defer doc.deinit();
        const bytes = try glow.save(&doc, gpa);
        defer gpa.free(bytes);
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}.glow", .{ dir, s.name });
        defer gpa.free(path);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
        std.debug.print("wrote {s}\n", .{path});
    }
}
