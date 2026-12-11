const dz = @import("dart_zig");

const Text = dz.protocol.Text;
const Empty = dz.protocol.Empty;

/// Every scalar wire type in one struct.
pub const Scalars = struct {
    flag: bool,
    i8v: i8,
    i16v: i16,
    i32v: i32,
    i64v: i64,
    u8v: u8,
    u16v: u16,
    u32v: u32,
    u64v: u64,
    f32v: f32,
    f64v: f64,
};

/// Exhaustive enum with sparse tags.
pub const Mode = enum(u8) { off = 0, on = 3, auto = 7 };

/// Exhaustive signed enum with negative tags.
pub const Signed = enum(i8) { negative = -5, zero = 0, positive = 9 };

/// Nonexhaustive enum: unrecognized tags round-trip as unknown values.
pub const Open = enum(u8) { known = 1, _ };

pub const Inner = struct { x: i32, y: ?Text };

/// Tagged union exercising void, scalar, text, enum, and struct payloads.
pub const Choice = union(enum(u8)) {
    none,
    count: u32,
    name: Text,
    mode: Mode,
    signed: Signed,
    inner: Inner,
};

/// One field per supported message shape, including nested combinations.
pub const KitchenSink = struct {
    scalars: Scalars,
    text: Text,
    bytes: []const u8,
    words: []const u32,
    labels: []const []const u8,
    fixed: [3]i16,
    nested_fixed: [2][2]u8,
    maybe_count: ?u32,
    maybe_text: ?Text,
    nested_maybe: ??u8,
    empty_maybe: ?Empty,
    maybe_slice: ?[]const u16,
    mode: Mode,
    signed: Signed,
    open: Open,
    choice: Choice,
    maybe_choice: ?Choice,
    inner: Inner,
    maybe_inner: ?Inner,
    empty: Empty,
    choices: [2]?Choice,
    inners: []const Inner,
};

pub const events = dz.events.define(.{
    .readings = dz.signal(Scalars),
});

pub fn publish(context: *dz.Context, value: Scalars) !void {
    try context.emit(events.readings, value);
}

pub fn echoScalars(value: Scalars) Scalars {
    return value;
}

pub fn echoKitchenSink(value: KitchenSink) KitchenSink {
    return value;
}

pub fn echoMode(value: Mode) Mode {
    return value;
}

pub fn echoSigned(value: Signed) Signed {
    return value;
}

pub fn echoOpen(value: Open) Open {
    return value;
}

pub fn echoChoice(value: Choice) Choice {
    return value;
}

pub fn ping() void {}

pub fn echoEmpty(value: Empty) Empty {
    return value;
}

const OffsetState = struct { base: i32 };
fn applyOffset(_: *dz.Context, state: OffsetState, reply: i32) i32 {
    return reply + state.base;
}

/// Callback parameter with deferred result and continuation state.
pub fn transform(context: *dz.Context, value: i32, callback: dz.Callback(i32, i32)) !dz.Deferred(i32) {
    return callback.then(context, value, OffsetState{ .base = value }, applyOffset);
}

const DownCounter = struct {
    pub const Item = i32;
    value: i32,
    remaining: u32,
    pub fn next(self: *@This()) !?i32 {
        if (self.remaining == 0) return null;
        self.remaining -= 1;
        const value = self.value;
        self.value -= 1;
        return value;
    }
};

/// Top-level streaming handler.
pub fn count(context: *dz.Context, amount: u32) DownCounter {
    _ = context;
    return .{ .value = @intCast(amount), .remaining = amount };
}

const Counter = struct {
    value: i32,

    pub fn init(_: *dz.Context, initial: i32) !@This() {
        return .{ .value = initial };
    }

    pub fn read(self: *const @This()) i32 {
        return self.value;
    }

    pub fn add(self: *@This(), a: i32, b: i32) void {
        self.value = a + b;
    }

    /// Deferred object method: the lease releases while pending.
    pub fn plusCallback(self: *@This(), context: *dz.Context, delta: i32, callback: dz.Callback(i32, i32)) !dz.Deferred(i32) {
        return callback.call(context, self.value + delta);
    }

    /// Streaming object method: leased per step.
    pub fn countDown(self: *@This(), amount: u32) DownCounter {
        return .{ .value = self.value, .remaining = amount };
    }
};

pub const objects = .{ .Counter = Counter };
pub const dart_zig_options = .{ .object_capacity = 8 };

/// Object references travel through messages as `dz.ObjectRef(T)` handles.
pub fn counterValue(context: *dz.Context, counter: dz.ObjectRef(Counter)) !i32 {
    var acquired = try counter.acquire(context);
    defer acquired.release();
    acquired.lock();
    defer acquired.unlock();
    try context.check();
    return acquired.value().value;
}

pub fn echoCounterRef(counter: dz.ObjectRef(Counter)) dz.ObjectRef(Counter) {
    return counter;
}
