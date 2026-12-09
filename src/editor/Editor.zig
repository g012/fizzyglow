//! One open `.glow` document as the editor sees it: the document itself, what is selected, the
//! view, playback, and undo. Everything here is plain state — `view.zig` draws it.
//!
//! Constructed on fizzy's load worker, so `init` touches nothing but the allocator: the texture
//! is made lazily, the first time the canvas draws.
const std = @import("std");
const dvui = @import("dvui");
const glow = @import("glow");
const Allocator = std.mem.Allocator;

const Editor = @This();

pub const Tool = enum { pencil, eraser, fill, pick };
pub const Cell = struct { x: u32, y: u32 };
pub const Stroke = enum { none, paint, erase, pan };

const max_undo = 100;
/// Rendering budget: the canvas texture never exceeds this many pixels, whatever the zoom.
const max_render_pixels = 1_600_000;

gpa: Allocator,
doc: glow.Document,
renderer: glow.Renderer,

// ---- render cache ----
pixels: []u8 = &.{},
pixels_w: u32 = 0,
pixels_h: u32 = 0,
render_key: u64 = 0,
texture: ?dvui.Texture = null,

// ---- selection ----
frame: usize = 0,
color: u8 = 1,
splat: u8 = 0,
tool: Tool = .pencil,
/// What the pencil writes: a cell's colour, its splat, or both.
paint_color: bool = true,
paint_splat: bool = true,
show_grid: bool = true,
animate_palette: bool = true,
hsv: dvui.Color.HSV = .{},
hsv_for: ?u8 = null,
/// A vertex or curve handle being dragged in one of the small editors.
drag_handle: ?usize = null,

// ---- view ----
fit: bool = true,
/// Physical pixels per cell.
zoom: f32 = 16,
pan_x: f32 = 0,
pan_y: f32 = 0,
hover: ?Cell = null,
last_cell: ?Cell = null,
stroke: Stroke = .none,
/// `edit_seq` when the stroke in progress began, to tell a stroke that changed nothing.
stroke_seq: u64 = 0,

// ---- playback ----
playing: bool = false,
/// Paused on an in-between moment (the scrub slider) rather than on a frame.
scrubbing: bool = false,
time_ms: f64 = 0,
palette_ms: f64 = 0,
last_ns: i128 = 0,

// ---- history ----
undo_stack: std.ArrayList(glow.Document) = .empty,
redo_stack: std.ArrayList(glow.Document) = .empty,
edit_seq: u64 = 0,
clean_seq: u64 = 0,
serialized_seq: u64 = 0,
coalesce_tag: u64 = 0,
coalesce_ns: i128 = 0,

/// Takes ownership of `doc`.
pub fn create(gpa: Allocator, doc: glow.Document) !*Editor {
    const self = try gpa.create(Editor);
    self.* = .{ .gpa = gpa, .doc = doc, .renderer = glow.Renderer.init(gpa) };
    return self;
}

pub fn destroy(self: *Editor) void {
    const gpa = self.gpa;
    if (self.texture) |t| dvui.textureDestroyLater(t);
    self.clearStack(&self.undo_stack);
    self.clearStack(&self.redo_stack);
    self.undo_stack.deinit(gpa);
    self.redo_stack.deinit(gpa);
    gpa.free(self.pixels);
    self.renderer.deinit();
    self.doc.deinit();
    gpa.destroy(self);
}

fn clearStack(self: *Editor, stack: *std.ArrayList(glow.Document)) void {
    _ = self;
    for (stack.items) |*d| d.deinit();
    stack.clearRetainingCapacity();
}

// ---- history --------------------------------------------------------------------------

pub fn isDirty(self: *const Editor) bool {
    return self.edit_seq != self.clean_seq;
}

/// Call *before* changing the document: remembers it as it is, as one undo step.
pub fn checkpoint(self: *Editor) void {
    self.coalesce_tag = 0;
    self.push();
}

/// `checkpoint` for a control that changes continuously (a slider being dragged): edits that
/// carry the same `tag` in quick succession are one undo step.
pub fn checkpointFor(self: *Editor, tag: u64, now_ns: i128) void {
    const recent = now_ns - self.coalesce_ns < 900 * std.time.ns_per_ms;
    if (tag != self.coalesce_tag or !recent) self.push();
    self.coalesce_tag = tag;
    self.coalesce_ns = now_ns;
}

fn push(self: *Editor) void {
    const copy = self.doc.clone(self.gpa) catch return;
    if (self.undo_stack.items.len >= max_undo) {
        var oldest = self.undo_stack.orderedRemove(0);
        oldest.deinit();
    }
    self.undo_stack.append(self.gpa, copy) catch {
        var c = copy;
        c.deinit();
        return;
    };
    self.clearStack(&self.redo_stack);
}

/// Forget the last checkpoint: what it guarded turned out to change nothing (a click that
/// painted a cell its own colour).
pub fn dropCheckpoint(self: *Editor) void {
    var last = self.undo_stack.pop() orelse return;
    last.deinit();
}

/// Call *after* changing the document.
pub fn touched(self: *Editor) void {
    self.edit_seq +%= 1;
}

pub fn canUndo(self: *const Editor) bool {
    return self.undo_stack.items.len > 0;
}

pub fn canRedo(self: *const Editor) bool {
    return self.redo_stack.items.len > 0;
}

pub fn undo(self: *Editor) void {
    self.swap(&self.undo_stack, &self.redo_stack);
}

pub fn redo(self: *Editor) void {
    self.swap(&self.redo_stack, &self.undo_stack);
}

fn swap(self: *Editor, from: *std.ArrayList(glow.Document), to: *std.ArrayList(glow.Document)) void {
    const previous = from.pop() orelse return;
    to.append(self.gpa, self.doc) catch {
        from.appendAssumeCapacity(previous);
        return;
    };
    self.doc = previous;
    self.coalesce_tag = 0;
    self.hsv_for = null;
    self.touched();
    self.clampSelection();
}

pub fn clampSelection(self: *Editor) void {
    const d = &self.doc;
    if (self.frame >= d.frames.items.len) self.frame = d.frames.items.len - 1;
    if (self.color >= d.palette.items.len) self.color = @intCast(d.palette.items.len - 1);
    if (self.splat >= d.splats.items.len) self.splat = @intCast(d.splats.items.len - 1);
}

// ---- painting -------------------------------------------------------------------------

pub fn currentFrame(self: *Editor) *glow.Frame {
    return &self.doc.frames.items[self.frame];
}

/// Apply the pencil or eraser to one cell. Returns whether anything changed.
pub fn dab(self: *Editor, cell: Cell, erase: bool) bool {
    const f = self.currentFrame();
    const i = self.doc.index(cell.x, cell.y);
    const before_c = f.color[i];
    const before_s = f.splat[i];
    if (erase) {
        f.color[i] = 0;
        f.splat[i] = 0;
    } else if (self.paint_color and self.color != 0) {
        f.color[i] = self.color;
        // A cell that was empty has no splat worth keeping.
        if (self.paint_splat or before_c == 0) f.splat[i] = self.splat;
    } else if (self.paint_color) {
        f.color[i] = 0;
        f.splat[i] = 0;
    } else if (self.paint_splat and before_c != 0) {
        f.splat[i] = self.splat;
    }
    return f.color[i] != before_c or f.splat[i] != before_s;
}

/// Dab every cell on the segment from `from` to `to`.
pub fn dabLine(self: *Editor, from: Cell, to: Cell, erase: bool) bool {
    var x0: i32 = @intCast(from.x);
    var y0: i32 = @intCast(from.y);
    const x1: i32 = @intCast(to.x);
    const y1: i32 = @intCast(to.y);
    const dx: i32 = @intCast(@abs(x1 - x0));
    const dy: i32 = -@as(i32, @intCast(@abs(y1 - y0)));
    const sx: i32 = if (x0 < x1) 1 else -1;
    const sy: i32 = if (y0 < y1) 1 else -1;
    var err = dx + dy;
    var changed = false;
    while (true) {
        if (self.dab(.{ .x = @intCast(x0), .y = @intCast(y0) }, erase)) changed = true;
        if (x0 == x1 and y0 == y1) break;
        const e2 = 2 * err;
        if (e2 >= dy) {
            err += dy;
            x0 += sx;
        }
        if (e2 <= dx) {
            err += dx;
            y0 += sy;
        }
    }
    return changed;
}

/// Flood the region of cells that look like `cell` (same colour and splat) with the selection.
pub fn flood(self: *Editor, cell: Cell) bool {
    const f = self.currentFrame();
    const w = self.doc.width;
    const h = self.doc.height;
    const start = self.doc.index(cell.x, cell.y);
    const from_c = f.color[start];
    const from_s = f.splat[start];
    const to_c: u8 = if (self.paint_color) self.color else from_c;
    const to_s: u8 = if (to_c == 0) 0 else if (self.paint_splat or from_c == 0) self.splat else from_s;
    if (to_c == from_c and (to_s == from_s or from_c == 0)) return false;

    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(self.gpa);
    stack.append(self.gpa, @intCast(start)) catch return false;
    var changed = false;
    while (stack.pop()) |i| {
        if (f.color[i] != from_c) continue;
        if (from_c != 0 and f.splat[i] != from_s) continue;
        f.color[i] = to_c;
        f.splat[i] = to_s;
        changed = true;
        const x = i % w;
        const y = i / w;
        if (x > 0) stack.append(self.gpa, i - 1) catch break;
        if (x + 1 < w) stack.append(self.gpa, i + 1) catch break;
        if (y > 0) stack.append(self.gpa, i - w) catch break;
        if (y + 1 < h) stack.append(self.gpa, i + w) catch break;
    }
    return changed;
}

pub fn pick(self: *Editor, cell: Cell) void {
    const f = self.currentFrame();
    const i = self.doc.index(cell.x, cell.y);
    if (f.color[i] == 0) return;
    self.color = f.color[i];
    self.splat = f.splat[i];
    self.hsv_for = null;
}

// ---- removing things other things point at ----------------------------------------------

pub fn deleteColor(self: *Editor, at: u8) void {
    const d = &self.doc;
    if (at == 0 or at >= d.palette.items.len or d.palette.items.len <= 2) return;
    _ = d.palette.orderedRemove(at);
    for (d.frames.items) |*f| {
        for (f.color) |*c| {
            if (c.* == at) c.* = 0 else if (c.* > at) c.* -= 1;
        }
    }
    var i: usize = 0;
    while (i < d.cycles.items.len) {
        const c = &d.cycles.items[i];
        if (c.from > at) c.from -= 1;
        if (c.to >= at) c.to -= 1;
        if (c.to <= c.from) {
            _ = d.cycles.orderedRemove(i);
        } else i += 1;
    }
    self.hsv_for = null;
    self.clampSelection();
}

pub fn deleteSplat(self: *Editor, at: u8) void {
    const d = &self.doc;
    if (at >= d.splats.items.len or d.splats.items.len <= 1) return;
    var removed = d.splats.orderedRemove(at);
    removed.deinit(d.gpa);
    for (d.frames.items) |*f| {
        for (f.splat) |*s| {
            if (s.* == at) s.* = 0 else if (s.* > at) s.* -= 1;
        }
    }
    self.clampSelection();
}

pub fn deleteShape(self: *Editor, at: usize) void {
    const d = &self.doc;
    if (at >= d.shapes.items.len or d.shapes.items.len <= 1) return;
    var removed = d.shapes.orderedRemove(at);
    removed.deinit(d.gpa);
    for (d.splats.items) |*s| {
        if (s.shape == at) s.shape = 0 else if (s.shape > at) s.shape -= 1;
    }
}

// ---- time and rendering -----------------------------------------------------------------

/// Advance the clocks by the time since the last frame. Returns true while something on screen
/// is moving, so the caller keeps asking for frames.
pub fn tick(self: *Editor, now_ns: i128) bool {
    const dt_ms: f64 = if (self.last_ns == 0) 0 else @as(f64, @floatFromInt(@min(now_ns - self.last_ns, 250 * std.time.ns_per_ms))) / std.time.ns_per_ms;
    self.last_ns = now_ns;
    var moving = false;
    if (self.playing) {
        self.time_ms += dt_ms;
        moving = true;
    }
    if (self.animate_palette and self.doc.cycles.items.len > 0) {
        self.palette_ms += dt_ms;
        moving = true;
    }
    if (!moving) self.last_ns = 0;
    return moving;
}

pub fn renderState(self: *const Editor) glow.State {
    if (self.playing or self.scrubbing) {
        var s = glow.State.at(&self.doc, self.time_ms);
        s.palette_ms = self.palette_ms;
        return s;
    }
    return glow.State.still(self.frame, self.palette_ms);
}

/// The render scale for a canvas shown at `cell_px` physical pixels per cell.
pub fn scaleFor(self: *const Editor, cell_px: f32) u32 {
    const cells = @as(f32, @floatFromInt((self.doc.width + 2 * self.doc.margin) * (self.doc.height + 2 * self.doc.margin)));
    const budget = @floor(@sqrt(max_render_pixels / @max(cells, 1)));
    const wanted = @round(std.math.clamp(cell_px, 3, 40));
    return @intFromFloat(@max(2, @min(wanted, budget)));
}

/// Render what should be on screen, if it differs from what `pixels` already holds.
/// Returns true when `pixels` changed.
pub fn render(self: *Editor, scale: u32) !bool {
    const state = self.renderState();
    var h = std.hash.Wyhash.init(0);
    h.update(std.mem.asBytes(&self.edit_seq));
    h.update(std.mem.asBytes(&scale));
    h.update(std.mem.asBytes(&state.a));
    h.update(std.mem.asBytes(&state.b));
    h.update(std.mem.asBytes(&state.t));
    if (self.doc.cycles.items.len > 0) h.update(std.mem.asBytes(&state.palette_ms));
    const key = h.final() | 1;
    if (key == self.render_key) return false;

    const dims = glow.size(&self.doc, scale);
    const len = @as(usize, dims.w) * dims.h * 4;
    if (self.pixels.len != len) {
        self.gpa.free(self.pixels);
        self.pixels = &.{};
        self.pixels = try self.gpa.alloc(u8, len);
    }
    self.pixels_w = dims.w;
    self.pixels_h = dims.h;
    try self.renderer.render(&self.doc, state, scale, .solid, self.pixels);
    self.render_key = key;
    return true;
}
