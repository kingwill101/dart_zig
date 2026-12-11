const dz = @import("dart_zig");
const sender_fixture = @import("sender_fixture.zig");
pub const objects = .{ .Counter = NativeCounter, .Pair = NativePair, .Marker = NativeMarker };
pub const dart_zig_options = .{ .object_capacity = 4 };
var live_objects = dz.Atomic(i32).init(0);
pub fn liveObjects() i32 {
    return live_objects.load(.seq_cst);
}
const NativeCounter = struct {
    value: i32,
    pub fn init(context: *dz.Context, initial: i32) !@This() {
        try context.check();
        if (initial < 0) return error.InvalidInitialValue;
        _ = live_objects.fetchAdd(1, .seq_cst);
        return .{ .value = initial };
    }
    pub fn deinit(_: *@This()) void {
        _ = live_objects.fetchAdd(-1, .seq_cst);
    }
    pub fn add(self: *@This(), delta: i32) !i32 {
        const sum = @addWithOverflow(self.value, delta);
        if (sum[1] != 0) return error.Overflow;
        self.value = sum[0];
        return self.value;
    }
    pub fn read(self: *const @This()) i32 {
        return self.value;
    }
    pub fn set(self: *@This(), context: *dz.Context, a: i32, b: i32) !void {
        try context.check();
        self.value = a + b;
    }
    pub fn plusCallback(self: *@This(), context: *dz.Context, delta: i32, callback: dz.Callback(i32, i32)) !dz.Deferred(i32) {
        return callback.call(context, self.value + delta);
    }
    pub fn countDown(self: *@This(), amount: u32) DownCounter {
        return .{ .value = self.value, .remaining = amount };
    }
};
const DownCounter = struct {
    pub const Item = i32;
    value: i32,
    remaining: u32,
    pub fn next(self: *@This()) ?i32 {
        if (self.remaining == 0) return null;
        self.remaining -= 1;
        const value = self.value;
        self.value -= 1;
        return value;
    }
};
const NativePair = struct {
    a: i32 align(32),
    b: i32,
    pub fn init(a: i32, b: i32) @This() {
        return .{ .a = a, .b = b };
    }
    pub fn sum(self: *const @This()) i32 {
        return self.a + self.b;
    }
};
const NativeMarker = struct {
    pub fn init() @This() {
        return .{};
    }
    pub fn ping(_: *@This()) void {}
};
pub const events = dz.events.define(.{
    .notice = dz.signal(u8),
    .current = dz.state(u8),
});

pub fn captureSender(context: *dz.Context) !void {
    try sender_fixture.capture(context, events.notice);
}

pub fn captureStateSender(context: *dz.Context) !void {
    try sender_fixture.capture(context, events.current);
}

pub fn emitSaved(value: u8) !void {
    try sender_fixture.emit(value);
}

pub fn savedSenderClosed() bool {
    return sender_fixture.emitStatus(0) == 2;
}

pub fn releaseSender() void {
    sender_fixture.release();
}

pub fn add(a: i32, b: i32) !i32 {
    const result = @addWithOverflow(a, b);
    if (result[1] != 0) return error.Overflow;
    return result[0];
}

pub const Empty = struct {};
pub const RichMessage = struct {
    maybe: ?u16,
    values: [3]u8,
    empty: [0]u8,
    emptyValues: [2]Empty,
    maybeEmpty: ?[2]Empty,
    nested: ?struct { child: ?u8 },
    nestedEmpty: ?struct { marker: Empty },
    grid: [2][2]?u8,
};
pub fn echoRich(value: RichMessage) RichMessage {
    return value;
}

pub const Color = enum(u3) { red = 1, blue = 5 };
pub const ChoiceTag = enum(i16) { empty = -4, number = 300, color = 900, text = 901, record = 902 };
pub const Choice = union(ChoiceTag) {
    empty: void,
    number: i32,
    color: Color,
    text: dz.protocol.Text,
    record: struct { marker: Empty },
};
pub fn echoColor(value: Color) Color {
    return value;
}
pub fn echoChoice(value: Choice) Choice {
    return value;
}
pub fn echoChoices(value: [2]?Choice) [2]?Choice {
    return value;
}

pub const Mode = enum(i7) { cold = -57, warm = 37 };
pub const Status = enum(u13) { none = 0, high = 8191 };
pub const DeepChoice = union(enum(i20)) {
    nil = -500000,
    nested: ?[2]?Mode = 500000,
    direct: Status = -1,
};
pub const DeepMessage = struct { choice: ?[2]?DeepChoice, array: [2][1]?Mode };
pub fn echoDeep(value: DeepMessage) DeepMessage {
    return value;
}

pub const OpenMode = enum(u8) { known = 1, _ };
pub fn echoOpen(value: OpenMode) OpenMode {
    return value;
}

pub fn echoSlice(value: []const u16) []const u16 {
    return value;
}

pub fn echoLabels(value: []const []const u8) []const []const u8 {
    return value;
}

pub const OptionalStates = struct { nested: ??u8, empty: ?Empty };
pub fn echoOptionalStates(value: OptionalStates) OptionalStates {
    return value;
}

pub fn counterValue(context: *dz.Context, counter: dz.ObjectRef(NativeCounter)) !i32 {
    var acquired = try counter.acquire(context);
    defer acquired.release();
    acquired.lock();
    defer acquired.unlock();
    try context.check();
    return acquired.value().value;
}

pub fn echoCounterRef(counter: dz.ObjectRef(NativeCounter)) dz.ObjectRef(NativeCounter) {
    return counter;
}

pub const CounterHolder = struct { counter: dz.ObjectRef(NativeCounter) };
pub fn holderValue(context: *dz.Context, holder: CounterHolder) !i32 {
    var acquired = try holder.counter.acquire(context);
    defer acquired.release();
    return acquired.value().value;
}

pub fn transform(context: *dz.Context, value: i32, callback: dz.Callback(i32, i32)) !dz.Deferred(i32) {
    return callback.call(context, value);
}

var released_states = dz.Atomic(u32).init(0);
pub fn releasedStates() u32 {
    return released_states.load(.seq_cst);
}
const Offset = struct {
    value: i32,
    pub fn deinit(_: *@This()) void {
        _ = released_states.fetchAdd(1, .seq_cst);
    }
};
fn applyOffset(_: *dz.Context, state: Offset, reply: i32) i32 {
    return reply + state.value;
}

pub fn transformedOffset(context: *dz.Context, value: i32, callback: dz.Callback(i32, i32)) !dz.Deferred(i32) {
    return callback.then(context, value, Offset{ .value = 2 }, applyOffset);
}

pub fn saturated(context: *dz.Context, callback: dz.Callback(i32, i32)) !dz.Deferred(i32) {
    var state: Offset = .{ .value = 2 };
    errdefer state.deinit(); // Caller owns it if callback emission fails.
    try context.emit(events.notice, 1);
    const arch = @import("builtin").cpu.arch;
    // Native has one regular pending-output slot in addition to its queue.
    if (comptime arch != .wasm32 and arch != .wasm64) try context.emit(events.notice, 2);
    return callback.then(context, 21, state, applyOffset);
}

const Chain = struct { next: dz.Callback(i32, i32) };
fn continueChain(context: *dz.Context, state: Chain, reply: i32) !dz.Deferred(i32) {
    return state.next.call(context, reply);
}

pub fn transformTwice(context: *dz.Context, value: i32, first: dz.Callback(i32, i32), second: dz.Callback(i32, i32)) !dz.Deferred(i32) {
    return first.then(context, value, Chain{ .next = second }, continueChain);
}

pub fn invokeEmpty(context: *dz.Context, callback: dz.Callback(void, void)) !dz.Deferred(void) {
    return callback.call(context, {});
}

pub fn fetchNumber(context: *dz.Context, callback: dz.Callback(void, i32)) !dz.Deferred(i32) {
    return callback.call(context, {});
}

pub fn notifyText(context: *dz.Context, value: dz.protocol.Text, callback: dz.Callback(dz.protocol.Text, void)) !dz.Deferred(void) {
    return callback.call(context, value);
}

pub fn transformText(context: *dz.Context, value: dz.protocol.Text, callback: dz.Callback(dz.protocol.Text, dz.protocol.Text)) !dz.Deferred(dz.protocol.Text) {
    return callback.call(context, value);
}

pub fn cached(_: dz.Callback(i32, i32)) dz.Deferred(i32) {
    return .{ .done = 42 };
}

pub fn publish(context: *dz.Context, value: u8) !void {
    try context.check();
    try context.emitWithAttachment(events.notice, value, &.{ 3, 1, 4 });
    try context.emit(events.current, value);
}

pub fn logMessage(context: *dz.Context) void {
    dz.logging.write(context.runtime, .info, "subsystem", "log message", .{});
}

pub fn count(start: u8, length: u8) Counter {
    return .{ .value = start, .remaining = length };
}

pub const Counter = struct {
    pub const Item = u8;
    value: u8,
    remaining: u8,
    pub fn next(self: *@This()) !?u8 {
        if (self.remaining == 0) return null;
        self.remaining -= 1;
        const value = self.value;
        self.value +%= 1;
        return value;
    }
};
