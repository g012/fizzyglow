//! Turning an ordinary RGBA image into a glow document: one cell per source pixel, one palette
//! entry per colour. This is how an existing sprite gets the splat treatment.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const Document = model.Document;
const Color = model.Color;

pub const Options = struct {
    /// The splat every imported cell starts with.
    splat: u8 = 0,
    /// Pixels with less alpha than this become empty cells.
    alpha_threshold: u8 = 128,
    /// Undo an integer upscale (a sprite saved at 8x) before importing.
    detect_scale: bool = true,
};

pub const Error = error{ TooLarge, EmptyImage, OutOfMemory };

/// The largest block size `k` such that the image is made of uniform `k`x`k` blocks.
pub fn detectScale(rgba: []const u8, width: u32, height: u32) u32 {
    var k: u32 = @min(@min(width, height), 64);
    while (k >= 2) : (k -= 1) {
        if (width % k != 0 or height % k != 0) continue;
        if (uniformBlocks(rgba, width, height, k)) return k;
    }
    return 1;
}

fn uniformBlocks(rgba: []const u8, width: u32, height: u32, k: u32) bool {
    var by: u32 = 0;
    while (by < height) : (by += k) {
        var bx: u32 = 0;
        while (bx < width) : (bx += k) {
            const first = rgba[(@as(usize, by) * width + bx) * 4 ..][0..4];
            var y: u32 = 0;
            while (y < k) : (y += 1) {
                var x: u32 = 0;
                while (x < k) : (x += 1) {
                    const p = rgba[(@as(usize, by + y) * width + bx + x) * 4 ..][0..4];
                    if (!std.mem.eql(u8, first, p)) return false;
                }
            }
        }
    }
    return true;
}

pub fn fromRgba(gpa: Allocator, rgba: []const u8, width: u32, height: u32, options: Options) Error!Document {
    if (width == 0 or height == 0 or rgba.len < @as(usize, width) * height * 4) return error.EmptyImage;
    const k = if (options.detect_scale) detectScale(rgba, width, height) else 1;
    const w = width / k;
    const h = height / k;
    if (w > model.max_dim or h > model.max_dim) return error.TooLarge;

    var doc = try Document.init(gpa, w, h);
    errdefer doc.deinit();
    doc.palette.clearRetainingCapacity();
    try doc.palette.append(gpa, Color.transparent);
    const frame = &doc.frames.items[0];
    const splat = if (options.splat < doc.splats.items.len) options.splat else 0;

    // Colours are merged by dropping low bits until the image fits the palette.
    var shift: u3 = 0;
    while (true) : (shift += 1) {
        doc.palette.shrinkRetainingCapacity(1);
        var fits = true;
        var y: u32 = 0;
        outer: while (y < h) : (y += 1) {
            var x: u32 = 0;
            while (x < w) : (x += 1) {
                const p = rgba[(@as(usize, y * k) * width + x * k) * 4 ..][0..4];
                const i = doc.index(x, y);
                frame.splat[i] = splat;
                if (p[3] < options.alpha_threshold) {
                    frame.color[i] = 0;
                    continue;
                }
                const c = Color.rgb(reduce(p[0], shift), reduce(p[1], shift), reduce(p[2], shift));
                var found: ?usize = null;
                for (doc.palette.items[1..], 1..) |e, n| {
                    if (e.eql(c)) {
                        found = n;
                        break;
                    }
                }
                if (found == null) {
                    if (doc.palette.items.len >= model.max_palette) {
                        fits = false;
                        break :outer;
                    }
                    try doc.palette.append(gpa, c);
                    found = doc.palette.items.len - 1;
                }
                frame.color[i] = @intCast(found.?);
            }
        }
        if (fits or shift == 6) break;
    }
    return doc;
}

fn reduce(v: u8, shift: u3) u8 {
    if (shift == 0) return v;
    const q = v >> shift;
    // Spread the remaining levels back over 0..255.
    const levels: u32 = (@as(u32, 256) >> shift) - 1;
    return @intCast(@as(u32, q) * 255 / levels);
}

test "import undoes an upscale" {
    const gpa = std.testing.allocator;
    // A 2x2 image saved at 3x.
    var rgba: [6 * 6 * 4]u8 = undefined;
    for (0..6) |y| for (0..6) |x| {
        const on = (x / 3 + y / 3) % 2 == 0;
        const p = rgba[(y * 6 + x) * 4 ..][0..4];
        p.* = if (on) .{ 255, 0, 0, 255 } else .{ 0, 0, 0, 0 };
    };
    var doc = try fromRgba(gpa, &rgba, 6, 6, .{});
    defer doc.deinit();
    try std.testing.expectEqual(@as(u32, 2), doc.width);
    try std.testing.expectEqual(@as(usize, 2), doc.palette.items.len);
    try std.testing.expectEqual(@as(u8, 1), doc.frames.items[0].color[0]);
    try std.testing.expectEqual(@as(u8, 0), doc.frames.items[0].color[1]);
}
