const std = @import("std");
const Runtime = @import("runtime.zig").Runtime;
const Context = @import("runtime.zig").Context;
const Event = @import("event.zig").Event;
const Clock = @import("event.zig").Clock;
const Mutex = @import("../mutex.zig").Mutex;
const frames = @import("frame.zig");
const handlers = @import("handlers.zig");
const typed_events = @import("events.zig");
const protocol = @import("protocol.zig");
const codec = @import("codec.zig");
const objects = @import("objects.zig");

// Zig 0.15's aggregate test discovery otherwise enters Runtime's recursive
// Dispatch/Context type resolution from the object fixture in the wrong order.
// Resolve the public context layout before instantiating those test fixtures.
comptime {
    _ = @sizeOf(Context);
}

const ObjectState = struct {
    release: Event,
    entered: std.atomic.Value(bool) = .init(false),
    destroyed: std.atomic.Value(u32) = .init(0),
};
const ObjectApi = struct {
    pub const objects = .{ .Resource = Resource };
    const Resource = struct {
        state: *ObjectState,
        pub fn init(context: *Context) @This() {
            return .{ .state = @ptrCast(@alignCast(context.runtime.application.?)) };
        }
        pub fn deinit(self: *@This()) void {
            _ = self.state.destroyed.fetchAdd(1, .seq_cst);
        }
        pub fn block(self: *@This()) u8 {
            self.state.entered.store(true, .release);
            self.state.release.wait();
            return 42;
        }
    };
};
fn dispatchObjects(context: *Context, kind: frames.Kind, route: u32, bytes: []const u8) anyerror!void {
    try handlers.dispatch(ObjectApi, std.testing.allocator, context, kind, route, bytes);
}

test "object identity encoding failure destroys the unpublished object and frees its slot" {
    var state: ObjectState = .{ .release = try Event.init() };
    defer state.release.deinit();
    const runtime = try Runtime.create(std.testing.allocator, 1, .{
        .messages = 8,
        .bytes = 8,
        .tasks = 8,
        .wake = wake,
        .object_capacity = 1,
    }, dispatchObjects, &state);
    defer runtime.destroy();
    for (0..2) |index| {
        _ = try runtime.submit(objects.route("Resource", "init"), .call, &.{}, 0);
        try waitForOutput(runtime, 1);
        const response = try next(runtime);
        defer response.owner.release();
        try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), response.kind);
        try std.testing.expectEqualStrings("TooLarge", response.data[0..response.length]);
        try std.testing.expectEqual(@as(u32, @intCast(index + 1)), state.destroyed.load(.acquire));
    }
}

test "object close removes admission but an executing method keeps its lease" {
    var state: ObjectState = .{ .release = try Event.init() };
    defer state.release.deinit();
    const runtime = try Runtime.create(std.testing.allocator, 1, .{
        .messages = 8,
        .bytes = 256,
        .tasks = 8,
        .workers = 2,
        .wake = wake,
        .object_capacity = 1,
    }, dispatchObjects, &state);
    defer runtime.destroy();
    // An assertion failure must still unblock the worker before destroy joins it.
    defer state.release.signal();
    _ = try runtime.submit(objects.route("Resource", "init"), .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const created = try next(runtime);
    defer created.owner.release();
    const identity = created.data[0..created.length];
    _ = try runtime.submit(objects.route("Resource", "block"), .call, identity, 0);
    const clock = try Clock.init();
    while (!state.entered.load(.acquire)) {
        if (clock.monotonicNs() > 5 * std.time.ns_per_s) return error.Timeout;
        std.Thread.yield() catch {};
    }
    _ = try runtime.submit(objects.route("Resource", "close"), .call, identity, 0);
    try waitForOutput(runtime, 1);
    const closed = try next(runtime);
    defer closed.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.result)), closed.kind);
    try std.testing.expectEqual(@as(u32, 0), state.destroyed.load(.acquire));
    state.release.signal();
    try waitForOutput(runtime, 1);
    const result = try next(runtime);
    defer result.owner.release();
    try std.testing.expectEqualSlices(u8, &.{42}, result.data[0..result.length]);
    try std.testing.expectEqual(@as(u32, 1), state.destroyed.load(.acquire));
}

const TypedApi = struct {
    pub const dart_zig_options = .{ .exclude = .{"debugHelper"} };
    pub const events = typed_events.define(.{
        .notification = protocol.signal(u8),
        .current = protocol.state(bool),
    });
    pub fn publish(context: *Context, value: u8) !void {
        try context.emit(events.notification, value);
        try context.emitWithAttachment(events.current, true, "bytes");
    }
    pub fn health() bool {
        return true;
    }
    pub fn debugHelper(_: anytype) void {}
    pub fn noop() void {}
    pub fn fail() !void {
        return error.Deliberate;
    }
    pub fn contextual(context: *Context) !bool {
        try context.check();
        return true;
    }
    pub fn scalar(value: u8) u8 {
        return value;
    }
    pub fn explicitEmpty(_: void) void {}
    pub fn values() Iterator {
        return .{};
    }
    pub const Iterator = struct {
        pub const Item = u8;
        sent: bool = false,
        pub fn next(self: *Iterator) !?Item {
            if (self.sent) return null;
            self.sent = true;
            return 42;
        }
    };
};

const MultiApi = struct {
    pub fn add(a: i64, b: i64) i64 {
        return a + b;
    }
    pub fn subtract(_: *Context, a: i64, b: i64) i64 {
        return a - b;
    }
    pub fn failAdd(a: i64, b: i64) !i64 {
        if (a < b) return error.Deliberate;
        return a + b;
    }
    pub fn stream(a: i64, b: i64) MultiIterator {
        return .{ .value = a + b };
    }
    pub const MultiIterator = struct {
        value: i64,
        sent: bool = false,
        pub const Item = i64;
        pub fn next(self: *@This()) !?i64 {
            if (self.sent) return null;
            self.sent = true;
            return self.value;
        }
    };
};

fn dispatchMulti(context: *Context, kind: frames.Kind, route: u32, bytes: []const u8) !void {
    try handlers.dispatch(MultiApi, std.testing.allocator, context, kind, route, bytes);
}

fn createMulti() !*Runtime {
    return Runtime.create(std.testing.allocator, 1, .{ .messages = 8, .bytes = 1024, .tasks = 8, .wake = wake }, dispatchMulti, null);
}

test "typed multi-argument handlers preserve order context and errors" {
    const runtime = try createMulti();
    defer runtime.destroy();
    var writer: codec.Writer = .{ .allocator = std.testing.allocator, .max_bytes = 64 };
    defer writer.deinit();
    try writer.encode(@as(i64, 20));
    try writer.encode(@as(i64, 22));

    _ = try runtime.submit(handlers.routeId("add"), .call, writer.bytes.items, 0);
    try waitForOutput(runtime, 1);
    const added = try next(runtime);
    defer added.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.result)), added.kind);
    var result: codec.Reader = .{ .bytes = added.data[0..added.length] };
    try std.testing.expectEqual(@as(i64, 42), try result.decode(i64));
    try result.finish();

    _ = try runtime.submit(handlers.routeId("subtract"), .call, writer.bytes.items, 0);
    try waitForOutput(runtime, 1);
    const subtracted = try next(runtime);
    defer subtracted.owner.release();
    var difference: codec.Reader = .{ .bytes = subtracted.data[0..subtracted.length] };
    try std.testing.expectEqual(@as(i64, -2), try difference.decode(i64));
    try difference.finish();

    _ = try runtime.submit(handlers.routeId("failAdd"), .call, writer.bytes.items, 0);
    try waitForOutput(runtime, 1);
    const failed = try next(runtime);
    defer failed.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), failed.kind);

    _ = try writer.encode(@as(i64, 1));
    _ = try runtime.submit(handlers.routeId("add"), .call, writer.bytes.items, 0);
    try waitForOutput(runtime, 1);
    const trailing = try next(runtime);
    defer trailing.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), trailing.kind);
}

test "typed multi-argument streams use the same positional request encoding" {
    const runtime = try createMulti();
    defer runtime.destroy();
    var writer: codec.Writer = .{ .allocator = std.testing.allocator, .max_bytes = 64 };
    defer writer.deinit();
    try writer.encode(@as(i64, 4));
    try writer.encode(@as(i64, 5));
    const stream_id = try runtime.submit(handlers.routeId("stream"), .stream_start, writer.bytes.items, 0);
    try runtime.grant(stream_id);
    try waitForOutput(runtime, 1);
    const item = try next(runtime);
    defer item.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.stream_item)), item.kind);
    var decoded: codec.Reader = .{ .bytes = item.data[0..item.length] };
    try std.testing.expectEqual(@as(i64, 9), try decoded.decode(i64));
    try decoded.finish();
}

test "typed multi-argument handlers reject truncated requests" {
    const runtime = try createMulti();
    defer runtime.destroy();
    var writer: codec.Writer = .{ .allocator = std.testing.allocator, .max_bytes = 64 };
    defer writer.deinit();
    try writer.encode(@as(i64, 20));
    _ = try runtime.submit(handlers.routeId("add"), .call, writer.bytes.items, 0);
    try waitForOutput(runtime, 1);
    const malformed = try next(runtime);
    defer malformed.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), malformed.kind);
}

fn dispatchTyped(context: *Context, kind: frames.Kind, route: u32, bytes: []const u8) !void {
    try handlers.dispatch(TypedApi, std.testing.allocator, context, kind, route, bytes);
}

// Keep the factory return type explicit, as with create() below. Zig 0.15 can
// otherwise resolve Runtime -> Dispatch -> Context cyclically at the test site.
fn createTyped() !*Runtime {
    return Runtime.create(std.testing.allocator, 1, .{ .messages = 8, .bytes = 1024, .tasks = 8, .wake = wake }, dispatchTyped, null);
}

test "context event methods preserve routing and the attachment envelope" {
    const runtime = try createTyped();
    defer runtime.destroy();
    _ = try runtime.submit(handlers.routeId("publish"), .call, &.{42}, 0);
    try waitForOutput(runtime, 3);
    const notification = try next(runtime);
    defer notification.owner.release();
    try std.testing.expectEqual(TypedApi.events.notification.id, notification.route);
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.signal)), notification.kind);
    var notice: codec.Reader = .{ .bytes = notification.data[0..notification.length] };
    try std.testing.expectEqualSlices(u8, &.{42}, try notice.blob());
    try std.testing.expectEqual(@as(usize, 0), (try notice.blob()).len);
    try notice.finish();
    const current = try next(runtime);
    defer current.owner.release();
    try std.testing.expectEqual(TypedApi.events.current.id, current.route);
    var state: codec.Reader = .{ .bytes = current.data[0..current.length] };
    try std.testing.expectEqualSlices(u8, &.{1}, try state.blob());
    try std.testing.expectEqualStrings("bytes", try state.blob());
    try state.finish();
    const result = try next(runtime);
    defer result.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.result)), result.kind);
}

test "typed handlers support plain returns zero inputs context and streams" {
    const runtime = try createTyped();
    defer runtime.destroy();
    inline for (.{ "health", "contextual", "noop", "explicitEmpty", "scalar", "fail" }) |name| {
        const bytes: []const u8 = if (comptime std.mem.eql(u8, name, "scalar")) &.{42} else &.{};
        _ = try runtime.submit(handlers.routeId(name), .call, bytes, 0);
        try waitForOutput(runtime, 1);
        const frame = try next(runtime);
        defer frame.owner.release();
        if (comptime std.mem.eql(u8, name, "fail")) {
            try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), frame.kind);
        } else {
            try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.result)), frame.kind);
            if (comptime std.mem.eql(u8, name, "health") or std.mem.eql(u8, name, "contextual")) {
                try std.testing.expectEqualSlices(u8, &.{1}, frame.data[0..frame.length]);
            } else if (comptime std.mem.eql(u8, name, "scalar")) {
                try std.testing.expectEqualSlices(u8, &.{42}, frame.data[0..frame.length]);
            } else try std.testing.expectEqual(@as(usize, 0), frame.length);
        }
    }
    _ = try runtime.submit(handlers.routeId("health"), .call, &.{99}, 0);
    try waitForOutput(runtime, 1);
    const invalid = try next(runtime);
    defer invalid.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), invalid.kind);
    const stream = try runtime.submit(handlers.routeId("values"), .stream_start, &.{}, 0);
    try runtime.grant(stream);
    try waitForOutput(runtime, 1);
    const item = try next(runtime);
    defer item.owner.release();
    try std.testing.expectEqualSlices(u8, &.{42}, item.data[0..item.length]);
    try runtime.grant(stream);
    try waitForOutput(runtime, 1);
    const end = try next(runtime);
    defer end.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.stream_end)), end.kind);
}

test "excluded generic helpers are not dispatched and valid handlers remain available" {
    const runtime = try createTyped();
    defer runtime.destroy();
    try std.testing.expect(handlers.isExcluded(TypedApi, "debugHelper"));
    _ = try runtime.submit(handlers.routeId("debugHelper"), .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const excluded = try next(runtime);
    defer excluded.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), excluded.kind);
    _ = try runtime.submit(handlers.routeId("health"), .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const health = try next(runtime);
    defer health.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.result)), health.kind);
    try std.testing.expectEqualSlices(u8, &.{1}, health.data[0..health.length]);
}

fn wake(_: i64) bool {
    return true;
}

fn dispatch(context: *Context, _: frames.Kind, route: u32, _: []const u8) !void {
    switch (route) {
        1 => try context.complete("ok"),
        2 => {
            const state = try context.runtime.allocator.create(Stream);
            state.* = .{};
            try context.deferStream(state, Stream.resumeStream, Stream.release);
        },
        3 => try context.item("item"),
        4 => {
            try context.signal(99, "a");
            try context.signal(99, "b");
            try context.signal(99, "c");
            try context.complete("ok");
        },
        else => return error.UnknownOperation,
    }
}

const Stream = struct {
    sent: bool = false,

    fn resumeStream(context: *Context, pointer: *anyopaque) !void {
        const self: *Stream = @ptrCast(@alignCast(pointer));
        if (self.sent) return context.end();
        try context.item("item");
        self.sent = true;
    }

    fn release(pointer: *anyopaque) void {
        const self: *Stream = @ptrCast(@alignCast(pointer));
        std.testing.allocator.destroy(self);
    }
};

var callback_releases: std.atomic.Value(u32) = .init(0);
var callback_resumes: std.atomic.Value(u32) = .init(0);
var callback_dispatches: std.atomic.Value(u32) = .init(0);
const CallbackState = struct { stage: u8 = 0 };

fn releaseCallback(pointer: *anyopaque) void {
    const state: *CallbackState = @ptrCast(@alignCast(pointer));
    std.testing.allocator.destroy(state);
    _ = callback_releases.fetchAdd(1, .seq_cst);
}

fn resumeCallback(context: *Context, pointer: *anyopaque, bytes: []const u8) !void {
    const state: *CallbackState = @ptrCast(@alignCast(pointer));
    _ = callback_resumes.fetchAdd(1, .seq_cst);
    if (state.stage == 0) {
        try std.testing.expectEqualSlices(u8, "one", bytes);
        const next_state = try std.testing.allocator.create(CallbackState);
        errdefer std.testing.allocator.destroy(next_state);
        next_state.* = .{ .stage = 1 };
        try context.deferCallback(22, "second", next_state, resumeCallback, releaseCallback);
    } else {
        try std.testing.expectEqualSlices(u8, "two", bytes);
        try context.complete("done");
    }
}

fn dispatchCallback(context: *Context, _: frames.Kind, route: u32, _: []const u8) !void {
    if (route == 10) return context.complete("barrier");
    _ = callback_dispatches.fetchAdd(1, .seq_cst);
    const state = try std.testing.allocator.create(CallbackState);
    errdefer std.testing.allocator.destroy(state);
    state.* = .{};
    try context.deferCallback(11, "first", state, resumeCallback, releaseCallback);
}

test "deferred callback replies chain and release each transferred state once" {
    callback_releases.store(0, .seq_cst);
    callback_resumes.store(0, .seq_cst);
    const runtime = try Runtime.create(std.testing.allocator, 1, .{ .messages = 8, .bytes = 64, .tasks = 4, .wake = wake }, dispatchCallback, null);
    defer runtime.destroy();
    const id = try runtime.submit(9, .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const first = try next(runtime);
    defer first.owner.release();
    try std.testing.expectEqual(@as(u32, 11), first.route);
    // A misrouted error reply must not consume the awaited continuation.
    try runtime.callbackReply(id, 99, 1, "wrong callback");
    try runtime.callbackReply(id, 11, 0, "one");
    try waitForOutput(runtime, 1);
    const second = try next(runtime);
    defer second.owner.release();
    try std.testing.expectEqual(@as(u32, 22), second.route);
    try runtime.callbackReply(id, 22, 0, "two");
    try waitForOutput(runtime, 1);
    const result = try next(runtime);
    defer result.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.result)), result.kind);
    try std.testing.expectEqual(@as(u32, 2), callback_resumes.load(.seq_cst));
    const start = try Clock.init();
    while (callback_releases.load(.seq_cst) != 2 and start.monotonicNs() < 2 * std.time.ns_per_s) std.Thread.yield() catch {};
    try std.testing.expectEqual(@as(u32, 2), callback_releases.load(.seq_cst));
}

test "deferred callback error and cancellation release state without resuming" {
    inline for (.{ false, true }) |cancel| {
        callback_releases.store(0, .seq_cst);
        callback_resumes.store(0, .seq_cst);
        {
            const runtime = try Runtime.create(std.testing.allocator, 1, .{ .messages = 8, .bytes = 64, .tasks = 4, .wake = wake }, dispatchCallback, null);
            defer runtime.destroy();
            const id = try runtime.submit(9, .call, &.{}, 0);
            try waitForOutput(runtime, 1);
            const request = try next(runtime);
            request.owner.release();
            if (cancel) {
                try runtime.cancel(id);
                try std.testing.expectError(error.StaleHandle, runtime.callbackReply(id, 11, 0, "late"));
            } else {
                try runtime.callbackReply(id, 11, 1, "failed");
                try waitForOutput(runtime, 1);
                const failed = try next(runtime);
                defer failed.owner.release();
                try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), failed.kind);
            }
        }
        try std.testing.expectEqual(@as(u32, 1), callback_releases.load(.seq_cst));
        try std.testing.expectEqual(@as(u32, 0), callback_resumes.load(.seq_cst));
    }
}

fn dispatchFullCallback(context: *Context, _: frames.Kind, _: u32, _: []const u8) !void {
    try context.signal(99, "a");
    try context.signal(99, "b");
    const state = try std.testing.allocator.create(CallbackState);
    state.* = .{};
    context.deferCallback(11, "full", state, resumeCallback, releaseCallback) catch |err| {
        // Failed transfer leaves ownership with this caller.
        std.testing.allocator.destroy(state);
        try std.testing.expectEqual(error.Full, err);
        try std.testing.expect(!context.hasDeferredCallback());
        return context.complete("recovered");
    };
    return error.ExpectedFull;
}

test "deferred callback emission failure rolls back state ownership" {
    callback_releases.store(0, .seq_cst);
    {
        const runtime = try Runtime.create(std.testing.allocator, 1, .{ .messages = 1, .bytes = 64, .tasks = 1, .wake = wake }, dispatchFullCallback, null);
        defer runtime.destroy();
        _ = try runtime.submit(9, .call, &.{}, 0);
        try waitForOutput(runtime, 3);
        for (0..3) |index| {
            const frame = try next(runtime);
            defer frame.owner.release();
            const expected = if (index == 2) frames.Kind.result else frames.Kind.signal;
            try std.testing.expectEqual(@as(u32, @intFromEnum(expected)), frame.kind);
        }
    }
    try std.testing.expectEqual(@as(u32, 0), callback_releases.load(.seq_cst));
}

test "callback replies after terminal failure do not resume or redispatch" {
    callback_releases.store(0, .seq_cst);
    callback_resumes.store(0, .seq_cst);
    callback_dispatches.store(0, .seq_cst);
    const runtime = try Runtime.create(std.testing.allocator, 1, .{ .messages = 8, .bytes = 64, .tasks = 4, .workers = 1, .wake = wake }, dispatchCallback, null);
    defer runtime.destroy();
    const id = try runtime.submit(9, .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const request = try next(runtime);
    request.owner.release();
    // Leave the terminal result unpolled, keeping the task ID in the table.
    try runtime.callbackReply(id, 11, 1, "failed");
    try runtime.callbackReply(id, 11, 0, "one");
    _ = try runtime.submit(10, .call, &.{}, 0);
    try waitForOutput(runtime, 2); // Single worker processed the duplicate before barrier.
    try std.testing.expectEqual(@as(u32, 0), callback_resumes.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 1), callback_dispatches.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 1), callback_releases.load(.seq_cst));
}

fn create(options: @import("runtime.zig").Options) !*Runtime {
    var settings = options;
    settings.wake = wake;
    return Runtime.create(std.testing.allocator, 1, settings, dispatch, null);
}

fn waitForOutput(runtime: *Runtime, count: usize) !void {
    const start = try Clock.init();
    while (start.monotonicNs() < 2 * std.time.ns_per_s) {
        runtime.mutex.lock();
        const available = runtime.output.count + runtime.pending_output.count;
        runtime.mutex.unlock();
        if (available >= count) return;
        std.Thread.yield() catch {};
    }
    return error.TimedOut;
}

fn next(runtime: *Runtime) !frames.Descriptor {
    var output: [1]frames.Descriptor = undefined;
    const count = runtime.poll(&output);
    try std.testing.expectEqual(@as(usize, 1), count);
    return output[0];
}

test "event keeps counting wakes and observes a changed epoch" {
    var event = try Event.init();
    defer event.deinit();
    const epoch = event.epoch();
    event.signal();
    event.signal();
    event.waitSince(epoch);
    event.wait();
    event.wait();
}

test "version-adapted mutex serializes native workers" {
    const Counter = struct {
        mutex: Mutex = .{},
        value: usize = 0,

        fn increment(self: *@This()) void {
            for (0..1000) |_| {
                self.mutex.lock();
                self.value += 1;
                self.mutex.unlock();
            }
        }
    };
    var counter: Counter = .{};
    var threads: [4]std.Thread = undefined;
    for (&threads) |*thread| thread.* = try std.Thread.spawn(.{}, Counter.increment, .{&counter});
    for (threads) |thread| thread.join();
    try std.testing.expectEqual(@as(usize, 4000), counter.value);
}

test "full output queues pending results without occupying the worker" {
    const runtime = try create(.{ .messages = 1, .bytes = 8, .tasks = 4, .workers = 1 });
    defer runtime.destroy();
    const first = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const second = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 2);
    const third = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 3);
    for ([_]u64{ first, second, third }) |id| {
        const frame = try next(runtime);
        defer frame.owner.release();
        try std.testing.expectEqual(id, frame.id);
        try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.result)), frame.kind);
        try std.testing.expectEqualStrings("ok", frame.data[0..frame.length]);
    }
}

test "pending output bytes have one fixed reserve regardless of task capacity" {
    const runtime = try create(.{ .messages = 1, .bytes = 8, .tasks = 32, .workers = 1 });
    defer runtime.destroy();

    try std.testing.expectEqual(@as(usize, 8), runtime.output.max_bytes);
    try std.testing.expectEqual(runtime.output.max_bytes, runtime.pending_output.max_bytes);
    try std.testing.expectEqual(@as(usize, 33), runtime.pending_output.slots.len);

    const reserved = try runtime.buffers.copy("12345678");
    try runtime.pending_output.put(.{ .kind = .result, .buffer = reserved });
    const overflowing = try runtime.buffers.copy("x");
    defer overflowing.release();
    try std.testing.expectError(error.Full, runtime.pending_output.put(.{ .kind = .result, .buffer = overflowing }));
}

test "stream credit schedules one item and a paused stream leaves the worker free" {
    const runtime = try create(.{ .messages = 2, .bytes = 32, .tasks = 4, .workers = 1 });
    defer runtime.destroy();
    const stream = try runtime.submit(2, .stream_start, &.{}, 0);
    const call = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const result = try next(runtime);
    defer result.owner.release();
    try std.testing.expectEqual(call, result.id);
    try runtime.grant(stream);
    try waitForOutput(runtime, 1);
    const item = try next(runtime);
    defer item.owner.release();
    try std.testing.expectEqual(stream, item.id);
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.stream_item)), item.kind);
    try runtime.grant(stream);
    try waitForOutput(runtime, 1);
    const end = try next(runtime);
    defer end.owner.release();
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.stream_end)), end.kind);
}

test "item without credit fails instead of parking the worker" {
    const runtime = try create(.{ .messages = 2, .bytes = 32, .tasks = 4, .workers = 1 });
    defer runtime.destroy();
    const stream = try runtime.submit(3, .stream_start, &.{}, 0);
    const call = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 2);
    const failure = try next(runtime);
    defer failure.owner.release();
    try std.testing.expectEqual(stream, failure.id);
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), failure.kind);
    const result = try next(runtime);
    defer result.owner.release();
    try std.testing.expectEqual(call, result.id);
}

test "task capacity includes results waiting for Dart and recovers on poll" {
    const runtime = try create(.{ .messages = 1, .bytes = 8, .tasks = 2, .workers = 1 });
    defer runtime.destroy();
    const first = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const second = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 2);
    try std.testing.expectError(error.Full, runtime.submit(1, .call, &.{}, 0));
    const first_result = try next(runtime);
    defer first_result.owner.release();
    try std.testing.expectEqual(first, first_result.id);
    const third = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 2);
    for ([_]u64{ second, third }) |id| {
        const result = try next(runtime);
        defer result.owner.release();
        try std.testing.expectEqual(id, result.id);
    }
}

test "bounded signal backpressure reports failure without stopping the session" {
    const runtime = try create(.{ .messages = 1, .bytes = 8, .tasks = 2, .workers = 1 });
    defer runtime.destroy();
    const source = try runtime.submit(4, .call, &.{}, 0);
    try waitForOutput(runtime, 3);
    for (0..2) |_| {
        const signal = try next(runtime);
        defer signal.owner.release();
        try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.signal)), signal.kind);
    }
    const failure = try next(runtime);
    defer failure.owner.release();
    try std.testing.expectEqual(source, failure.id);
    try std.testing.expectEqual(@as(u32, @intFromEnum(frames.Kind.failure)), failure.kind);
    try std.testing.expect(!runtime.stopping.load(.acquire));
    const call = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const result = try next(runtime);
    defer result.owner.release();
    try std.testing.expectEqual(call, result.id);
}

test "cancelling a task releases its queued output" {
    const runtime = try create(.{ .messages = 1, .bytes = 8, .tasks = 2, .workers = 1 });
    defer runtime.destroy();
    const first = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 1);
    const cancelled = try runtime.submit(1, .call, &.{}, 0);
    try waitForOutput(runtime, 2);
    try runtime.cancel(cancelled);
    runtime.mutex.lock();
    const pending = runtime.pending_output.count;
    runtime.mutex.unlock();
    try std.testing.expectEqual(@as(usize, 0), pending);
    const result = try next(runtime);
    defer result.owner.release();
    try std.testing.expectEqual(first, result.id);
}
