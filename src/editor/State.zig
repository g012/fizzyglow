//! Plugin-wide state: the registry of open documents.
const std = @import("std");
const Doc = @import("Doc.zig");

const State = @This();

docs: std.AutoArrayHashMapUnmanaged(u64, Doc) = .empty,

pub fn deinit(self: *State, allocator: std.mem.Allocator) void {
    for (self.docs.values()) |*doc| doc.deinit();
    self.docs.deinit(allocator);
}

pub fn docById(self: *State, id: u64) ?*Doc {
    return self.docs.getPtr(id);
}

pub fn docByPath(self: *State, path: []const u8) ?*Doc {
    for (self.docs.values()) |*doc| {
        if (std.mem.eql(u8, doc.path, path)) return doc;
    }
    return null;
}
