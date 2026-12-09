//! C ABI over the core, for engines that are not written in Zig (`zig build lib` → `libglow.a`
//! and `include/glow.h`). One handle owns a loaded sprite and its renderer.
//!
//! The same file is the WebAssembly module a web page plays sprites with (`zig build wasm` →
//! `zig-out/web/glow.wasm`): there the page writes the file's bytes into memory it gets from
//! `glow_alloc`, and reads the pixels back out of the module's memory.
const std = @import("std");
const builtin = @import("builtin");
const glow = @import("glow.zig");

/// On the web a failed safety check is a trap for the page to catch; the default handler's
/// formatted report would be most of the module's size and has no console to go to.
pub const panic = if (builtin.target.cpu.arch.isWasm()) std.debug.no_panic else std.debug.FullPanic(std.debug.defaultPanic);

const gpa = if (builtin.target.cpu.arch.isWasm()) std.heap.wasm_allocator else std.heap.smp_allocator;

/// Memory for the caller to fill or to be drawn into, aligned for anything this API reads or
/// writes there. Null when there is none left.
export fn glow_alloc(len: usize) ?[*]align(16) u8 {
    const bytes = gpa.alignedAlloc(u8, .@"16", len) catch return null;
    return bytes.ptr;
}

/// Give back what `glow_alloc` handed out, with the length it was asked for.
export fn glow_dealloc(ptr: ?[*]align(16) u8, len: usize) void {
    if (ptr) |p| gpa.free(p[0..len]);
}

const Handle = struct {
    doc: glow.Document,
    renderer: glow.Renderer,
};

/// Parse a `.glow` file. Returns null when the bytes are not one.
export fn glow_load(bytes: [*]const u8, len: usize) ?*Handle {
    const handle = gpa.create(Handle) catch return null;
    handle.doc = glow.load(gpa, bytes[0..len]) catch {
        gpa.destroy(handle);
        return null;
    };
    handle.renderer = glow.Renderer.init(gpa);
    return handle;
}

export fn glow_free(handle: ?*Handle) void {
    const h = handle orelse return;
    h.renderer.deinit();
    h.doc.deinit();
    gpa.destroy(h);
}

/// The scale the file suggests, in pixels per cell.
export fn glow_default_scale(handle: *const Handle) u32 {
    return handle.doc.cell;
}

/// Pixel size of a render at `scale` pixels per cell (the glow margin included).
export fn glow_width(handle: *const Handle, scale: u32) u32 {
    return glow.size(&handle.doc, scale).w;
}

export fn glow_height(handle: *const Handle, scale: u32) u32 {
    return glow.size(&handle.doc, scale).h;
}

/// Offset of the sprite's own top-left cell inside a render, in pixels.
export fn glow_margin(handle: *const Handle, scale: u32) u32 {
    return handle.doc.margin * scale;
}

/// The file's background colour, as 0xRRGGBB: what the solid mode draws on, for a page to
/// continue around the picture.
export fn glow_background(handle: *const Handle) u32 {
    const c = handle.doc.background;
    return @as(u32, c.r) << 16 | @as(u32, c.g) << 8 | c.b;
}

/// Length of one pass of the animation. 0 for a single frame.
export fn glow_duration_ms(handle: *const Handle) f64 {
    return handle.doc.duration();
}

export fn glow_frame_count(handle: *const Handle) u32 {
    return @intCast(handle.doc.frames.items.len);
}

/// Whether anything changes over time (frames or palette cycles): false means render once.
export fn glow_is_animated(handle: *const Handle) bool {
    return handle.doc.frames.items.len > 1 or handle.doc.cycles.items.len > 0;
}

/// Render the sprite as it is at `time_ms` into `out` (RGBA8, `glow_width * glow_height * 4`
/// bytes). `mode`: 0 solid over the file's background, 1 premultiplied alpha (glow is additive —
/// blend with ONE, ONE_MINUS_SRC_ALPHA), 2 straight alpha. Returns 0 on success.
export fn glow_render(handle: *Handle, time_ms: f64, scale: u32, mode: u32, out: [*]u8, out_len: usize) c_int {
    if (scale == 0 or mode > 2) return 1;
    const dims = glow.size(&handle.doc, scale);
    const need = @as(usize, dims.w) * dims.h * 4;
    if (out_len < need) return 2;
    const m: glow.Mode = switch (mode) {
        0 => .solid,
        1 => .premultiplied,
        else => .straight,
    };
    handle.renderer.render(&handle.doc, glow.State.at(&handle.doc, time_ms), scale, m, out[0..need]) catch return 3;
    return 0;
}

/// Render a blend of two frames directly: `t` in 0..1 from `frame_a` to `frame_b`, with the
/// palette cycles read at `palette_ms`. For a game that drives the transition itself.
export fn glow_render_blend(handle: *Handle, frame_a: u32, frame_b: u32, t: f32, palette_ms: f64, scale: u32, mode: u32, out: [*]u8, out_len: usize) c_int {
    if (scale == 0 or mode > 2) return 1;
    const dims = glow.size(&handle.doc, scale);
    const need = @as(usize, dims.w) * dims.h * 4;
    if (out_len < need) return 2;
    const m: glow.Mode = switch (mode) {
        0 => .solid,
        1 => .premultiplied,
        else => .straight,
    };
    const state: glow.State = .{ .a = frame_a, .b = frame_b, .t = t, .palette_ms = palette_ms };
    handle.renderer.render(&handle.doc, state, scale, m, out[0..need]) catch return 3;
    return 0;
}

// ---- for a GPU ---------------------------------------------------------------------------
//
// A renderer on a GPU does not read the file: it asks, for a moment in time, for the splats to
// draw (`glow_instances`), and draws each as a quad whose fragment shader evaluates the outline
// from the radii table (`glow_shape_radii`), into a body layer and a light layer that a last pass
// resolves with `glow_finish`. `web/glow.js` is that renderer for WebGL2, shaders included.

/// Floats per instance, for a renderer to check it was written for this layout.
export fn glow_instance_floats() u32 {
    return @sizeOf(glow.render.Instance) / @sizeOf(f32);
}

/// Radii per shape in the table `glow_shape_radii` writes.
export fn glow_radii_n() u32 {
    return glow.model.radii_n;
}

export fn glow_shape_count(handle: *const Handle) u32 {
    return @intCast(handle.doc.shapes.items.len);
}

/// The outlines, one row of `glow_radii_n` radii per shape, the first at angle 0 (+x) and on
/// clockwise with y down. `out` holds `rows` rows; returns how many were written.
export fn glow_shape_radii(handle: *const Handle, out: [*]f32, rows: usize) usize {
    const shapes = handle.doc.shapes.items;
    const n = @min(shapes.len, rows);
    for (shapes[0..n], 0..) |shape, i| {
        @memcpy(out[i * glow.model.radii_n ..][0..glow.model.radii_n], &shape.radii);
    }
    return n;
}

/// Five floats: the background in linear light (r, g, b), bloom, scanlines.
export fn glow_finish(handle: *const Handle, out: [*]f32) void {
    out[0..5].* = glow.render.finish(&handle.doc);
}

/// The splats to draw at `time_ms`, as instances of `glow_instance_floats` floats each. `out`
/// has room for `capacity` instances (one per cell is always enough); returns how many it got.
export fn glow_instances(handle: *const Handle, time_ms: f64, out: [*]align(4) u8, capacity: usize) usize {
    const list: [*]glow.render.Instance = @ptrCast(out);
    return glow.render.instances(&handle.doc, glow.State.at(&handle.doc, time_ms), list[0..capacity]);
}

/// Width and height in cells, without the margin `glow_margin` reports.
export fn glow_cells_wide(handle: *const Handle) u32 {
    return handle.doc.width;
}

export fn glow_cells_high(handle: *const Handle) u32 {
    return handle.doc.height;
}

