const std = @import("std");
const Gate = @import("sender.zig").Gate;
const Clock = @import("event.zig").Clock;

const Fake = struct {
    stopped: bool = false,
    calls: usize = 0,
    reads: usize = 0,
    blocked: bool = false,
    entered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    proceed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    delivery_done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};

fn deliver(raw: *anyopaque, _: u32, _: []const u8) anyerror!void {
    const fake: *Fake = @ptrCast(@alignCast(raw));
    fake.calls += 1;
    defer fake.delivery_done.store(true, .release);
    if (fake.blocked) {
        fake.entered.store(true, .release);
        while (!fake.proceed.load(.acquire)) std.atomic.spinLoopHint();
    }
    return error.Full;
}

fn stopped(raw: *anyopaque) bool {
    const fake: *Fake = @ptrCast(@alignCast(raw));
    fake.reads += 1;
    return fake.stopped;
}

fn make(allocator: std.mem.Allocator, fake: *Fake, max: usize) !*Gate {
    return Gate.create(allocator, fake, max, deliver, stopped);
}

test "references retain and free the gate" {
    var fake = Fake{};
    const gate = try make(std.testing.allocator, &fake, 8);
    gate.retain();
    gate.release();
    try gate.checkOpen();
    gate.release();
}

test "closed, stopped, size limits and delivery errors" {
    var fake = Fake{};
    const gate = try make(std.testing.allocator, &fake, 2);
    defer gate.release();

    try std.testing.expectError(error.TooLarge, gate.send(1, "abc"));
    try std.testing.expectError(error.Full, gate.send(1, "ab"));
    try std.testing.expectEqual(@as(usize, 1), fake.calls);
    fake.stopped = true;
    try std.testing.expectError(error.Closed, gate.checkOpen());
    try std.testing.expectError(error.Closed, gate.send(1, ""));
    fake.stopped = false;
    gate.detach();
    const reads = fake.reads;
    try std.testing.expectError(error.Closed, gate.send(1, ""));
    try std.testing.expectError(error.Closed, gate.checkOpen());
    try std.testing.expectEqual(reads, fake.reads);
}

const Race = struct {
    gate: *Gate,
    fake: *Fake,
    detaching_started: std.atomic.Value(bool) = .init(false),
    detached: std.atomic.Value(bool) = .init(false),
    returned_early: std.atomic.Value(bool) = .init(false),
    fn sending(self: *@This()) void {
        _ = self.gate.send(0, "") catch {};
    }
    fn detaching(self: *@This()) void {
        self.detaching_started.store(true, .release);
        self.gate.detach();
        if (!self.fake.delivery_done.load(.acquire)) self.returned_early.store(true, .release);
        self.detached.store(true, .release);
    }
};

test "detach waits for in-flight delivery and blocks later calls" {
    var fake = Fake{ .blocked = true };
    const gate = try make(std.testing.allocator, &fake, 8);
    defer gate.release();
    var race = Race{ .gate = gate, .fake = &fake };
    {
        const send_thread = try std.Thread.spawn(.{}, Race.sending, .{&race});
        defer {
            fake.proceed.store(true, .release);
            send_thread.join();
        }
        const clock = try Clock.init();
        while (!fake.entered.load(.acquire)) {
            if (clock.monotonicNs() > 2 * std.time.ns_per_s) return error.TimedOut;
            std.Thread.yield() catch {};
        }
        const detach_thread = try std.Thread.spawn(.{}, Race.detaching, .{&race});
        // Ensure a failure also releases the blocked delivery before joining.
        defer {
            fake.proceed.store(true, .release);
            detach_thread.join();
        }
        while (!race.detaching_started.load(.acquire)) {
            if (clock.monotonicNs() > 2 * std.time.ns_per_s) return error.TimedOut;
            std.Thread.yield() catch {};
        }
        // Keep delivery blocked while the detacher has a chance to run.
        // A lock-free detach mutant completes here and records returned_early.
        const blocked = try Clock.init();
        while (!race.detached.load(.acquire) and blocked.monotonicNs() < 250 * std.time.ns_per_ms) {
            std.Thread.yield() catch {};
        }
        fake.proceed.store(true, .release);
    }
    try std.testing.expectError(error.Closed, gate.send(0, ""));
    try std.testing.expectEqual(@as(usize, 1), fake.calls);
    try std.testing.expect(!race.returned_early.load(.acquire));
}
