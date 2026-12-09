//! What fizzy holds for an open `.glow` file: identity, and a pointer to the editor state. Kept
//! small and trivially movable — fizzy stages it in a buffer of its own and the plugin then
//! stores it by value.
const std = @import("std");
const builtin = @import("builtin");
const dvui = @import("dvui");
const core = @import("core");
const sdk = @import("fizzy_sdk");
const glow = @import("glow");
const Editor = @import("Editor.zig");

const is_wasm = builtin.target.cpu.arch == .wasm32;

const Doc = @This();

pub const extension = ".glow";

id: u64,
path: []u8,
grouping: u64 = 0,
/// Never saved: Save asks where to put it.
unsaved: bool = false,
ed: *Editor,

fn wrap(path: []const u8, document: glow.Document) !Doc {
    const gpa = sdk.allocator();
    var owned = document;
    errdefer owned.deinit();
    const path_copy = try gpa.dupe(u8, path);
    errdefer gpa.free(path_copy);
    const ed = try Editor.create(gpa, owned);
    return .{ .id = sdk.host().allocDocId(), .path = path_copy, .ed = ed };
}

pub fn fromBytes(path: []const u8, bytes: []const u8) !Doc {
    return wrap(path, try glow.load(sdk.allocator(), bytes));
}

pub fn fromPath(path: []const u8) !Doc {
    if (comptime is_wasm) return error.Unsupported;
    const gpa = sdk.allocator();
    const bytes = try core.fs.read(gpa, dvui.io, path);
    defer gpa.free(bytes);
    return fromBytes(path, bytes);
}

/// A new, empty sprite.
pub fn blank(path: []const u8, width: u32, height: u32) !Doc {
    var doc = try wrap(path, try glow.Document.init(sdk.allocator(), width, height));
    doc.unsaved = true;
    return doc;
}

pub fn reloadFromDisk(self: *Doc) !void {
    if (comptime is_wasm) return error.Unsupported;
    const gpa = sdk.allocator();
    const bytes = try core.fs.read(gpa, dvui.io, self.path);
    defer gpa.free(bytes);
    const fresh = try glow.load(gpa, bytes);
    self.ed.checkpoint();
    self.ed.doc.deinit();
    self.ed.doc = fresh;
    self.ed.hsv_for = null;
    self.ed.touched();
    self.ed.clean_seq = self.ed.edit_seq;
    self.ed.clampSelection();
}

/// The bytes a save writes. Remembers which edit they stand for.
pub fn savedBytes(self: *Doc, allocator: std.mem.Allocator) ![]u8 {
    self.ed.serialized_seq = self.ed.edit_seq;
    return glow.save(&self.ed.doc, allocator);
}

pub fn written(self: *Doc, path: []const u8) !void {
    if (!std.mem.eql(u8, path, self.path)) {
        const gpa = sdk.allocator();
        const copy = try gpa.dupe(u8, path);
        gpa.free(self.path);
        self.path = copy;
    }
    self.unsaved = false;
    self.ed.clean_seq = self.ed.serialized_seq;
}

pub fn save(self: *Doc) !void {
    if (comptime is_wasm) return error.Unsupported;
    const gpa = sdk.allocator();
    const bytes = try self.savedBytes(gpa);
    defer gpa.free(bytes);
    try core.fs.write(dvui.io, self.path, bytes);
    try self.written(self.path);
}

pub fn deinit(self: *Doc) void {
    sdk.allocator().free(self.path);
    self.ed.destroy();
}
