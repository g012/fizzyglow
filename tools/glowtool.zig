//! glowtool: render `.glow` files from the command line.
//!
//!   glowtool info  <in.glow>
//!   glowtool render <in.glow> <out.png> [--time MS | --frame N] [--scale N] [--mode solid|straight|premultiplied]
//!   glowtool sheet  <in.glow> <out.png> [--steps N] [--span MS] [--scale N]
//!
//! `sheet` lays `--steps` evenly spaced moments of the animation side by side: a quick way to see
//! a transition or a palette cycle without a player.
const std = @import("std");
const glow = @import("glow");

const usage =
    \\usage:
    \\  glowtool info   <in.glow>
    \\  glowtool render <in.glow> <out.png> [--time MS | --frame N] [--scale N] [--mode solid|straight|premultiplied]
    \\  glowtool sheet  <in.glow> <out.png> [--steps N] [--span MS] [--scale N]
    \\
;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return fail(usage, .{});

    const command = args[1];
    const cwd = std.Io.Dir.cwd();
    const bytes = cwd.readFileAlloc(io, args[2], gpa, .limited(64 << 20)) catch |err|
        return fail("cannot read {s}: {s}\n", .{ args[2], @errorName(err) });
    defer gpa.free(bytes);
    var doc = glow.load(gpa, bytes) catch |err|
        return fail("{s} is not a readable .glow file: {s}\n", .{ args[2], @errorName(err) });
    defer doc.deinit();

    if (std.mem.eql(u8, command, "info")) {
        std.debug.print("{s}: {d}x{d}, {d} frame(s), {d} colours, {d} splats, {d} shapes, {d} cycle(s), {d:.0} ms {s}\n", .{
            args[2],                 doc.width,              doc.height,             doc.frames.items.len,
            doc.palette.items.len,   doc.splats.items.len,   doc.shapes.items.len,   doc.cycles.items.len,
            doc.duration(),          @tagName(doc.loop),
        });
        return;
    }
    if (args.len < 4) return fail(usage, .{});
    const out_path = args[3];

    var scale: u32 = doc.cell;
    var time: ?f64 = null;
    var frame: ?usize = null;
    var steps: u32 = 8;
    var span: ?f64 = null;
    var mode: glow.Mode = .solid;
    var i: usize = 4;
    while (i + 1 < args.len) : (i += 2) {
        const key = args[i];
        const value = args[i + 1];
        if (std.mem.eql(u8, key, "--scale")) {
            scale = std.fmt.parseInt(u32, value, 10) catch return fail("bad --scale\n", .{});
        } else if (std.mem.eql(u8, key, "--time")) {
            time = std.fmt.parseFloat(f64, value) catch return fail("bad --time\n", .{});
        } else if (std.mem.eql(u8, key, "--frame")) {
            frame = std.fmt.parseInt(usize, value, 10) catch return fail("bad --frame\n", .{});
        } else if (std.mem.eql(u8, key, "--steps")) {
            steps = std.fmt.parseInt(u32, value, 10) catch return fail("bad --steps\n", .{});
        } else if (std.mem.eql(u8, key, "--span")) {
            span = std.fmt.parseFloat(f64, value) catch return fail("bad --span\n", .{});
        } else if (std.mem.eql(u8, key, "--mode")) {
            mode = std.meta.stringToEnum(glow.Mode, value) orelse return fail("bad --mode\n", .{});
        } else return fail("unknown option {s}\n", .{key});
    }
    scale = std.math.clamp(scale, 1, 64);

    var renderer = glow.Renderer.init(gpa);
    defer renderer.deinit();
    const dims = glow.size(&doc, scale);
    const frame_len = @as(usize, dims.w) * dims.h * 4;

    if (std.mem.eql(u8, command, "render")) {
        const pixels = try gpa.alloc(u8, frame_len);
        defer gpa.free(pixels);
        const state: glow.State = if (frame) |f|
            glow.State.still(@min(f, doc.frames.items.len - 1), time orelse 0)
        else
            glow.State.at(&doc, time orelse 0);
        try renderer.render(&doc, state, scale, mode, pixels);
        try writePng(gpa, io, out_path, pixels, dims.w, dims.h);
    } else if (std.mem.eql(u8, command, "sheet")) {
        steps = std.math.clamp(steps, 1, 64);
        const total = span orelse if (doc.duration() > 0) doc.duration() else 1000.0;
        const pixels = try gpa.alloc(u8, frame_len);
        defer gpa.free(pixels);
        const sheet_w = dims.w * steps;
        const sheet = try gpa.alloc(u8, @as(usize, sheet_w) * dims.h * 4);
        defer gpa.free(sheet);
        var s: u32 = 0;
        while (s < steps) : (s += 1) {
            const t = total * @as(f64, @floatFromInt(s)) / @as(f64, @floatFromInt(steps));
            try renderer.render(&doc, glow.State.at(&doc, t), scale, mode, pixels);
            var y: u32 = 0;
            while (y < dims.h) : (y += 1) {
                const src = pixels[@as(usize, y) * dims.w * 4 ..][0 .. dims.w * 4];
                const dst = sheet[(@as(usize, y) * sheet_w + s * dims.w) * 4 ..][0 .. dims.w * 4];
                @memcpy(dst, src);
            }
        }
        try writePng(gpa, io, out_path, sheet, sheet_w, dims.h);
    } else return fail(usage, .{});
}

fn writePng(gpa: std.mem.Allocator, io: std.Io, path: []const u8, rgba: []const u8, w: u32, h: u32) !void {
    const encoded = try glow.png.encode(gpa, rgba, w, h);
    defer gpa.free(encoded);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = encoded });
}

fn fail(comptime fmt: []const u8, args: anytype) error{Failed} {
    std.debug.print(fmt, args);
    return error.Failed;
}
