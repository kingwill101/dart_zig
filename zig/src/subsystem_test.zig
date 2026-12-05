const std = @import("std");
const mailbox = @import("mailbox.zig");
const Buffer = @import("runtime/buffer.zig").Buffer;
const Pool = @import("runtime/buffer.zig").Pool;
const HandleTable = @import("runtime/handles.zig").HandleTable;
const codec = @import("runtime/codec.zig");
const CancellationToken = @import("runtime/cancellation.zig").CancellationToken;

test "mailbox enforces count and byte bounds and preserves FIFO through removal" {
    var queue = try mailbox.Mailbox.init(std.testing.allocator, 3, 5);
    defer queue.deinit();
    try queue.put(1, .request, "abc");
    try queue.put(2, .request, "de");
    try std.testing.expectError(error.Full, queue.put(3, .request, "x"));
    var first = queue.take().?;
    defer first.deinit();
    try std.testing.expectEqual(@as(u64, 1), first.id);
    try queue.put(3, .request, "xy");
    queue.remove(2);
    var last = queue.take().?;
    defer last.deinit();
    try std.testing.expectEqual(@as(u64, 3), last.id);
    try std.testing.expectEqualSlices(u8, "xy", last.bytes);
    try std.testing.expect(queue.take() == null);

    var count_limited = try mailbox.Mailbox.init(std.testing.allocator, 1, 16);
    defer count_limited.deinit();
    try count_limited.put(1, .request, "");
    try std.testing.expectError(error.Full, count_limited.put(2, .request, ""));
}

test "buffer retain and pool close preserve leased storage and accounting" {
    const before_buffers = @import("runtime/buffer.zig").live_buffers.load(.monotonic);
    const before_bytes = @import("runtime/buffer.zig").live_bytes.load(.monotonic);
    var buffer = try Buffer.copy(std.testing.allocator, "retained");
    buffer.retain();
    buffer.release();
    try std.testing.expectEqualSlices(u8, "retained", buffer.bytes);
    buffer.release();
    try std.testing.expectEqual(before_buffers, @import("runtime/buffer.zig").live_buffers.load(.monotonic));
    try std.testing.expectEqual(before_bytes, @import("runtime/buffer.zig").live_bytes.load(.monotonic));

    const pool = try Pool.create(std.testing.allocator, 1, 16);
    const leased = try pool.copy("lease");
    leased.retain();
    leased.release();
    pool.close();
    try std.testing.expectEqualSlices(u8, "lease", leased.bytes);
    leased.release();
    try std.testing.expectEqual(before_buffers, @import("runtime/buffer.zig").live_buffers.load(.monotonic));
    try std.testing.expectEqual(before_bytes, @import("runtime/buffer.zig").live_bytes.load(.monotonic));
}

test "handle generations reject stale IDs and leases defer destruction" {
    const State = struct {
        var destroyed: usize = 0;
        fn destroy(_: usize) void {
            destroyed += 1;
        }
    };
    State.destroyed = 0;
    var table = try HandleTable(usize, State.destroy).init(std.testing.allocator, 1);
    defer table.deinit();
    const old = try table.insert(7);
    var lease = try table.acquire(old);
    try table.remove(old);
    try std.testing.expectError(error.StaleHandle, table.acquire(old));
    try std.testing.expectEqual(@as(usize, 0), State.destroyed);
    lease.release();
    try std.testing.expectEqual(@as(usize, 1), State.destroyed);
    const fresh = try table.insert(8);
    try std.testing.expect(old != fresh);
    try std.testing.expectError(error.StaleHandle, table.remove(old));
    try table.remove(fresh);
    try std.testing.expectEqual(@as(usize, 2), State.destroyed);
}

test "codec rejects invalid booleans UTF-8 truncation and trailing bytes" {
    var writer: codec.Writer = .{ .allocator = std.testing.allocator, .max_bytes = 32 };
    defer writer.deinit();
    try writer.encode(@as(i32, -17));
    try writer.encode(true);
    try writer.string("hello");
    var reader: codec.Reader = .{ .bytes = writer.bytes.items };
    try std.testing.expectEqual(@as(i32, -17), try reader.decode(i32));
    try std.testing.expect(try reader.decode(bool));
    try std.testing.expectEqualStrings("hello", try reader.string());
    try reader.finish();
    var invalid_bool = codec.Reader{ .bytes = &.{2} };
    try std.testing.expectError(error.InvalidBoolean, invalid_bool.boolean());
    var truncated = codec.Reader{ .bytes = &.{ 0, 0 } };
    try std.testing.expectError(error.Truncated, truncated.blob());
    var trailing = codec.Reader{ .bytes = &.{ 1, 2 } };
    _ = try trailing.int(u8);
    try std.testing.expectError(error.TrailingBytes, trailing.finish());
    var invalid_utf8_writer: codec.Writer = .{ .allocator = std.testing.allocator, .max_bytes = 8 };
    defer invalid_utf8_writer.deinit();
    try std.testing.expectError(error.InvalidUtf8, invalid_utf8_writer.string(&.{0xff}));
}

test "cancellation checks local parent and deadline state" {
    var parent: CancellationToken = .{};
    var child: CancellationToken = .{ .parent = &parent, .deadline_ns = 10 };
    try child.check(9);
    try std.testing.expectError(error.DeadlineExceeded, child.check(10));
    child.deadline_ns = null;
    parent.cancel();
    try std.testing.expectError(error.Cancelled, child.check(0));
    var local: CancellationToken = .{};
    try local.check(0);
    local.cancel();
    try std.testing.expectError(error.Cancelled, local.check(0));
}
