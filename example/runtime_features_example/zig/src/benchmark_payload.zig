const std = @import("std");

/// One immutable source per trial, outside the measured delivery interval.
pub fn create(allocator: std.mem.Allocator, size: usize) ![]u8 {
    if (size == 0 or size > 16 * 1024 * 1024) return error.InvalidSize;
    const bytes = try allocator.alloc(u8, size);
    for (bytes, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 17);
    return bytes;
}
