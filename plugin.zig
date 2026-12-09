//! fizzyglow: a pixel-art editor where every pixel is a glowing vector splat.
//! Registration and the document vtable; the editor itself is in `src/editor/`, and the
//! format + renderer (usable without fizzy) in `src/glow/`.
const std = @import("std");
const sdk = @import("fizzy_sdk");
const dvui = @import("dvui");
const State = @import("src/editor/State.zig");
const Doc = @import("src/editor/Doc.zig");
const view = @import("src/editor/view.zig");
const DocHandle = sdk.DocHandle;

pub const plugin_options = @import("fizzy_plugin_options");
pub const plugin_id = plugin_options.id;

var plugin: sdk.Plugin = .{
    .state = undefined,
    .vtable = &vtable,
    .id = plugin_id,
    .display_name = plugin_options.name,
};

const vtable: sdk.Plugin.VTable = .{
    .deinit = deinit,
    .fileTypes = fileTypes,
    .documentStackSize = documentStackSize,
    .documentStackAlign = documentStackAlign,
    .loadDocument = loadDocument,
    .loadDocumentFromBytes = loadDocumentFromBytes,
    .loadUntitledDocument = loadUntitledDocument,
    .createDocument = createDocument,
    .documentIdFromBuffer = documentIdFromBuffer,
    .setDocumentGroupingOnBuffer = setDocumentGroupingOnBuffer,
    .deinitDocumentBuffer = deinitDocumentBuffer,
    .registerOpenDocument = registerOpenDocument,
    .documentPtr = documentPtr,
    .documentByPath = documentByPath,
    .unregisterDocument = unregisterDocument,
    .documentGrouping = documentGrouping,
    .setDocumentGrouping = setDocumentGrouping,
    .documentPath = documentPath,
    .setDocumentPath = setDocumentPath,
    .documentHasNativeExtension = documentHasNativeExtension,
    .documentHasRecognizedSaveExtension = documentHasRecognizedSaveExtension,
    .documentDefaultSaveAsFilename = documentDefaultSaveAsFilename,
    .drawDocument = drawDocument,
    .infobarEntries = infobarEntries,
    .closeDocument = closeDocument,
    .reloadDocument = reloadDocument,
    .isDirty = isDirty,
    .saveDocument = saveDocument,
    .documentSnapshot = documentSnapshot,
    .encodeSnapshot = encodeSnapshot,
    .releaseSnapshot = releaseSnapshot,
    .documentWritten = documentWritten,
    .documentBytes = documentBytes,
};

comptime {
    sdk.Plugin.assertEditorVTable(vtable);
}

pub fn register(host: *sdk.Host) !void {
    const gpa = host.allocator;
    const st = try gpa.create(State);
    errdefer gpa.destroy(st);
    st.* = .{};
    plugin.state = @ptrCast(st);

    try host.registerPlugin(&plugin);
    try host.registerFileKind(.{ .owner = &plugin, .kind = fileKind });
    try host.registerCommand(.{
        .id = sdk.Plugin.commandId(plugin_id, "undo"),
        .owner = &plugin,
        .title = "Undo",
        .run = cmdUndo,
        .isEnabled = cmdUndoEnabled,
    });
    try host.registerCommand(.{
        .id = sdk.Plugin.commandId(plugin_id, "redo"),
        .owner = &plugin,
        .title = "Redo",
        .run = cmdRedo,
        .isEnabled = cmdRedoEnabled,
    });
    try host.registerCommand(.{
        .id = sdk.Plugin.commandId(plugin_id, "togglePlayback"),
        .owner = &plugin,
        .title = "Glow: Play / Pause Animation",
        .run = cmdTogglePlayback,
        .isEnabled = anyActiveDoc,
    });
}

pub fn pluginPtr() *sdk.Plugin {
    return &plugin;
}

fn deinit(state: *anyopaque) void {
    const st: *State = @ptrCast(@alignCast(state));
    const gpa = sdk.allocator();
    st.deinit(gpa);
    gpa.destroy(st);
}

const extensions = [_][]const u8{Doc.extension};

fn fileTypes(_: *anyopaque) []const []const u8 {
    return &extensions;
}

fn fileKind(_: ?*anyopaque, ext: []const u8) ?[]const u8 {
    return if (std.ascii.eqlIgnoreCase(ext, Doc.extension)) "image" else null;
}

// ---- loading ----------------------------------------------------------------------------

fn documentStackSize(_: *anyopaque) usize {
    return @sizeOf(Doc);
}
fn documentStackAlign(_: *anyopaque) usize {
    return @alignOf(Doc);
}
fn loadDocument(_: *anyopaque, path: []const u8, out_doc: *anyopaque) anyerror!void {
    try sdk.document.loadPathInto(Doc, path, docBuf(out_doc));
}
fn loadDocumentFromBytes(_: *anyopaque, path: []const u8, bytes: []const u8, out_doc: *anyopaque) anyerror!void {
    try sdk.document.loadBytesInto(Doc, path, bytes, docBuf(out_doc));
}
/// New File: a blank 16x16 sprite, untitled until its first save.
fn createDocument(_: *anyopaque, path: []const u8, _: sdk.EditorAPI.NewDocGrid, out_doc: *anyopaque) anyerror!void {
    docBuf(out_doc).* = try Doc.blank(path, 16, 16);
}
/// A document that was never saved, back from its unsaved bytes (a crash, a restart).
fn loadUntitledDocument(_: *anyopaque, title: []const u8, _: []const u8, bytes: []const u8, out_doc: *anyopaque) anyerror!void {
    const doc = docBuf(out_doc);
    doc.* = try Doc.fromBytes(title, bytes);
    doc.unsaved = true;
    doc.ed.touched();
}
fn documentIdFromBuffer(_: *anyopaque, doc: *anyopaque) u64 {
    return docBuf(doc).id;
}
fn setDocumentGroupingOnBuffer(_: *anyopaque, doc: *anyopaque, grouping: u64) void {
    docBuf(doc).grouping = grouping;
}
fn deinitDocumentBuffer(_: *anyopaque, doc: *anyopaque) void {
    docBuf(doc).deinit();
}

fn registerOpenDocument(state: *anyopaque, file: *anyopaque) anyerror!*anyopaque {
    const st: *State = @ptrCast(@alignCast(state));
    const doc = docBuf(file);
    try st.docs.put(sdk.allocator(), doc.id, doc.*);
    return st.docs.getPtr(doc.id).?;
}
fn documentPtr(state: *anyopaque, id: u64) ?*anyopaque {
    const st: *State = @ptrCast(@alignCast(state));
    return st.docById(id);
}
fn documentByPath(state: *anyopaque, path: []const u8) ?*anyopaque {
    const st: *State = @ptrCast(@alignCast(state));
    return st.docByPath(path);
}
fn unregisterDocument(state: *anyopaque, id: u64) void {
    const st: *State = @ptrCast(@alignCast(state));
    _ = st.docs.swapRemove(id);
}

// ---- metadata ---------------------------------------------------------------------------

fn documentGrouping(_: *anyopaque, handle: DocHandle) u64 {
    return (docFrom(handle) orelse return 0).grouping;
}
fn setDocumentGrouping(_: *anyopaque, handle: DocHandle, grouping: u64) void {
    (docFrom(handle) orelse return).grouping = grouping;
}
fn documentPath(_: *anyopaque, handle: DocHandle) []const u8 {
    return (docFrom(handle) orelse return "").path;
}
fn setDocumentPath(_: *anyopaque, handle: DocHandle, path: []const u8) anyerror!void {
    const doc = docFrom(handle) orelse return error.DocumentNotFound;
    const gpa = sdk.allocator();
    const new_path = try gpa.dupe(u8, path);
    gpa.free(doc.path);
    doc.path = new_path;
}
fn documentHasNativeExtension(_: *anyopaque, _: DocHandle) bool {
    return true;
}
fn documentHasRecognizedSaveExtension(_: *anyopaque, handle: DocHandle) bool {
    const doc = docFrom(handle) orelse return true;
    return !doc.unsaved;
}
fn documentDefaultSaveAsFilename(_: *anyopaque, handle: DocHandle, allocator: std.mem.Allocator) anyerror![]const u8 {
    const doc = docFrom(handle) orelse return error.DocumentNotFound;
    const base = std.fs.path.basename(doc.path);
    if (std.ascii.endsWithIgnoreCase(base, Doc.extension)) return allocator.dupe(u8, base);
    return std.fmt.allocPrint(allocator, "{s}{s}", .{ if (base.len > 0) base else "untitled", Doc.extension });
}

// ---- drawing ----------------------------------------------------------------------------

fn drawDocument(_: *anyopaque, handle: DocHandle) anyerror!void {
    const doc = docFrom(handle) orelse return;
    try view.draw(doc);
}

fn infobarEntries(_: *anyopaque, active_doc: ?DocHandle) []const sdk.infobar.Entry {
    const handle = active_doc orelse return &.{};
    if (handle.owner != &plugin) return &.{};
    const doc = docFrom(handle) orelse return &.{};
    const arena = sdk.host().arena();
    const d = &doc.ed.doc;
    const dim = std.fmt.allocPrint(arena, "{d}×{d} · frame {d}/{d}", .{ d.width, d.height, doc.ed.frame + 1, d.frames.items.len }) catch return &.{};
    const entries = arena.alloc(sdk.infobar.Entry, 1) catch return &.{};
    entries[0] = .{ .text = dim };
    return entries;
}

// ---- saving -----------------------------------------------------------------------------

fn closeDocument(_: *anyopaque, handle: DocHandle) void {
    (docFrom(handle) orelse return).deinit();
}
fn reloadDocument(_: *anyopaque, handle: DocHandle) anyerror!void {
    const doc = docFrom(handle) orelse return error.DocumentNotFound;
    try doc.reloadFromDisk();
}
fn isDirty(_: *anyopaque, handle: DocHandle) bool {
    const doc = docFrom(handle) orelse return false;
    return doc.ed.isDirty();
}
fn saveDocument(_: *anyopaque, handle: DocHandle) anyerror!void {
    const doc = docFrom(handle) orelse return;
    try doc.save();
}

/// A save's snapshot: the encoded file, taken on the UI thread (a document is small).
const Snapshot = struct { bytes: []u8, allocator: std.mem.Allocator };

fn documentSnapshot(_: *anyopaque, handle: DocHandle, _: []const u8, allocator: std.mem.Allocator) anyerror!*anyopaque {
    const doc = docFrom(handle) orelse return error.DocumentNotFound;
    const snap = try allocator.create(Snapshot);
    errdefer allocator.destroy(snap);
    snap.* = .{ .bytes = try doc.savedBytes(allocator), .allocator = allocator };
    return snap;
}
fn encodeSnapshot(_: *anyopaque, snapshot: *anyopaque, _: []const u8, allocator: std.mem.Allocator) anyerror![]u8 {
    const snap: *Snapshot = @ptrCast(@alignCast(snapshot));
    return allocator.dupe(u8, snap.bytes);
}
fn releaseSnapshot(_: *anyopaque, snapshot: *anyopaque) void {
    const snap: *Snapshot = @ptrCast(@alignCast(snapshot));
    snap.allocator.free(snap.bytes);
    snap.allocator.destroy(snap);
}
fn documentWritten(_: *anyopaque, handle: DocHandle, path: []const u8) anyerror!void {
    const doc = docFrom(handle) orelse return error.DocumentNotFound;
    try doc.written(path);
}
/// The file as it stands, for a copy that is not a save (a crash checkpoint, a restart).
fn documentBytes(_: *anyopaque, handle: DocHandle, _: []const u8, allocator: std.mem.Allocator) anyerror![]u8 {
    const doc = docFrom(handle) orelse return error.DocumentNotFound;
    return @import("glow").save(&doc.ed.doc, allocator);
}

// ---- commands ---------------------------------------------------------------------------

fn activeDoc() ?*Doc {
    const handle = sdk.host().activeDoc() orelse return null;
    if (handle.owner != &plugin) return null;
    return docFrom(handle);
}
fn anyActiveDoc(_: *anyopaque) bool {
    return activeDoc() != null;
}
fn cmdUndo(_: *anyopaque) anyerror!void {
    (activeDoc() orelse return).ed.undo();
    sdk.refresh();
}
fn cmdUndoEnabled(_: *anyopaque) bool {
    return (activeDoc() orelse return false).ed.canUndo();
}
fn cmdRedo(_: *anyopaque) anyerror!void {
    (activeDoc() orelse return).ed.redo();
    sdk.refresh();
}
fn cmdRedoEnabled(_: *anyopaque) bool {
    return (activeDoc() orelse return false).ed.canRedo();
}
fn cmdTogglePlayback(_: *anyopaque) anyerror!void {
    const doc = activeDoc() orelse return;
    doc.ed.playing = !doc.ed.playing;
    doc.ed.scrubbing = false;
    sdk.refresh();
}

fn docBuf(buf: *anyopaque) *Doc {
    return @ptrCast(@alignCast(buf));
}
pub fn docFrom(handle: DocHandle) ?*Doc {
    const st: *State = @ptrCast(@alignCast(plugin.state));
    return st.docById(handle.id);
}
pub fn docFromId(id: u64) ?*Doc {
    const st: *State = @ptrCast(@alignCast(plugin.state));
    return st.docById(id);
}
