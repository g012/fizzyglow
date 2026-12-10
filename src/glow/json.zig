//! The `.glow` file format: one JSON object, readable and diffable. See the format section of `README.md`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const Document = model.Document;
const Color = model.Color;
const Shape = model.Shape;
const Splat = model.Splat;
const Frame = model.Frame;
const Ease = model.Ease;
const Cycle = model.Cycle;
const Point = model.Point;

pub const format_version = 1;

pub const LoadError = error{ NotAGlowFile, UnsupportedVersion, InvalidDocument, OutOfMemory };

// ---- writing --------------------------------------------------------------------------

/// The document as `.glow` JSON. Caller owns the bytes.
pub fn save(doc: *const Document, gpa: Allocator) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    try write(doc, &aw.writer);
    return aw.toOwnedSlice();
}

pub fn write(doc: *const Document, w: *std.Io.Writer) !void {
    try w.print("{{\n  \"fizzyglow\": {d},\n", .{format_version});
    try w.print("  \"width\": {d},\n  \"height\": {d},\n", .{ doc.width, doc.height });
    try w.print("  \"cell\": {d},\n  \"margin\": {d},\n", .{ doc.cell, doc.margin });
    try w.writeAll("  \"background\": ");
    try writeColor(w, doc.background);
    try w.writeAll(",\n  \"exposure\": ");
    try num(w, doc.exposure);
    try w.writeAll(",\n  \"bloom\": ");
    try num(w, doc.bloom);
    try w.writeAll(",\n  \"scanlines\": ");
    try num(w, doc.scanlines);
    try w.print(",\n  \"loop\": \"{s}\",\n", .{@tagName(doc.loop)});

    try w.writeAll("  \"palette\": [");
    for (doc.palette.items, 0..) |c, i| {
        if (i > 0) try w.writeAll(", ");
        if (i % 8 == 0) try w.writeAll("\n    ");
        try writeColor(w, c);
    }
    try w.writeAll("\n  ],\n");

    try w.writeAll("  \"cycles\": [");
    for (doc.cycles.items, 0..) |c, i| {
        try w.writeAll(if (i > 0) ",\n    " else "\n    ");
        try w.print("{{\"from\": {d}, \"to\": {d}, \"ms\": ", .{ c.from, c.to });
        try num(w, c.ms);
        try w.print(", \"mode\": \"{s}\", \"smooth\": {}}}", .{ @tagName(c.mode), c.smooth });
    }
    try w.writeAll(if (doc.cycles.items.len > 0) "\n  ],\n" else "],\n");

    try w.writeAll("  \"shapes\": [");
    for (doc.shapes.items, 0..) |s, i| {
        try w.writeAll(if (i > 0) ",\n    " else "\n    ");
        try w.writeAll("{\"name\": ");
        try str(w, s.name);
        try w.print(", \"kind\": \"{s}\"", .{@tagName(s.kind)});
        if (s.smooth != 0) {
            try w.writeAll(", \"smooth\": ");
            try num(w, s.smooth);
        }
        if (s.kind == .poly) {
            try w.writeAll(", \"points\": [");
            for (s.points, 0..) |p, k| {
                if (k > 0) try w.writeAll(", ");
                try w.writeByte('[');
                try num(w, p.x);
                try w.writeAll(", ");
                try num(w, p.y);
                try w.writeByte(']');
            }
            try w.writeByte(']');
        }
        try w.writeByte('}');
    }
    try w.writeAll("\n  ],\n");

    try w.writeAll("  \"splats\": [");
    for (doc.splats.items, 0..) |s, i| {
        try w.writeAll(if (i > 0) ",\n    " else "\n    ");
        try w.writeAll("{\"name\": ");
        try str(w, s.name);
        try w.print(", \"shape\": {d}", .{s.shape});
        inline for (splat_fields) |f| {
            try w.writeAll(", \"" ++ f ++ "\": ");
            try num(w, @field(s, f));
        }
        try w.writeByte('}');
    }
    try w.writeAll("\n  ],\n");

    try w.writeAll("  \"frames\": [");
    for (doc.frames.items, 0..) |f, i| {
        try w.writeAll(if (i > 0) ",\n    " else "\n    ");
        try w.print("{{\"hold\": {d}, \"ms\": {d}, \"ease\": ", .{ f.hold, f.ms });
        if (f.ease.kind == .bezier) {
            try w.writeByte('[');
            for (f.ease.p, 0..) |v, k| {
                if (k > 0) try w.writeAll(", ");
                try num(w, v);
            }
            try w.writeByte(']');
        } else {
            try w.print("\"{s}\"", .{@tagName(f.ease.kind)});
        }
        try w.writeAll(",\n      \"color\": ");
        try writeRows(w, f.color, doc.width, doc.height);
        try w.writeAll(",\n      \"splat\": ");
        try writeRows(w, f.splat, doc.width, doc.height);
        try w.writeByte('}');
    }
    try w.writeAll("\n  ]\n}\n");
}

const splat_fields = [_][]const u8{ "size", "stretch", "rotation", "core", "power", "hole", "glow", "body", "weight", "dx", "dy" };

fn writeRows(w: *std.Io.Writer, cells: []const u8, width: u32, height: u32) !void {
    try w.writeByte('[');
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        try w.writeAll(if (y > 0) ",\n        \"" else "\n        \"");
        const row = cells[@as(usize, y) * width ..][0..width];
        for (row) |v| try w.print("{x:0>2}", .{v});
        try w.writeByte('"');
    }
    try w.writeAll("\n      ]");
}

fn writeColor(w: *std.Io.Writer, c: Color) !void {
    if (c.a == 255) {
        try w.print("\"#{x:0>2}{x:0>2}{x:0>2}\"", .{ c.r, c.g, c.b });
    } else {
        try w.print("\"#{x:0>2}{x:0>2}{x:0>2}{x:0>2}\"", .{ c.r, c.g, c.b, c.a });
    }
}

/// A float with at most four decimals, and no trailing noise.
fn num(w: *std.Io.Writer, v: f32) !void {
    const safe: f32 = if (std.math.isFinite(v)) v else 0;
    const rounded = @round(@as(f64, safe) * 10000.0) / 10000.0;
    try w.print("{d}", .{rounded});
}

fn str(w: *std.Io.Writer, s: []const u8) !void {
    try std.json.Stringify.encodeJsonString(s, .{}, w);
}

// ---- reading --------------------------------------------------------------------------

/// Parse `.glow` JSON. Unknown keys are ignored and missing ones take their defaults, so a file
/// written by hand needs only what it changes.
pub fn load(gpa: Allocator, bytes: []const u8) LoadError!Document {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NotAGlowFile,
    };
    defer parsed.deinit();
    if (parsed.value != .object) return error.NotAGlowFile;
    const root = parsed.value.object;

    const version = getInt(root, "fizzyglow", 0);
    if (version <= 0) return error.NotAGlowFile;
    if (version > format_version) return error.UnsupportedVersion;

    const width: u32 = @intCast(std.math.clamp(getInt(root, "width", 16), 1, model.max_dim));
    const height: u32 = @intCast(std.math.clamp(getInt(root, "height", 16), 1, model.max_dim));
    var doc = Document.initEmpty(gpa, width, height);
    errdefer doc.deinit();

    doc.cell = @intCast(std.math.clamp(getInt(root, "cell", 16), 1, 128));
    doc.margin = @intCast(std.math.clamp(getInt(root, "margin", 2), 0, 16));
    if (getStr(root, "background")) |s| doc.background = Color.parse(s) catch doc.background;
    doc.exposure = getFloat(root, "exposure", doc.exposure);
    doc.bloom = getFloat(root, "bloom", doc.bloom);
    doc.scanlines = std.math.clamp(getFloat(root, "scanlines", 0), 0, 1);
    doc.loop = getEnum(model.Loop, root, "loop", .loop);

    if (getArray(root, "palette")) |items| {
        for (items) |item| {
            if (doc.palette.items.len >= model.max_palette) break;
            const c = if (item == .string) Color.parse(item.string) catch Color.transparent else Color.transparent;
            try doc.palette.append(gpa, c);
        }
    }
    if (doc.palette.items.len == 0) try doc.palette.appendSlice(gpa, &model.default_palette);

    if (getArray(root, "cycles")) |items| {
        for (items) |item| {
            if (item != .object) continue;
            const o = item.object;
            const last: i64 = @intCast(doc.palette.items.len - 1);
            const from = std.math.clamp(getInt(o, "from", 1), 0, last);
            const to = std.math.clamp(getInt(o, "to", from), from, last);
            try doc.cycles.append(gpa, .{
                .from = @intCast(from),
                .to = @intCast(to),
                .ms = @max(getFloat(o, "ms", 100), 1),
                .mode = getEnum(Cycle.Mode, o, "mode", .forward),
                .smooth = getBool(o, "smooth", true),
            });
        }
    }

    if (getArray(root, "shapes")) |items| {
        var points: std.ArrayList(Point) = .empty;
        defer points.deinit(gpa);
        for (items) |item| {
            if (item != .object) continue;
            const o = item.object;
            points.clearRetainingCapacity();
            if (getArray(o, "points")) |pts| {
                for (pts) |pt| {
                    if (pt != .array or pt.array.items.len < 2) continue;
                    try points.append(gpa, .{ .x = valueFloat(pt.array.items[0], 0), .y = valueFloat(pt.array.items[1], 0) });
                }
            }
            var kind = getEnum(Shape.Kind, o, "kind", if (points.items.len >= 3) .poly else .disc);
            if (kind == .poly and points.items.len < 3) kind = .disc;
            _ = try doc.addShape(getStr(o, "name") orelse "shape", kind, points.items, std.math.clamp(getFloat(o, "smooth", 0), 0, 1));
        }
    }
    if (doc.shapes.items.len == 0) try doc.addDefaultShapes();

    if (getArray(root, "splats")) |items| {
        for (items) |item| {
            if (item != .object or doc.splats.items.len >= model.max_splats) continue;
            const o = item.object;
            var splat: Splat = .{ .name = getStr(o, "name") orelse "splat" };
            const shape = std.math.clamp(getInt(o, "shape", 0), 0, @as(i64, @intCast(doc.shapes.items.len - 1)));
            splat.shape = @intCast(shape);
            inline for (splat_fields) |f| @field(splat, f) = getFloat(o, f, @field(splat, f));
            _ = try doc.addSplat(splat);
        }
    }
    if (doc.splats.items.len == 0) try doc.addDefaultSplats();

    if (getArray(root, "frames")) |items| {
        for (items) |item| {
            if (item != .object) continue;
            const o = item.object;
            var frame = try Frame.init(gpa, doc.cellCount());
            errdefer frame.deinit(gpa);
            frame.hold = @intCast(std.math.clamp(getInt(o, "hold", 0), 0, 600_000));
            frame.ms = @intCast(std.math.clamp(getInt(o, "ms", 120), 0, 600_000));
            frame.ease = parseEase(o.get("ease"));
            if (getArray(o, "color")) |rows| readRows(rows, frame.color, width, height);
            if (getArray(o, "splat")) |rows| readRows(rows, frame.splat, width, height);
            const splat_count = doc.splats.items.len;
            for (frame.splat) |*s| {
                if (s.* >= splat_count) s.* = 0;
            }
            const palette_count = doc.palette.items.len;
            for (frame.color) |*c| {
                if (c.* >= palette_count) c.* = 0;
            }
            try doc.frames.append(gpa, frame);
        }
    }
    if (doc.frames.items.len == 0) try doc.frames.append(gpa, try Frame.init(gpa, doc.cellCount()));

    return doc;
}

fn readRows(rows: []const std.json.Value, out: []u8, width: u32, height: u32) void {
    for (rows, 0..) |row, y| {
        if (y >= height) break;
        if (row != .string) continue;
        const text = row.string;
        var x: usize = 0;
        while (x < width and x * 2 + 1 < text.len) : (x += 1) {
            out[y * width + x] = std.fmt.parseInt(u8, text[x * 2 ..][0..2], 16) catch 0;
        }
    }
}

fn parseEase(value: ?std.json.Value) Ease {
    const v = value orelse return .{};
    switch (v) {
        .string => |s| {
            const kind = std.meta.stringToEnum(Ease.Kind, s) orelse return .{};
            return .{ .kind = if (kind == .bezier) .linear else kind };
        },
        .array => |a| {
            if (a.items.len != 4) return .{};
            var ease: Ease = .{ .kind = .bezier };
            for (a.items, 0..) |item, i| ease.p[i] = valueFloat(item, ease.p[i]);
            return ease;
        },
        else => return .{},
    }
}

fn valueFloat(v: std.json.Value, default: f32) f32 {
    const f: f32 = switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        else => return default,
    };
    return if (std.math.isFinite(f)) f else default;
}

fn getFloat(o: std.json.ObjectMap, key: []const u8, default: f32) f32 {
    return valueFloat(o.get(key) orelse return default, default);
}

fn getInt(o: std.json.ObjectMap, key: []const u8, default: i64) i64 {
    const v = o.get(key) orelse return default;
    return switch (v) {
        .integer => |i| i,
        .float => |f| if (std.math.isFinite(f) and @abs(f) < 1e15) @intFromFloat(@round(f)) else default,
        else => default,
    };
}

fn getBool(o: std.json.ObjectMap, key: []const u8, default: bool) bool {
    const v = o.get(key) orelse return default;
    return if (v == .bool) v.bool else default;
}

fn getStr(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn getArray(o: std.json.ObjectMap, key: []const u8) ?[]const std.json.Value {
    const v = o.get(key) orelse return null;
    return if (v == .array) v.array.items else null;
}

fn getEnum(comptime E: type, o: std.json.ObjectMap, key: []const u8, default: E) E {
    return std.meta.stringToEnum(E, getStr(o, key) orelse return default) orelse default;
}

test "round trip" {
    const gpa = std.testing.allocator;
    var doc = try Document.init(gpa, 5, 3);
    defer doc.deinit();
    doc.frames.items[0].color[7] = 3;
    doc.frames.items[0].splat[7] = 2;
    doc.frames.items[0].ease = .{ .kind = .bezier, .p = .{ 0.1, 0.2, 0.3, 1.4 } };
    try doc.cycles.append(gpa, .{ .from = 2, .to = 5, .ms = 80, .mode = .pingpong, .smooth = false });
    _ = try doc.insertFrame(0, true);
    doc.frames.items[1].ease = .{ .kind = .inout };

    const bytes = try save(&doc, gpa);
    defer gpa.free(bytes);
    var back = try load(gpa, bytes);
    defer back.deinit();

    try std.testing.expectEqual(doc.width, back.width);
    try std.testing.expectEqual(doc.palette.items.len, back.palette.items.len);
    try std.testing.expectEqual(doc.shapes.items.len, back.shapes.items.len);
    try std.testing.expectEqual(doc.splats.items.len, back.splats.items.len);
    try std.testing.expectEqual(@as(usize, 2), back.frames.items.len);
    try std.testing.expectEqual(@as(u8, 3), back.frames.items[0].color[7]);
    try std.testing.expectEqual(@as(u8, 2), back.frames.items[0].splat[7]);
    try std.testing.expectEqual(Ease.Kind.bezier, back.frames.items[0].ease.kind);
    try std.testing.expectApproxEqAbs(@as(f32, 1.4), back.frames.items[0].ease.p[3], 1e-4);
    try std.testing.expectEqual(Ease.Kind.inout, back.frames.items[1].ease.kind);
    try std.testing.expectEqual(Cycle.Mode.pingpong, back.cycles.items[0].mode);
    try std.testing.expectEqual(false, back.cycles.items[0].smooth);
    try std.testing.expectApproxEqAbs(doc.shapes.items[2].radii[10], back.shapes.items[2].radii[10], 1e-3);

    const again = try save(&back, gpa);
    defer gpa.free(again);
    try std.testing.expectEqualStrings(bytes, again);
}
