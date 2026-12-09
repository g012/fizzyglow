//! A minimal PNG writer (RGBA8, stored deflate blocks): enough to get a render out to a file
//! without a dependency. The files are uncompressed; run them through any optimiser if size matters.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn encode(gpa: Allocator, rgba: []const u8, width: u32, height: u32) ![]u8 {
    std.debug.assert(rgba.len == @as(usize, width) * height * 4);
    const stride = @as(usize, width) * 4;
    const raw_len = (stride + 1) * height;
    const block_max = 65535;
    const blocks = @max((raw_len + block_max - 1) / block_max, 1);
    const idat_len = 2 + raw_len + blocks * 5 + 4;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, 8 + 25 + 12 + idat_len + 12);
    out.appendSliceAssumeCapacity(&.{ 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a });

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // RGBA
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    chunk(&out, "IHDR", &ihdr);

    // IDAT: zlib header, stored blocks over (filter byte + row) lines, adler32.
    const idat_start = out.items.len;
    out.appendNTimesAssumeCapacity(0, 8); // length + type, patched below
    out.appendSliceAssumeCapacity(&.{ 0x78, 0x01 });
    var adler_a: u32 = 1;
    var adler_b: u32 = 0;
    var written: usize = 0;
    var in_block: usize = 0;
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        const row = rgba[@as(usize, y) * stride ..][0..stride];
        var piece_index: usize = 0;
        while (piece_index < 2) : (piece_index += 1) {
            const filter = [_]u8{0};
            var piece: []const u8 = if (piece_index == 0) &filter else row;
            while (piece.len > 0) {
                if (in_block == 0) {
                    const remaining = raw_len - written;
                    const len: u16 = @intCast(@min(remaining, block_max));
                    out.appendAssumeCapacity(if (remaining <= block_max) 1 else 0);
                    var hdr: [4]u8 = undefined;
                    std.mem.writeInt(u16, hdr[0..2], len, .little);
                    std.mem.writeInt(u16, hdr[2..4], ~len, .little);
                    out.appendSliceAssumeCapacity(&hdr);
                    in_block = len;
                }
                const n = @min(piece.len, in_block);
                out.appendSliceAssumeCapacity(piece[0..n]);
                for (piece[0..n]) |byte| {
                    adler_a = (adler_a + byte) % 65521;
                    adler_b = (adler_b + adler_a) % 65521;
                }
                piece = piece[n..];
                in_block -= n;
                written += n;
            }
        }
    }
    var adler: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler, (adler_b << 16) | adler_a, .big);
    out.appendSliceAssumeCapacity(&adler);
    const data_len: u32 = @intCast(out.items.len - idat_start - 8);
    std.mem.writeInt(u32, out.items[idat_start..][0..4], data_len, .big);
    @memcpy(out.items[idat_start + 4 ..][0..4], "IDAT");
    var crc: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc, std.hash.Crc32.hash(out.items[idat_start + 4 ..]), .big);
    out.appendSliceAssumeCapacity(&crc);

    chunk(&out, "IEND", &.{});
    return out.toOwnedSlice(gpa);
}

fn chunk(out: *std.ArrayList(u8), tag: *const [4]u8, data: []const u8) void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(data.len), .big);
    out.appendSliceAssumeCapacity(&len);
    const start = out.items.len;
    out.appendSliceAssumeCapacity(tag);
    out.appendSliceAssumeCapacity(data);
    var crc: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc, std.hash.Crc32.hash(out.items[start..]), .big);
    out.appendSliceAssumeCapacity(&crc);
}
