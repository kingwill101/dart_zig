const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Context = @import("runtime.zig").Context;
const events = @import("events.zig");
const protocol = @import("protocol.zig");
const frames = @import("frame.zig");
const codec = @import("codec.zig");
const Clock = @import("event.zig").Clock;

const declared = events.define(.{ .progress = protocol.signal(u8) });
fn dispatch(context: *Context, _: frames.Kind, _: u32, _: []const u8) !void {
    try context.complete(&.{});
}
fn wake(_: i64) bool {
    return true;
}
fn failedWake(_: i64) bool {
    return false;
}
fn create(wake_fn: *const fn (i64) bool) !*Runtime {
    return Runtime.create(std.testing.allocator, 1, .{ .messages = 1, .bytes = 16, .tasks = 1, .wake = wake_fn }, dispatch, null);
}

test "owned sender preserves envelope bounds and survives runtime destruction" {
    const runtime = try create(wake);
    var destroyed = false;
    defer if (!destroyed) runtime.destroy();
    var original = try runtime.sender(declared.progress);
    defer original.deinit();
    var retained = try original.retain();
    defer retained.deinit();
    original.deinit();
    original.deinit();
    try std.testing.expectError(error.Closed, original.emit(1));
    try retained.emitWithAttachment(7, &.{9});
    try std.testing.expectError(error.Full, retained.emit(8));
    try std.testing.expectError(error.TooLarge, retained.emitWithAttachment(1, &([_]u8{0} ** 32)));
    {
        var output: [1]frames.Descriptor = undefined;
        try std.testing.expectEqual(@as(usize, 1), runtime.poll(&output));
        const frame = output[0];
        defer frame.owner.release();
        try std.testing.expectEqual(declared.progress.id, frame.route);
        var reader: codec.Reader = .{ .bytes = frame.data[0..frame.length] };
        try std.testing.expectEqualSlices(u8, &.{7}, try reader.blob());
        try std.testing.expectEqualSlices(u8, &.{9}, try reader.blob());
        try reader.finish();
    }
    try retained.emit(8);
    runtime.stop();
    try std.testing.expectError(error.Closed, retained.emit(9));
    try std.testing.expectError(error.Closed, runtime.sender(declared.progress));
    runtime.destroy();
    destroyed = true;
    try std.testing.expectError(error.Closed, retained.emit(10));
    var still_owned = try retained.retain();
    defer still_owned.deinit();
    try std.testing.expectError(error.Closed, still_owned.emit(11));
}

test "failed Dart wake does not deadlock an owned sender" {
    const runtime = try create(failedWake);
    defer runtime.destroy();
    var sender = try runtime.sender(declared.progress);
    defer sender.deinit();
    // Queue admission succeeds even if the wake discovers a closed port.
    try sender.emit(7);
    try std.testing.expect(runtime.stopping.load(.acquire));
    try std.testing.expectError(error.Closed, sender.emit(8));
}

const Producer = struct {
    started: std.atomic.Value(bool) = .init(false),
    closed: std.atomic.Value(bool) = .init(false),
    failed: std.atomic.Value(bool) = .init(false),

    fn run(self: *@This(), owner: events.Sender(u8)) void {
        var sender = owner;
        defer sender.deinit();
        while (true) {
            sender.emit(7) catch |err| switch (err) {
                error.Full => {},
                error.Closed => {
                    self.closed.store(true, .release);
                    return;
                },
                else => {
                    self.failed.store(true, .release);
                    self.started.store(true, .release);
                    return;
                },
            };
            self.started.store(true, .release);
            std.Thread.yield() catch {};
        }
    }
};

test "runtime destruction detaches an active external producer" {
    const runtime = try create(wake);
    var destroyed = false;
    defer if (!destroyed) runtime.destroy();
    var sender = try runtime.sender(declared.progress);
    var producer: Producer = .{};
    const thread = std.Thread.spawn(.{}, Producer.run, .{ &producer, sender }) catch |err| {
        sender.deinit();
        return err;
    };
    // Ownership of sender was moved into the thread.
    defer {
        if (!destroyed) {
            runtime.destroy();
            destroyed = true;
        }
        thread.join();
    }
    const clock = try Clock.init();
    while (!producer.started.load(.acquire)) {
        if (clock.monotonicNs() > 2 * std.time.ns_per_s) return error.TimedOut;
        std.Thread.yield() catch {};
    }
    runtime.destroy();
    destroyed = true;
    // Runtime shutdown does not join/own the producer; the producer owns its gate.
    const wait = try Clock.init();
    while (!producer.closed.load(.acquire) and !producer.failed.load(.acquire)) {
        if (wait.monotonicNs() > 2 * std.time.ns_per_s) return error.TimedOut;
        std.Thread.yield() catch {};
    }
    try std.testing.expect(producer.closed.load(.acquire));
    try std.testing.expect(!producer.failed.load(.acquire));
}
