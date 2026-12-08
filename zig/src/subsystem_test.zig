const std = @import("std");
const mailbox = @import("mailbox.zig");
const Buffer = @import("runtime/buffer.zig").Buffer;
const Pool = @import("runtime/buffer.zig").Pool;
const HandleTable = @import("runtime/handles.zig").HandleTable;
const codec = @import("runtime/codec.zig");
const CancellationToken = @import("runtime/cancellation.zig").CancellationToken;

test "nested signed union optional arrays preserve their values across calls" {
    const Mode = enum(i7) { cold = -57, warm = 37 };
    const Status = enum(u13) { none = 0, high = 8191 };
    const Choice = union(enum(i20)) {
        nil = -500000,
        nested: ?[2]?Mode = 500000,
        direct: Status = -1,
    };
    const Wrap = struct { choice: ?[2]?Choice, array: [2][1]?Mode };
    const input: Wrap = .{
        .choice = .{ .{ .nested = .{ .cold, null } }, .{ .direct = .high } },
        .array = .{ .{.warm}, .{null} },
    };
    var writer: codec.Writer = .{ .allocator = std.testing.allocator, .max_bytes = 64 };
    defer writer.deinit();
    try writer.encode(input);
    try std.testing.expectEqualSlices(u8, &.{
        1,    1,    0x20, 0xa1, 7,    0,    1, 1,    0xc7, 0, 1,
        0xff, 0xff, 0xff, 0xff, 0xff, 0x1f, 1, 0x25, 0,
    }, writer.bytes.items);
    var reader: codec.Reader = .{ .bytes = writer.bytes.items };
    try std.testing.expectEqualDeep(input, try reader.decode(Wrap));
    try reader.finish();
}

test "fixed arrays use bounded runtime loops and reconstruct sentinels" {
    var writer: codec.Writer = .{ .allocator = std.testing.allocator, .max_bytes = 4096 };
    defer writer.deinit();
    const values = [_]u8{7} ** 4096;
    try writer.encode(values);
    var reader: codec.Reader = .{ .bytes = writer.bytes.items };
    const decoded = try reader.decode(@TypeOf(values));
    try reader.finish();
    try std.testing.expectEqualSlices(u8, &values, &decoded);

    var terminated: codec.Reader = .{ .bytes = &.{ 1, 2 } };
    const with_sentinel = try terminated.decode([2:99]u8);
    try terminated.finish();
    try std.testing.expectEqual(@as(u8, 99), with_sentinel[2]);
    var empty: codec.Reader = .{ .bytes = &.{} };
    const empty_sentinel = try empty.decode([0:42]u8);
    try std.testing.expectEqual(@as(u8, 42), empty_sentinel[0]);
}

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

test "codec round trips optional values and fixed arrays without lengths" {
    var writer: codec.Writer = .{ .allocator = std.testing.allocator, .max_bytes = 32 };
    defer writer.deinit();
    try writer.encode(@as(?u16, 513));
    try writer.encode([_]u8{ 4, 5, 6 });
    var reader: codec.Reader = .{ .bytes = writer.bytes.items };
    try std.testing.expectEqual(@as(?u16, 513), try reader.decode(?u16));
    try std.testing.expectEqual([_]u8{ 4, 5, 6 }, try reader.decode([3]u8));
    try reader.finish();

    var absent = codec.Reader{ .bytes = &.{0} };
    try std.testing.expectEqual(@as(?u16, null), try absent.decode(?u16));
    try absent.finish();
    var invalid = codec.Reader{ .bytes = &.{2} };
    try std.testing.expectError(error.InvalidBoolean, invalid.decode(?u8));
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
