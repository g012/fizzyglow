//! The editor's interface, drawn each frame from an `Editor`: the canvas on the left, the
//! inspector (tools, palette, splats, shapes, document) on the right, the timeline underneath.
const std = @import("std");
const builtin = @import("builtin");
const dvui = @import("dvui");
const core = @import("core");
const sdk = @import("fizzy_sdk");
const glow = @import("glow");
const Doc = @import("Doc.zig");
const Editor = @import("Editor.zig");

const is_wasm = builtin.target.cpu.arch == .wasm32;
const Physical = dvui.Rect.Physical;
const PPoint = dvui.Point.Physical;

pub fn draw(doc: *Doc) !void {
    const ed = doc.ed;
    ed.clampSelection();
    runPending(doc);
    if (ed.tick(dvui.frameTimeNS())) dvui.refresh(null, @src(), null);

    var root = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both });
    defer root.deinit();
    {
        var top = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
        defer top.deinit();
        drawCanvas(ed);
        drawInspector(doc);
    }
    drawTimeline(ed);
}

fn now() i128 {
    return dvui.frameTimeNS();
}

fn toColor(c: glow.Color) dvui.Color {
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a };
}

fn fromColor(c: dvui.Color) glow.Color {
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = 255 };
}

// ---- canvas -----------------------------------------------------------------------------

fn drawCanvas(ed: *Editor) void {
    var box = dvui.box(@src(), .{}, .{
        .expand = .both,
        .background = true,
        .color_fill = .{ .color = toColor(ed.doc.background) },
        .min_size_content = .{ .w = 120, .h = 120 },
        .name = "GlowCanvas",
    });
    defer box.deinit();
    const wd = box.data();
    const view = wd.contentRectScale().r;
    if (view.w < 8 or view.h < 8) return;

    const d = &ed.doc;
    const margin: f32 = @floatFromInt(d.margin);
    const cells_w: f32 = @floatFromInt(d.width + 2 * d.margin);
    const cells_h: f32 = @floatFromInt(d.height + 2 * d.margin);
    if (ed.fit) {
        ed.zoom = @max(2, @floor(@min(view.w / cells_w, view.h / cells_h) * 0.94));
        ed.pan_x = 0;
        ed.pan_y = 0;
    }
    const cell_px = ed.zoom;
    const img: Physical = .{
        .x = @round(view.x + (view.w - cells_w * cell_px) / 2 + ed.pan_x),
        .y = @round(view.y + (view.h - cells_h * cell_px) / 2 + ed.pan_y),
        .w = cells_w * cell_px,
        .h = cells_h * cell_px,
    };

    const prev_clip = dvui.clip(view);
    defer dvui.clipSet(prev_clip);

    drawSprite(ed, img, cell_px);

    // Grid over the sprite's own cells (the margin is glow room, not drawing room).
    const sprite: Physical = .{
        .x = img.x + margin * cell_px,
        .y = img.y + margin * cell_px,
        .w = @as(f32, @floatFromInt(d.width)) * cell_px,
        .h = @as(f32, @floatFromInt(d.height)) * cell_px,
    };
    if (ed.show_grid and cell_px >= 7) {
        const line: dvui.Color = .{ .r = 255, .g = 255, .b = 255, .a = 16 };
        var x: u32 = 1;
        while (x < d.width) : (x += 1) {
            const px = sprite.x + @as(f32, @floatFromInt(x)) * cell_px;
            dvui.Path.stroke(.{ .points = &.{ .{ .x = px, .y = sprite.y }, .{ .x = px, .y = sprite.y + sprite.h } } }, .{ .thickness = 1, .color = .{ .color = line } });
        }
        var y: u32 = 1;
        while (y < d.height) : (y += 1) {
            const py = sprite.y + @as(f32, @floatFromInt(y)) * cell_px;
            dvui.Path.stroke(.{ .points = &.{ .{ .x = sprite.x, .y = py }, .{ .x = sprite.x + sprite.w, .y = py } } }, .{ .thickness = 1, .color = .{ .color = line } });
        }
    }
    sprite.stroke(.{}, .{ .thickness = 1, .color = .{ .color = .{ .r = 255, .g = 255, .b = 255, .a = 46 } } });
    if (ed.hover) |hc| {
        const r: Physical = .{
            .x = sprite.x + @as(f32, @floatFromInt(hc.x)) * cell_px,
            .y = sprite.y + @as(f32, @floatFromInt(hc.y)) * cell_px,
            .w = cell_px,
            .h = cell_px,
        };
        r.stroke(.{}, .{ .thickness = 1.5, .color = .{ .color = .{ .r = 255, .g = 255, .b = 255, .a = 150 } } });
    }

    canvasEvents(ed, wd, sprite, cell_px);
}

fn drawSprite(ed: *Editor, img: Physical, cell_px: f32) void {
    const scale = ed.scaleFor(cell_px);
    const changed = ed.render(scale) catch return;
    if (ed.pixels.len == 0) return;
    const pma: []const dvui.Color.PMA = @ptrCast(std.mem.bytesAsSlice(dvui.Color.PMA, ed.pixels));
    if (ed.texture) |*tex| {
        if (tex.width != ed.pixels_w or tex.height != ed.pixels_h) {
            dvui.textureDestroyLater(tex.*);
            ed.texture = null;
        } else if (changed) {
            dvui.textureUpdate(tex, pma) catch {};
        }
    }
    if (ed.texture == null) {
        ed.texture = dvui.textureCreate(pma, .{ .width = ed.pixels_w, .height = ed.pixels_h, .interpolation = .linear }) catch return;
    }
    dvui.renderTexture(ed.texture.?, .{ .r = img, .s = 1 }, .{}) catch {};
}

fn cellAt(ed: *const Editor, sprite: Physical, cell_px: f32, p: PPoint) ?Editor.Cell {
    const fx = (p.x - sprite.x) / cell_px;
    const fy = (p.y - sprite.y) / cell_px;
    if (fx < 0 or fy < 0) return null;
    const x: u32 = @intFromFloat(@floor(fx));
    const y: u32 = @intFromFloat(@floor(fy));
    if (x >= ed.doc.width or y >= ed.doc.height) return null;
    return .{ .x = x, .y = y };
}

fn strokeTo(ed: *Editor, cell: ?Editor.Cell) void {
    const c = cell orelse {
        ed.last_cell = null;
        return;
    };
    const erase = ed.stroke == .erase;
    const changed = if (ed.last_cell) |from| ed.dabLine(from, c, erase) else ed.dab(c, erase);
    ed.last_cell = c;
    if (changed) ed.touched();
}

fn canvasEvents(ed: *Editor, wd: *dvui.WidgetData, sprite: Physical, cell_px: f32) void {
    var saw_position = false;
    for (dvui.events()) |*e| {
        if (!dvui.eventMatchSimple(e, wd)) continue;
        switch (e.evt) {
            .mouse => |me| switch (me.action) {
                .focus => {
                    e.handle(@src(), wd);
                    dvui.focusWidget(wd.id, null, e.num);
                },
                .press => {
                    const cell = cellAt(ed, sprite, cell_px, me.p);
                    if (me.button == .middle or (me.button.pointer() and me.mod.shift())) {
                        e.handle(@src(), wd);
                        dvui.captureMouse(wd, e.num);
                        ed.stroke = .pan;
                    } else if (me.button.pointer() or me.button == .right) {
                        e.handle(@src(), wd);
                        ed.scrubbing = false;
                        const right = me.button == .right;
                        if (!right and (ed.tool == .pick or me.mod.alt())) {
                            if (cell) |c| ed.pick(c);
                        } else if (!right and ed.tool == .fill) {
                            if (cell) |c| {
                                ed.checkpoint();
                                if (ed.flood(c)) ed.touched() else ed.dropCheckpoint();
                            }
                        } else {
                            dvui.captureMouse(wd, e.num);
                            ed.checkpoint();
                            ed.stroke_seq = ed.edit_seq;
                            ed.stroke = if (right or ed.tool == .eraser) .erase else .paint;
                            ed.last_cell = null;
                            strokeTo(ed, cell);
                        }
                    }
                },
                .release => {
                    if (dvui.captured(wd.id)) {
                        e.handle(@src(), wd);
                        dvui.captureMouse(null, e.num);
                    }
                    if ((ed.stroke == .paint or ed.stroke == .erase) and ed.edit_seq == ed.stroke_seq) ed.dropCheckpoint();
                    ed.stroke = .none;
                    ed.last_cell = null;
                },
                .motion => |delta| {
                    if (!dvui.captured(wd.id)) continue;
                    e.handle(@src(), wd);
                    switch (ed.stroke) {
                        .pan => {
                            ed.fit = false;
                            ed.pan_x += delta.x;
                            ed.pan_y += delta.y;
                        },
                        .paint, .erase => strokeTo(ed, cellAt(ed, sprite, cell_px, me.p)),
                        .none => {},
                    }
                    dvui.refresh(null, @src(), wd.id);
                },
                .wheel_y => |dy| {
                    e.handle(@src(), wd);
                    const factor = @exp(std.math.clamp(dy, -60, 60) * 0.006);
                    const new_zoom = std.math.clamp(ed.zoom * factor, 2, 96);
                    // Keep the point under the cursor where it is.
                    const view = wd.contentRectScale().r;
                    const cx = view.x + view.w / 2 + ed.pan_x;
                    const cy = view.y + view.h / 2 + ed.pan_y;
                    const k = new_zoom / ed.zoom;
                    ed.pan_x += (me.p.x - cx) * (1 - k);
                    ed.pan_y += (me.p.y - cy) * (1 - k);
                    ed.zoom = new_zoom;
                    ed.fit = false;
                    dvui.refresh(null, @src(), wd.id);
                },
                .position => {
                    saw_position = true;
                    ed.hover = cellAt(ed, sprite, cell_px, me.p);
                    dvui.cursorSet(.crosshair);
                },
                else => {},
            },
            .key => |ke| {
                if (ke.action != .down or ke.mod.control() or ke.mod.command()) continue;
                var used = true;
                switch (ke.code) {
                    .b, .p => ed.tool = .pencil,
                    .e => ed.tool = .eraser,
                    .g, .f => ed.tool = .fill,
                    .i => ed.tool = .pick,
                    .space => {
                        ed.playing = !ed.playing;
                        ed.scrubbing = false;
                    },
                    .comma, .left => selectFrame(ed, if (ed.frame == 0) ed.doc.frames.items.len - 1 else ed.frame - 1),
                    .period, .right => selectFrame(ed, (ed.frame + 1) % ed.doc.frames.items.len),
                    else => used = false,
                }
                if (used) {
                    e.handle(@src(), wd);
                    dvui.refresh(null, @src(), wd.id);
                }
            },
            else => {},
        }
    }
    if (!saw_position and !dvui.captured(wd.id)) ed.hover = null;
}

fn selectFrame(ed: *Editor, frame: usize) void {
    ed.frame = frame;
    ed.playing = false;
    ed.scrubbing = false;
    ed.time_ms = ed.doc.frameStart(frame);
}

// ---- inspector --------------------------------------------------------------------------

/// A slider that edits `value` in place and records one undo step per drag.
fn slide(ed: *Editor, src: std.builtin.SourceLocation, comptime fmt: []const u8, value: *f32, min: f32, max: f32, interval: f32, tag: usize) bool {
    var v = value.*;
    if (!dvui.sliderEntry(src, fmt, .{ .value = &v, .min = min, .max = max, .interval = interval }, .{ .expand = .horizontal, .id_extra = tag })) return false;
    if (v == value.*) return false;
    var h = std.hash.Wyhash.init(tag);
    h.update(src.file);
    h.update(std.mem.asBytes(&src.line));
    ed.checkpointFor(h.final() | 1, now());
    value.* = v;
    ed.touched();
    return true;
}

/// `slide` for an integer.
fn slideInt(ed: *Editor, src: std.builtin.SourceLocation, comptime fmt: []const u8, value: anytype, min: f32, max: f32, tag: usize) bool {
    var v: f32 = @floatFromInt(value.*);
    const before = v;
    if (!dvui.sliderEntry(src, fmt, .{ .value = &v, .min = min, .max = max, .interval = 1 }, .{ .expand = .horizontal, .id_extra = tag })) return false;
    v = @round(std.math.clamp(v, min, max));
    if (v == before) return false;
    var h = std.hash.Wyhash.init(tag);
    h.update(src.file);
    h.update(std.mem.asBytes(&src.line));
    ed.checkpointFor(h.final() | 1, now());
    value.* = @intFromFloat(v);
    ed.touched();
    return true;
}

fn section(src: std.builtin.SourceLocation, title: []const u8, open: bool) bool {
    return dvui.expander(src, title, .{ .default_expanded = open }, .{ .expand = .horizontal });
}

fn toggleButton(src: std.builtin.SourceLocation, label: []const u8, active: bool, id_extra: usize) bool {
    return dvui.button(src, label, .{}, .{ .id_extra = id_extra, .style = if (active) .highlight else .control });
}

fn drawInspector(doc: *Doc) void {
    const ed = doc.ed;
    var scroll = dvui.scrollArea(@src(), .{}, .{
        .expand = .vertical,
        .min_size_content = .{ .w = 290 },
        // A scroll area asks for its whole content unless capped: without the height cap the
        // inspector would push the timeline out of the view.
        .max_size_content = .size(.{ .w = 290, .h = 120 }),
        .background = true,
    });
    defer scroll.deinit();

    drawTools(ed);
    if (section(@src(), "Palette", true)) drawPalette(ed);
    if (section(@src(), "Palette cycles", false)) drawCycles(ed);
    if (section(@src(), "Splats", true)) drawSplats(ed);
    if (section(@src(), "Shape", false)) drawShape(ed);
    if (section(@src(), "Document", false)) drawDocumentSettings(doc);
}

fn drawTools(ed: *Editor) void {
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        const tools = [_]struct { tool: Editor.Tool, label: []const u8 }{
            .{ .tool = .pencil, .label = "Pencil" },
            .{ .tool = .eraser, .label = "Eraser" },
            .{ .tool = .fill, .label = "Fill" },
            .{ .tool = .pick, .label = "Pick" },
        };
        for (tools, 0..) |t, i| {
            if (toggleButton(@src(), t.label, ed.tool == t.tool, i)) ed.tool = t.tool;
        }
    }
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        dvui.labelNoFmt(@src(), "Paints", .{}, .{ .gravity_y = 0.5 });
        _ = dvui.checkbox(@src(), &ed.paint_color, "colour", .{});
        _ = dvui.checkbox(@src(), &ed.paint_splat, "splat", .{});
    }
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        _ = dvui.checkbox(@src(), &ed.show_grid, "grid", .{});
        _ = dvui.checkbox(@src(), &ed.animate_palette, "cycles", .{});
        if (dvui.button(@src(), "Fit", .{}, .{})) ed.fit = true;
    }
}

fn drawPalette(ed: *Editor) void {
    const d = &ed.doc;
    {
        var flex = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal });
        defer flex.deinit();
        for (d.palette.items, 0..) |c, i| {
            const selected = ed.color == i;
            const fill: dvui.Color = if (i == 0) .{ .r = 40, .g = 40, .b = 46, .a = 255 } else toColor(c);
            const edge: dvui.Color = if (selected) .{ .r = 255, .g = 255, .b = 255, .a = 255 } else .{ .r = 0, .g = 0, .b = 0, .a = 120 };
            if (dvui.button(@src(), if (i == 0) "×" else "", .{}, .{
                .id_extra = i,
                .min_size_content = .{ .w = 18, .h = 18 },
                .padding = dvui.Rect.all(0),
                .margin = dvui.Rect.all(1),
                .border = dvui.Rect.all(if (selected) 2 else 1),
                .corners = .all(3),
                .color_fill = .{ .color = fill },
                .color_fill_hover = .{ .color = fill },
                .color_fill_press = .{ .color = fill },
                .color_border = .{ .color = edge },
            })) {
                ed.color = @intCast(i);
                ed.hsv_for = null;
            }
        }
    }
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        if (dvui.button(@src(), "Add", .{}, .{}) and d.palette.items.len < glow.model.max_palette) {
            ed.checkpoint();
            const base = if (ed.color != 0) d.palette.items[ed.color] else glow.Color.rgb(255, 255, 255);
            d.palette.append(d.gpa, base) catch {};
            ed.color = @intCast(d.palette.items.len - 1);
            ed.hsv_for = null;
            ed.touched();
        }
        if (dvui.button(@src(), "Remove", .{}, .{}) and ed.color != 0) {
            ed.checkpoint();
            ed.deleteColor(ed.color);
            ed.touched();
        }
        dvui.label(@src(), "#{d}", .{ed.color}, .{ .gravity_y = 0.5 });
    }
    if (ed.color == 0 or ed.color >= d.palette.items.len) {
        dvui.labelNoFmt(@src(), "Index 0 is the empty cell.", .{}, .{});
        return;
    }
    const entry = &d.palette.items[ed.color];
    if (ed.hsv_for != ed.color) {
        ed.hsv = dvui.Color.HSV.fromColor(toColor(entry.*));
        ed.hsv_for = ed.color;
    }
    var hsv = ed.hsv;
    if (dvui.colorPicker(@src(), .{ .hsv = &hsv, .alpha = false, .dir = .vertical }, .{ .expand = .horizontal })) {
        const next = fromColor(hsv.toColor());
        ed.hsv = hsv;
        if (!next.eql(entry.*)) {
            ed.checkpointFor(0x9a1e77e | @as(u64, ed.color) << 32, now());
            entry.* = next;
            ed.touched();
        }
    }
}

fn drawCycles(ed: *Editor) void {
    const d = &ed.doc;
    if (d.palette.items.len < 2) {
        dvui.labelNoFmt(@src(), "Add a colour first.", .{}, .{});
        return;
    }
    const last: f32 = @floatFromInt(d.palette.items.len - 1);
    var remove: ?usize = null;
    for (d.cycles.items, 0..) |*c, i| {
        var card = dvui.box(@src(), .{}, .{ .expand = .horizontal, .id_extra = i, .border = dvui.Rect.all(1), .padding = dvui.Rect.all(4), .margin = dvui.Rect.all(2), .corners = .all(4) });
        defer card.deinit();
        _ = slideInt(ed, @src(), "from #{d:0.0}", &c.from, 1, last, i);
        _ = slideInt(ed, @src(), "to #{d:0.0}", &c.to, 1, last, i);
        if (c.to < c.from) c.to = c.from;
        _ = slide(ed, @src(), "step {d:0.0} ms", &c.ms, 10, 2000, 5, i);
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        var mode = c.mode;
        if (dvui.dropdownEnum(@src(), glow.Cycle.Mode, .{ .choice = &mode }, .{}, .{ .id_extra = i }) and mode != c.mode) {
            ed.checkpoint();
            c.mode = mode;
            ed.touched();
        }
        var smooth = c.smooth;
        if (dvui.checkbox(@src(), &smooth, "smooth", .{ .id_extra = i })) {
            ed.checkpoint();
            c.smooth = smooth;
            ed.touched();
        }
        if (dvui.button(@src(), "Remove", .{}, .{ .id_extra = i })) remove = i;
    }
    if (remove) |i| {
        ed.checkpoint();
        _ = d.cycles.orderedRemove(i);
        ed.touched();
    }
    if (dvui.button(@src(), "Add a cycle from the selected colour", .{}, .{ .expand = .horizontal })) {
        const from: u8 = @max(ed.color, 1);
        const to: u8 = @intCast(@min(@as(usize, from) + 3, d.palette.items.len - 1));
        ed.checkpoint();
        d.cycles.append(d.gpa, .{ .from = from, .to = to, .ms = 120, .mode = .forward, .smooth = true }) catch {};
        ed.touched();
    }
    dvui.labelNoFmt(@src(), "A cycle rotates the colours of a run of\npalette entries. Pingpong makes its first\nentry pulse through the run.", .{}, .{});
}

fn drawSplats(ed: *Editor) void {
    const d = &ed.doc;
    {
        var flex = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal });
        defer flex.deinit();
        for (d.splats.items, 0..) |s, i| {
            if (toggleButton(@src(), if (s.name.len > 0) s.name else "splat", ed.splat == i, i)) ed.splat = @intCast(i);
        }
    }
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        if (dvui.button(@src(), "Duplicate", .{}, .{}) and d.splats.items.len < glow.model.max_splats) {
            ed.checkpoint();
            var copy = d.splats.items[ed.splat];
            var buf: [48]u8 = undefined;
            copy.name = std.fmt.bufPrint(&buf, "{s} copy", .{copy.name[0..@min(copy.name.len, 40)]}) catch copy.name;
            if (d.addSplat(copy)) |idx| {
                ed.splat = @intCast(idx);
            } else |_| {}
            ed.touched();
        }
        if (dvui.button(@src(), "Remove", .{}, .{}) and d.splats.items.len > 1) {
            ed.checkpoint();
            ed.deleteSplat(ed.splat);
            ed.touched();
        }
    }
    const s = &d.splats.items[ed.splat];
    const tag: usize = ed.splat;
    {
        var te = dvui.textEntry(@src(), .{ .text = .{ .internal = .{ .limit = 40 } }, .text_initial = s.name, .placeholder = "name" }, .{ .expand = .horizontal, .id_extra = tag });
        defer te.deinit();
        if (te.text_changed) {
            const text = te.getText();
            if (!std.mem.eql(u8, text, s.name)) {
                ed.checkpointFor(0x5e7a3e | @as(u64, tag) << 32, now());
                s.setName(d.gpa, text) catch {};
                ed.touched();
            }
        }
    }
    {
        var names: [256][]const u8 = undefined;
        const count = @min(d.shapes.items.len, names.len);
        for (d.shapes.items[0..count], 0..) |shape, i| names[i] = shape.name;
        var choice: usize = @min(s.shape, count - 1);
        if (dvui.dropdown(@src(), names[0..count], .{ .choice = &choice }, .{}, .{ .expand = .horizontal, .id_extra = tag }) and choice != s.shape) {
            ed.checkpoint();
            s.shape = @intCast(choice);
            ed.touched();
        }
    }
    _ = slide(ed, @src(), "size {d:0.2} cells", &s.size, 0.05, 4, 0.01, tag);
    _ = slide(ed, @src(), "stretch {d:0.2}", &s.stretch, 0.1, 5, 0.01, tag);
    _ = slide(ed, @src(), "rotation {d:0.0}°", &s.rotation, -180, 180, 1, tag);
    _ = slide(ed, @src(), "core {d:0.2}", &s.core, 0, 1, 0.01, tag);
    _ = slide(ed, @src(), "falloff {d:0.2}", &s.power, 0.2, 6, 0.01, tag);
    _ = slide(ed, @src(), "hole {d:0.2}", &s.hole, 0, 0.95, 0.01, tag);
    _ = slide(ed, @src(), "glow {d:0.2}", &s.glow, 0, 4, 0.01, tag);
    _ = slide(ed, @src(), "body {d:0.2}", &s.body, 0, 1, 0.01, tag);
    _ = slide(ed, @src(), "weight {d:0.1}", &s.weight, 0.1, 20, 0.1, tag);
    _ = slide(ed, @src(), "offset x {d:0.2}", &s.dx, -1, 1, 0.01, tag);
    _ = slide(ed, @src(), "offset y {d:0.2}", &s.dy, -1, 1, 0.01, tag);
}

fn drawShape(ed: *Editor) void {
    const d = &ed.doc;
    const splat = &d.splats.items[ed.splat];
    const at: usize = @min(splat.shape, d.shapes.items.len - 1);
    const shape = &d.shapes.items[at];
    dvui.label(@src(), "{s} (shape {d})", .{ shape.name, at }, .{});
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        if (dvui.button(@src(), "Duplicate", .{}, .{})) {
            ed.checkpoint();
            var pts: [glow.model.radii_n]glow.Point = undefined;
            const src_pts: []const glow.Point = if (shape.kind == .poly) shape.points else discPolygon(&pts, 12);
            var buf: [48]u8 = undefined;
            const name = std.fmt.bufPrint(&buf, "{s} copy", .{shape.name[0..@min(shape.name.len, 40)]}) catch "shape";
            if (d.addShape(name, .poly, src_pts, shape.smooth)) |idx| {
                d.splats.items[ed.splat].shape = @intCast(idx);
            } else |_| {}
            ed.touched();
            return;
        }
        if (dvui.button(@src(), "Remove", .{}, .{}) and d.shapes.items.len > 1) {
            ed.checkpoint();
            ed.deleteShape(at);
            ed.touched();
            return;
        }
    }
    {
        var smooth = shape.smooth;
        if (dvui.sliderEntry(@src(), "rounding {d:0.2}", .{ .value = &smooth, .min = 0, .max = 1, .interval = 0.01 }, .{ .expand = .horizontal, .id_extra = at }) and smooth != shape.smooth) {
            ed.checkpointFor(0x5300 | @as(u64, at) << 32, now());
            shape.smooth = smooth;
            shape.rebuild();
            ed.touched();
        }
    }
    drawShapeEditor(ed, at);
    dvui.labelNoFmt(@src(), "Drag a point. Click the outline to add\none, right-click a point to remove it.\nThe line is what a splat draws: one\ncrossing per ray from the centre.", .{}, .{});
}

fn discPolygon(buf: []glow.Point, sides: usize) []const glow.Point {
    for (0..sides) |i| {
        const a = @as(f32, @floatFromInt(i)) * 2.0 * std.math.pi / @as(f32, @floatFromInt(sides));
        buf[i] = .{ .x = @cos(a), .y = @sin(a) };
    }
    return buf[0..sides];
}

/// The vector editor for one shape: the outline as rendered, and the polygon's vertices as handles.
fn drawShapeEditor(ed: *Editor, at: usize) void {
    const d = &ed.doc;
    const shape = &d.shapes.items[at];
    var box = dvui.box(@src(), .{}, .{
        .min_size_content = .{ .w = 200, .h = 200 },
        .gravity_x = 0.5,
        .background = true,
        .color_fill = .{ .color = .{ .r = 12, .g = 13, .b = 20, .a = 255 } },
        .border = dvui.Rect.all(1),
        .corners = .all(4),
        .id_extra = at,
    });
    defer box.deinit();
    const wd = box.data();
    const r = wd.contentRectScale().r;
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    const unit = @min(r.w, r.h) / 3.2; // physical pixels per shape unit

    const prev_clip = dvui.clip(r);
    defer dvui.clipSet(prev_clip);

    const guide: dvui.Color = .{ .r = 255, .g = 255, .b = 255, .a = 28 };
    dvui.Path.stroke(.{ .points = &.{ .{ .x = r.x, .y = cy }, .{ .x = r.x + r.w, .y = cy } } }, .{ .thickness = 1, .color = .{ .color = guide } });
    dvui.Path.stroke(.{ .points = &.{ .{ .x = cx, .y = r.y }, .{ .x = cx, .y = r.y + r.h } } }, .{ .thickness = 1, .color = .{ .color = guide } });
    var ring: [48]PPoint = undefined;
    for (&ring, 0..) |*p, i| {
        const a = @as(f32, @floatFromInt(i)) * 2.0 * std.math.pi / 48.0;
        p.* = .{ .x = cx + @cos(a) * unit, .y = cy + @sin(a) * unit };
    }
    dvui.Path.stroke(.{ .points = &ring }, .{ .thickness = 1, .color = .{ .color = guide }, .closed = true });

    var outline: [glow.model.radii_n]PPoint = undefined;
    for (&outline, 0..) |*p, i| {
        const a = glow.Shape.angleOf(i);
        p.* = .{ .x = cx + @cos(a) * shape.radii[i] * unit, .y = cy + @sin(a) * shape.radii[i] * unit };
    }
    dvui.Path.stroke(.{ .points = &outline }, .{ .thickness = 2, .color = .{ .color = .{ .r = 90, .g = 230, .b = 255, .a = 255 } }, .closed = true });

    const handle_r: f32 = 5;
    if (shape.kind == .poly) {
        for (shape.points, 0..) |p, i| {
            const hot = ed.drag_handle == i;
            const hr: Physical = .{ .x = cx + p.x * unit - handle_r, .y = cy + p.y * unit - handle_r, .w = handle_r * 2, .h = handle_r * 2 };
            hr.fill(.all(handle_r), .{ .color = .{ .color = if (hot) .{ .r = 255, .g = 220, .b = 90, .a = 255 } else .{ .r = 255, .g = 255, .b = 255, .a = 230 } } });
        }
    } else {
        return;
    }

    for (dvui.events()) |*e| {
        if (!dvui.eventMatchSimple(e, wd)) continue;
        if (e.evt != .mouse) continue;
        const me = e.evt.mouse;
        const ux = (me.p.x - cx) / unit;
        const uy = (me.p.y - cy) / unit;
        switch (me.action) {
            .press => {
                if (!me.button.pointer() and me.button != .right) continue;
                e.handle(@src(), wd);
                var nearest: ?usize = null;
                var best: f32 = (handle_r * 2.2 / unit) * (handle_r * 2.2 / unit);
                for (shape.points, 0..) |p, i| {
                    const dist = (p.x - ux) * (p.x - ux) + (p.y - uy) * (p.y - uy);
                    if (dist < best) {
                        best = dist;
                        nearest = i;
                    }
                }
                if (me.button == .right) {
                    const i = nearest orelse continue;
                    if (shape.points.len <= 3) continue;
                    ed.checkpoint();
                    var pts: std.ArrayList(glow.Point) = .empty;
                    defer pts.deinit(d.gpa);
                    pts.appendSlice(d.gpa, shape.points) catch continue;
                    _ = pts.orderedRemove(i);
                    shape.setPoints(d.gpa, pts.items) catch {};
                    ed.touched();
                    continue;
                }
                if (nearest) |i| {
                    ed.checkpoint();
                    ed.drag_handle = i;
                    dvui.captureMouse(wd, e.num);
                } else if (shape.points.len < 64) {
                    // Insert on the nearest edge, where the click is.
                    var edge: usize = 0;
                    var edge_best: f32 = std.math.floatMax(f32);
                    for (shape.points, 0..) |p, i| {
                        const q = shape.points[(i + 1) % shape.points.len];
                        const dist = segmentDistance(ux, uy, p, q);
                        if (dist < edge_best) {
                            edge_best = dist;
                            edge = i;
                        }
                    }
                    if (edge_best > 0.35) continue;
                    ed.checkpoint();
                    var pts: std.ArrayList(glow.Point) = .empty;
                    defer pts.deinit(d.gpa);
                    pts.appendSlice(d.gpa, shape.points) catch continue;
                    pts.insert(d.gpa, edge + 1, .{ .x = ux, .y = uy }) catch continue;
                    shape.setPoints(d.gpa, pts.items) catch {};
                    ed.drag_handle = edge + 1;
                    dvui.captureMouse(wd, e.num);
                    ed.touched();
                }
            },
            .motion => {
                const i = ed.drag_handle orelse continue;
                if (!dvui.captured(wd.id) or i >= shape.points.len) continue;
                e.handle(@src(), wd);
                // The points are stored immutably; replace the slice with a moved copy.
                var pts: std.ArrayList(glow.Point) = .empty;
                defer pts.deinit(d.gpa);
                pts.appendSlice(d.gpa, shape.points) catch continue;
                pts.items[i] = .{ .x = std.math.clamp(ux, -1.5, 1.5), .y = std.math.clamp(uy, -1.5, 1.5) };
                shape.setPoints(d.gpa, pts.items) catch {};
                ed.touched();
                dvui.refresh(null, @src(), wd.id);
            },
            .release => {
                if (dvui.captured(wd.id)) {
                    e.handle(@src(), wd);
                    dvui.captureMouse(null, e.num);
                }
                ed.drag_handle = null;
            },
            .position => dvui.cursorSet(.crosshair),
            else => {},
        }
    }
}

fn segmentDistance(x: f32, y: f32, a: glow.Point, b: glow.Point) f32 {
    const ex = b.x - a.x;
    const ey = b.y - a.y;
    const len2 = ex * ex + ey * ey;
    const t = if (len2 > 0) std.math.clamp(((x - a.x) * ex + (y - a.y) * ey) / len2, 0, 1) else 0;
    const px = a.x + ex * t - x;
    const py = a.y + ey * t - y;
    return @sqrt(px * px + py * py);
}

fn drawDocumentSettings(doc: *Doc) void {
    const ed = doc.ed;
    const d = &ed.doc;
    {
        var w: f32 = @floatFromInt(d.width);
        var h: f32 = @floatFromInt(d.height);
        const cw = dvui.sliderEntry(@src(), "width {d:0.0}", .{ .value = &w, .min = 1, .max = 128, .interval = 1 }, .{ .expand = .horizontal });
        const ch = dvui.sliderEntry(@src(), "height {d:0.0}", .{ .value = &h, .min = 1, .max = 128, .interval = 1 }, .{ .expand = .horizontal });
        const nw: u32 = @intFromFloat(@round(std.math.clamp(w, 1, glow.model.max_dim)));
        const nh: u32 = @intFromFloat(@round(std.math.clamp(h, 1, glow.model.max_dim)));
        if ((cw or ch) and (nw != d.width or nh != d.height)) {
            ed.checkpointFor(0x51de, now());
            d.resize(nw, nh, 0, 0) catch {};
            ed.touched();
        }
    }
    _ = slideInt(ed, @src(), "margin {d:0.0} cells", &d.margin, 0, 8, 0);
    _ = slideInt(ed, @src(), "export scale {d:0.0} px/cell", &d.cell, 1, 64, 0);
    _ = slide(ed, @src(), "exposure {d:0.2}", &d.exposure, 0, 4, 0.01, 0);
    _ = slide(ed, @src(), "bloom {d:0.2}", &d.bloom, 0, 2, 0.01, 0);
    _ = slide(ed, @src(), "scanlines {d:0.2}", &d.scanlines, 0, 1, 0.01, 0);
    dvui.labelNoFmt(@src(), "Background", .{}, .{});
    inline for (.{ "r", "g", "b" }, 0..) |name, i| {
        const channel: *u8 = &@field(d.background, name);
        _ = slideInt(ed, @src(), name ++ " {d:0.0}", channel, 0, 255, i);
    }
    if (comptime !is_wasm) {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        if (dvui.button(@src(), "Import image...", .{}, .{})) {
            pending = .{ .kind = .import, .doc_id = doc.id };
            sdk.host().showOpenFileDialog(dialogPicked, &.{.{ .name = "Images", .pattern = "png;jpg;jpeg;bmp;gif;tga" }}, "", null);
        }
        if (dvui.button(@src(), "Export PNG...", .{}, .{})) {
            pending = .{ .kind = .export_png, .doc_id = doc.id };
            sdk.host().showSaveDialog(dialogPicked, &.{.{ .name = "PNG", .pattern = "png" }}, "sprite.png", null);
        }
    }
}

// ---- import / export, through fizzy's file dialogs ----------------------------------------

const Pending = struct {
    kind: enum { none, import, export_png } = .none,
    doc_id: u64 = 0,
    path: ?[]u8 = null,
};
var pending: Pending = .{};

fn dialogPicked(paths: ?[][:0]const u8) void {
    const list = paths orelse {
        pending = .{};
        return;
    };
    if (list.len == 0) {
        pending = .{};
        return;
    }
    pending.path = sdk.allocator().dupe(u8, list[0]) catch null;
    sdk.refresh();
}

/// Carry out a dialog's answer on the UI thread, inside a frame.
fn runPending(doc: *Doc) void {
    if (comptime is_wasm) return;
    const path = pending.path orelse return;
    if (pending.doc_id != doc.id) return;
    const kind = pending.kind;
    pending = .{};
    const gpa = sdk.allocator();
    defer gpa.free(path);
    const ed = doc.ed;
    switch (kind) {
        .none => {},
        .import => importImage(ed, path) catch |err| {
            sdk.host().logLine(.err, "fizzyglow", std.fmt.allocPrint(sdk.host().arena(), "import failed: {s}", .{@errorName(err)}) catch "import failed");
        },
        .export_png => exportPng(ed, path) catch |err| {
            sdk.host().logLine(.err, "fizzyglow", std.fmt.allocPrint(sdk.host().arena(), "export failed: {s}", .{@errorName(err)}) catch "export failed");
        },
    }
}

fn importImage(ed: *Editor, path: []const u8) !void {
    const gpa = sdk.allocator();
    const bytes = try core.fs.read(gpa, dvui.io, path);
    defer gpa.free(bytes);
    const source = try core.image.fromImageFileBytesAlloc(gpa, std.fs.path.basename(path), bytes, .ptr);
    const px = source.pixelsPMA;
    defer gpa.free(px.rgba);
    var imported = try glow.import.fromRgba(gpa, std.mem.sliceAsBytes(px.rgba), px.width, px.height, .{ .splat = ed.splat });
    errdefer imported.deinit();
    // Keep this document's splats, shapes and look; take the image's cells and colours.
    ed.checkpoint();
    const d = &ed.doc;
    try d.resize(imported.width, imported.height, 0, 0);
    d.palette.clearRetainingCapacity();
    try d.palette.appendSlice(d.gpa, imported.palette.items);
    d.cycles.clearRetainingCapacity();
    const f = ed.currentFrame();
    @memcpy(f.color, imported.frames.items[0].color);
    @memset(f.splat, ed.splat);
    imported.deinit();
    ed.color = 1;
    ed.hsv_for = null;
    ed.fit = true;
    ed.touched();
}

fn exportPng(ed: *Editor, path: []const u8) !void {
    const gpa = sdk.allocator();
    var renderer = glow.Renderer.init(gpa);
    defer renderer.deinit();
    const scale = std.math.clamp(ed.doc.cell, 1, 64);
    const dims = glow.size(&ed.doc, scale);
    const pixels = try gpa.alloc(u8, @as(usize, dims.w) * dims.h * 4);
    defer gpa.free(pixels);
    try renderer.render(&ed.doc, ed.renderState(), scale, .solid, pixels);
    const encoded = try glow.png.encode(gpa, pixels, dims.w, dims.h);
    defer gpa.free(encoded);
    const with_ext = if (std.ascii.endsWithIgnoreCase(path, ".png")) try gpa.dupe(u8, path) else try std.fmt.allocPrint(gpa, "{s}.png", .{path});
    defer gpa.free(with_ext);
    try core.fs.write(dvui.io, with_ext, encoded);
}

// ---- timeline ---------------------------------------------------------------------------

fn drawTimeline(ed: *Editor) void {
    const d = &ed.doc;
    var bar = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .background = true, .padding = dvui.Rect.all(4) });
    defer bar.deinit();

    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        if (dvui.button(@src(), if (ed.playing) "Pause" else "Play", .{}, .{ .style = if (ed.playing) .highlight else .control })) {
            if (ed.playing) {
                // Pausing lands on the frame that was showing, ready to edit.
                ed.frame = @intCast(ed.renderState().a);
                ed.clampSelection();
                ed.playing = false;
                ed.time_ms = d.frameStart(ed.frame);
            } else {
                if (!ed.scrubbing) ed.time_ms = d.frameStart(ed.frame);
                ed.playing = true;
            }
            ed.scrubbing = false;
        }
        var loop = d.loop;
        if (dvui.dropdownEnum(@src(), glow.Loop, .{ .choice = &loop }, .{}, .{}) and loop != d.loop) {
            ed.checkpoint();
            d.loop = loop;
            ed.touched();
        }
        _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 8 } });

        const shown = ed.renderState();
        for (d.frames.items, 0..) |_, i| {
            var buf: [8]u8 = undefined;
            const label = std.fmt.bufPrint(&buf, "{d}", .{i + 1}) catch "?";
            const live = (ed.playing or ed.scrubbing) and (shown.a == i);
            const style: dvui.Theme.Style.Name = if (ed.frame == i) .highlight else if (live) .window else .control;
            if (dvui.button(@src(), label, .{}, .{ .id_extra = i, .style = style, .min_size_content = .{ .w = 18 } })) selectFrame(ed, i);
        }
        _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 8 } });
        if (dvui.button(@src(), "New", .{}, .{})) addFrame(ed, false);
        if (dvui.button(@src(), "Duplicate", .{}, .{})) addFrame(ed, true);
        if (dvui.button(@src(), "Delete", .{}, .{}) and d.frames.items.len > 1) {
            ed.checkpoint();
            d.removeFrame(ed.frame);
            ed.clampSelection();
            ed.touched();
        }
        if (dvui.button(@src(), "<", .{}, .{}) and ed.frame > 0) {
            ed.checkpoint();
            d.moveFrame(ed.frame, ed.frame - 1);
            ed.frame -= 1;
            ed.touched();
        }
        if (dvui.button(@src(), ">", .{}, .{}) and ed.frame + 1 < d.frames.items.len) {
            ed.checkpoint();
            d.moveFrame(ed.frame, ed.frame + 1);
            ed.frame += 1;
            ed.touched();
        }
    }

    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        const f = &d.frames.items[ed.frame];
        const tag = ed.frame;
        {
            var col = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = 210 }, .max_size_content = .width(210) });
            defer col.deinit();
            _ = slideInt(ed, @src(), "hold {d:0.0} ms", &f.hold, 0, 3000, tag);
            _ = slideInt(ed, @src(), "transition {d:0.0} ms", &f.ms, 0, 3000, tag);
        }
        {
            var col = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = 120 }, .max_size_content = .width(120) });
            defer col.deinit();
            dvui.labelNoFmt(@src(), "Curve to next", .{}, .{});
            var kind = f.ease.kind;
            if (dvui.dropdownEnum(@src(), glow.Ease.Kind, .{ .choice = &kind }, .{}, .{ .id_extra = tag, .expand = .horizontal }) and kind != f.ease.kind) {
                ed.checkpoint();
                // Turning a preset into a free curve starts from the preset's own shape.
                if (kind == .bezier) f.ease.p = f.ease.controls();
                f.ease.kind = kind;
                ed.touched();
            }
        }
        drawCurve(ed);
        {
            var col = dvui.box(@src(), .{}, .{ .expand = .horizontal });
            defer col.deinit();
            const total = d.duration();
            dvui.label(@src(), "{d:0.0} / {d:0.0} ms", .{ if (total > 0) @mod(ed.time_ms, total) else 0, total }, .{});
            if (total > 0) {
                var fraction: f32 = @floatCast(@mod(ed.time_ms, total) / total);
                if (dvui.slider(@src(), .{ .fraction = &fraction }, .{ .expand = .horizontal })) {
                    ed.time_ms = @as(f64, fraction) * total;
                    ed.scrubbing = true;
                    ed.playing = false;
                }
            }
        }
    }
}

fn addFrame(ed: *Editor, duplicate: bool) void {
    ed.checkpoint();
    if (ed.doc.insertFrame(ed.frame, duplicate)) |at| {
        selectFrame(ed, at);
    } else |_| {}
    ed.touched();
}

/// The transition's speed curve, with the two bezier handles to drag. Dragging a preset turns
/// it into a free curve.
fn drawCurve(ed: *Editor) void {
    const f = &ed.doc.frames.items[ed.frame];
    var box = dvui.box(@src(), .{}, .{
        .min_size_content = .{ .w = 150, .h = 84 },
        .max_size_content = .{ .w = 150, .h = 84 },
        .background = true,
        .color_fill = .{ .color = .{ .r = 12, .g = 13, .b = 20, .a = 255 } },
        .border = dvui.Rect.all(1),
        .corners = .all(4),
        .margin = dvui.Rect.all(2),
        .id_extra = ed.frame,
    });
    defer box.deinit();
    const wd = box.data();
    const r = wd.contentRectScale().r;
    // Value 0..1 takes the middle of the box, leaving room above and below for overshoot.
    const pad_y = r.h * 0.3;
    const x0 = r.x + 6;
    const x1 = r.x + r.w - 6;
    const y0 = r.y + r.h - pad_y; // value 0
    const y1 = r.y + pad_y; // value 1
    const prev_clip = dvui.clip(r);
    defer dvui.clipSet(prev_clip);

    const guide: dvui.Color = .{ .r = 255, .g = 255, .b = 255, .a = 30 };
    dvui.Path.stroke(.{ .points = &.{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 } } }, .{ .thickness = 1, .color = .{ .color = guide } });
    dvui.Path.stroke(.{ .points = &.{ .{ .x = x0, .y = y1 }, .{ .x = x1, .y = y1 } } }, .{ .thickness = 1, .color = .{ .color = guide } });

    var pts: [41]PPoint = undefined;
    for (&pts, 0..) |*p, i| {
        const u = @as(f32, @floatFromInt(i)) / 40.0;
        // A step is drawn as what it is rather than through `eval`'s single jump sample.
        const v = if (f.ease.kind == .step) (if (i == 40) @as(f32, 1) else 0) else f.ease.eval(u);
        p.* = .{ .x = x0 + (x1 - x0) * u, .y = y0 + (y1 - y0) * v };
    }
    dvui.Path.stroke(.{ .points = &pts }, .{ .thickness = 2, .color = .{ .color = .{ .r = 255, .g = 200, .b = 80, .a = 255 } } });

    if (f.ease.kind == .step) return;
    const c = f.ease.controls();
    const handles = [2]PPoint{
        .{ .x = x0 + (x1 - x0) * c[0], .y = y0 + (y1 - y0) * c[1] },
        .{ .x = x0 + (x1 - x0) * c[2], .y = y0 + (y1 - y0) * c[3] },
    };
    const anchors = [2]PPoint{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y1 } };
    for (handles, anchors, 0..) |hp, ap, i| {
        dvui.Path.stroke(.{ .points = &.{ ap, hp } }, .{ .thickness = 1, .color = .{ .color = .{ .r = 255, .g = 255, .b = 255, .a = 90 } } });
        const hot = ed.drag_handle == 100 + i;
        const hr: Physical = .{ .x = hp.x - 4, .y = hp.y - 4, .w = 8, .h = 8 };
        hr.fill(.all(4), .{ .color = .{ .color = if (hot) .{ .r = 255, .g = 220, .b = 90, .a = 255 } else .{ .r = 255, .g = 255, .b = 255, .a = 230 } } });
    }

    for (dvui.events()) |*e| {
        if (!dvui.eventMatchSimple(e, wd)) continue;
        if (e.evt != .mouse) continue;
        const me = e.evt.mouse;
        switch (me.action) {
            .press => {
                if (!me.button.pointer()) continue;
                e.handle(@src(), wd);
                const d0 = (me.p.x - handles[0].x) * (me.p.x - handles[0].x) + (me.p.y - handles[0].y) * (me.p.y - handles[0].y);
                const d1 = (me.p.x - handles[1].x) * (me.p.x - handles[1].x) + (me.p.y - handles[1].y) * (me.p.y - handles[1].y);
                ed.checkpoint();
                if (f.ease.kind != .bezier) {
                    f.ease.p = c;
                    f.ease.kind = .bezier;
                }
                ed.drag_handle = if (d0 <= d1) 100 else 101;
                dvui.captureMouse(wd, e.num);
            },
            .motion => {
                const h = ed.drag_handle orelse continue;
                if (!dvui.captured(wd.id) or h < 100) continue;
                e.handle(@src(), wd);
                const i = (h - 100) * 2;
                f.ease.p[i] = std.math.clamp((me.p.x - x0) / (x1 - x0), 0, 1);
                f.ease.p[i + 1] = std.math.clamp((me.p.y - y0) / (y1 - y0), -1, 2);
                ed.touched();
                dvui.refresh(null, @src(), wd.id);
            },
            .release => {
                if (dvui.captured(wd.id)) {
                    e.handle(@src(), wd);
                    dvui.captureMouse(null, e.num);
                }
                ed.drag_handle = null;
            },
            .position => dvui.cursorSet(.hand),
            else => {},
        }
    }
}
