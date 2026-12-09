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
