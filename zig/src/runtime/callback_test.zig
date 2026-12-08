const std = @import("std");
const callbacks = @import("callbacks.zig");

const State = struct {
    var releases: usize = 0;
    pub fn deinit(_: *@This()) void {
        releases += 1;
    }
};
const FakeRuntime = struct {
    buffers: struct { allocator: std.mem.Allocator } = .{ .allocator = std.testing.allocator },
    output: struct { max_bytes: usize } = .{ .max_bytes = 64 },
};
const FullContext = struct {
    runtime: *FakeRuntime,
    pub fn deferCallback(_: *@This(), _: u32, _: []const u8, _: *anyopaque, _: anytype, _: anytype) !void {
        return error.Full;
    }
    pub fn hasDeferredCallback(_: *@This()) bool {
        return false;
    }
    pub fn complete(_: *@This(), _: []const u8) !void {}
};
fn finish(_: *FullContext, _: State, reply: u8) u8 {
    return reply;
}

test "typed callback failure frees wrapper but leaves state owned by caller" {
    State.releases = 0;
    var runtime: FakeRuntime = .{};
    var context: FullContext = .{ .runtime = &runtime };
    const callback: callbacks.Callback(u8, u8) = .{ .id = 1 };
    var state: State = .{};
    try std.testing.expectError(error.Full, callback.then(&context, 7, state, finish));
    try std.testing.expectEqual(@as(usize, 0), State.releases);
    state.deinit();
    try std.testing.expectEqual(@as(usize, 1), State.releases);
    // std.testing.allocator also verifies the intermediate Pending allocation is freed.
}
