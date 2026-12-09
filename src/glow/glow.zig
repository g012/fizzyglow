//! fizzyglow's core: the document model, the `.glow` file format and the software renderer.
//! Std-only — depend on this module from a game to load and play `.glow` sprites.
//!
//! ```zig
//! const glow = @import("glow");
//! var doc = try glow.load(gpa, bytes);
//! var renderer = glow.Renderer.init(gpa);
//! const dims = glow.size(&doc, doc.cell);
//! try renderer.render(&doc, glow.State.at(&doc, time_ms), doc.cell, .premultiplied, pixels);
//! ```
const std = @import("std");

pub const model = @import("model.zig");
pub const json = @import("json.zig");
pub const render = @import("render.zig");
pub const png = @import("png.zig");
pub const import = @import("import.zig");

pub const Document = model.Document;
pub const Color = model.Color;
pub const Shape = model.Shape;
pub const Splat = model.Splat;
pub const Frame = model.Frame;
pub const Ease = model.Ease;
pub const Cycle = model.Cycle;
pub const Loop = model.Loop;
pub const Point = model.Point;
pub const Sample = model.Sample;

pub const Renderer = render.Renderer;
pub const State = render.State;
pub const Mode = render.Mode;
pub const size = render.size;

pub const load = json.load;
pub const save = json.save;

test {
    std.testing.refAllDecls(@This());
    _ = model;
    _ = json;
    _ = render;
    _ = png;
    _ = import;
}
