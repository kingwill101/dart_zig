//! Opt-in benchmark-only external typed-data producer. This module is not part
//! of the dart_zig runtime API.
const std = @import("std");
const dz = @import("dart_zig");
const builtin = @import("builtin");
var live_states = std.atomic.Value(usize).init(0);

const Event = if (builtin.zig_version.minor >= 16) struct {
    mutex: std.Io.Mutex = .init,
    condition: std.Io.Condition = .init,
    generation: u64 = 0,
    fn io() std.Io {
        return std.Io.Threaded.global_single_threaded.io();
    }
    fn signal(self: *@This()) void {
        const backend = io();
        self.mutex.lockUncancelable(backend);
        self.generation +%= 1;
        self.condition.broadcast(backend);
        self.mutex.unlock(backend);
    }
    fn epoch(self: *@This()) u64 {
        const backend = io();
        self.mutex.lockUncancelable(backend);
        defer self.mutex.unlock(backend);
        return self.generation;
    }
    fn waitSince(self: *@This(), previous: u64) void {
        const backend = io();
        self.mutex.lockUncancelable(backend);
        defer self.mutex.unlock(backend);
        while (self.generation == previous) self.condition.waitUncancelable(backend, &self.mutex);
    }
    fn deinit(_: @This()) void {}
} else struct {
    mutex: std.Thread.Mutex = .{},
    condition: std.Thread.Condition = .{},
    generation: u64 = 0,
    fn signal(self: *@This()) void {
        self.mutex.lock();
        self.generation +%= 1;
        self.condition.broadcast();
        self.mutex.unlock();
    }
    fn epoch(self: *@This()) u64 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.generation;
    }
    fn waitSince(self: *@This(), previous: u64) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.generation == previous) self.condition.wait(&self.mutex);
    }
    fn deinit(_: @This()) void {}
};
const api = @cImport({
    @cInclude("dart_api_dl.h");
    @cInclude("dart_native_api.h");
});

const Mutex = if (builtin.zig_version.minor >= 16) struct {
    inner: std.Io.Mutex = .init,
    fn lock(self: *@This()) void {
        self.inner.lockUncancelable(std.Io.Threaded.global_single_threaded.io());
    }
    fn unlock(self: *@This()) void {
        self.inner.unlock(std.Io.Threaded.global_single_threaded.io());
    }
} else std.Thread.Mutex;

const State = struct {
    mutex: Mutex = .{},
    changed: Event = .{},
    port: api.Dart_Port_DL,
    size: usize,
    count: u32,
    window: u32,
    byte_cap: usize,
    source: []u8,
    thread: ?std.Thread = null,
    join_mutex: Mutex = .{},
    ready: bool = false,
    started: bool = false,
    stopped: bool = false,
    done: bool = false,
    refs: usize = 1, // Dart handle; worker and every live allocation retain one.
    posted: u64 = 0,
    acked: u64 = 0,
    finalized: u64 = 0,
    live_allocations: u64 = 0,
    live_bytes: u64 = 0,
    peak_live_bytes: u64 = 0,
    peak_unacked: u64 = 0,
    post_failures: u64 = 0,
    credit_waits: u64 = 0,
    successful_allocations: u64 = 0,
    allocation_failures: u64 = 0,
    fail_after: u64 = std.math.maxInt(u64),
    credit_mode: u8 = 0,

    fn retainLocked(self: *State) void {
        self.refs += 1;
    }

    fn releaseLocked(self: *State) bool {
        self.refs -= 1;
        return self.refs == 0;
    }

    fn release(self: *State) void {
        self.mutex.lock();
        const destroy = self.releaseLocked();
        self.mutex.unlock();
        if (destroy) self.destroyStorage();
    }

    fn destroyStorage(self: *State) void {
        self.changed.deinit();
        dz.allocator.free(self.source);
        dz.allocator.destroy(self);
        _ = live_states.fetchSub(1, .release);
    }

    fn run(self: *State) void {
        defer {
            self.mutex.lock();
            self.done = true;
            self.changed.signal();
            self.mutex.unlock();
            self.release();
        }
        self.mutex.lock();
        self.ready = true;
        self.changed.signal();
        while (!self.started and !self.stopped) {
            const epoch = self.changed.epoch();
            self.mutex.unlock();
            self.changed.waitSince(epoch);
            self.mutex.lock();
        }
        self.mutex.unlock();
        var sent: u32 = 0;
        while (sent < self.count) {
            self.mutex.lock();
            while (!self.stopped and sent < self.count and
                (self.posted - self.acked >= self.window or
                    (self.credit_mode == 0 and self.live_allocations >= self.window) or
                    self.live_bytes > self.byte_cap - self.size))
            {
                // Allocations remain charged until their finalizers run, not
                // until an acknowledgement arrives.
                self.credit_waits += 1;
                const epoch = self.changed.epoch();
                self.mutex.unlock();
                self.changed.waitSince(epoch);
                self.mutex.lock();
            }
            if (self.stopped or sent == self.count) {
                self.mutex.unlock();
                break;
            }
            if (self.successful_allocations >= self.fail_after) {
                self.allocation_failures += 1;
                self.stopped = true;
                self.changed.signal();
                self.mutex.unlock();
                break;
            }
            const data = dz.allocator.alloc(u8, self.size) catch {
                self.allocation_failures += 1;
                self.stopped = true;
                self.changed.signal();
                self.mutex.unlock();
                break;
            };
            @memcpy(data, self.source);
            const peer = dz.allocator.create(Peer) catch {
                dz.allocator.free(data);
                self.allocation_failures += 1;
                self.stopped = true;
                self.changed.signal();
                self.mutex.unlock();
                break;
            };
            self.retainLocked();
            peer.* = .{ .state = self, .data = data, .size = self.size };
            self.live_allocations += 1;
            self.successful_allocations += 1;
            self.live_bytes += self.size;
            self.peak_live_bytes = @max(self.peak_live_bytes, self.live_bytes);
            self.posted += 1; // Reserve an unacked credit before delivery can race.
            self.peak_unacked = @max(self.peak_unacked, self.posted - self.acked);
            self.mutex.unlock();

            var object: api.Dart_CObject = std.mem.zeroes(api.Dart_CObject);
            object.type = api.Dart_CObject_kExternalTypedData;
            object.value.as_external_typed_data.type = api.Dart_TypedData_kUint8;
            object.value.as_external_typed_data.length = @intCast(self.size);
            object.value.as_external_typed_data.data = data.ptr;
            object.value.as_external_typed_data.peer = peer;
            object.value.as_external_typed_data.callback = finalizer;
            const ok = api.Dart_PostCObject_DL.?(self.port, &object);
            if (!ok) {
                // No finalizer will run on failed posting; reclaim locally.
                reclaim(peer, false);
                self.mutex.lock();
                self.posted -= 1;
                self.post_failures += 1;
                self.stopped = true;
                self.changed.signal();
                self.mutex.unlock();
                break;
            }
            // The finalizer may already have run. Do not touch peer or data.
            self.mutex.lock();
            self.changed.signal();
            self.mutex.unlock();
            sent += 1;
        }
    }
};

const Peer = struct {
    state: *State,
    data: []u8,
    size: usize,
};

fn finalizer(_: ?*anyopaque, raw_peer: ?*anyopaque) callconv(.c) void {
    const peer: *Peer = @ptrCast(@alignCast(raw_peer orelse return));
    reclaim(peer, true);
}

fn reclaim(peer: *Peer, was_finalized: bool) void {
    const state = peer.state;
    const size = peer.size;
    dz.allocator.free(peer.data);
    dz.allocator.destroy(peer);
    state.mutex.lock();
    if (was_finalized) state.finalized += 1;
    state.live_allocations -= 1;
    state.live_bytes -= size;
    const destroy = state.releaseLocked();
    state.changed.signal();
    state.mutex.unlock();
    if (destroy) state.destroyStorage();
}

export fn dz_bench_create(port: i64, size: usize, count: u32, window: u32, byte_cap: usize) ?*State {
    if (port <= 0 or size == 0 or count == 0 or window == 0 or size > byte_cap) return null;
    if (api.Dart_PostCObject_DL == null) return null;
    const source = @import("benchmark_payload").create(dz.allocator, size) catch return null;
    const state = dz.allocator.create(State) catch {
        dz.allocator.free(source);
        return null;
    };
    state.* = .{
        .port = port,
        .size = size,
        .count = count,
        .window = window,
        .byte_cap = byte_cap,
        .source = source,
    };
    _ = live_states.fetchAdd(1, .monotonic);
    state.retainLocked();
    state.thread = std.Thread.spawn(.{}, State.run, .{state}) catch {
        state.refs = 0;
        state.destroyStorage();
        return null;
    };
    return state;
}

export fn dz_bench_start(state: *State) u8 {
    state.mutex.lock();
    defer state.mutex.unlock();
    if (state.started or state.stopped) return 1;
    state.started = true;
    state.changed.signal();
    return 0;
}

/// Arms allocation-failure injection: payload allocations fail once this
/// many have succeeded. `maxInt(u64)` disables injection.
export fn dz_bench_fail_after(state: *State, limit: u64) void {
    state.mutex.lock();
    defer state.mutex.unlock();
    state.fail_after = limit;
}

/// Selects the allocation-credit policy: 0 charges live allocations until
/// their finalizers run (default); 1 charges only unacked messages, leaving
/// the byte cap as the sole finalizer-bound limit.
export fn dz_bench_credit_mode(state: *State, mode: u32) u8 {
    if (mode > 1) return 1;
    state.mutex.lock();
    defer state.mutex.unlock();
    state.credit_mode = @intCast(mode);
    return 0;
}

export fn dz_bench_ack(state: *State) void {
    state.mutex.lock();
    if (state.acked < state.posted) state.acked += 1;
    state.changed.signal();
    state.mutex.unlock();
}

export fn dz_bench_stop(state: *State) void {
    state.join_mutex.lock();
    defer state.join_mutex.unlock();
    state.mutex.lock();
    state.stopped = true;
    state.changed.signal();
    state.mutex.unlock();
    if (state.thread) |thread| {
        thread.join();
        state.thread = null;
    }
}

export fn dz_bench_destroy(state: *State) void {
    dz_bench_stop(state);
    state.release();
}

export fn dz_bench_stat(state: *State, index: u32) u64 {
    state.mutex.lock();
    defer state.mutex.unlock();
    return statLocked(state, index);
}

export fn dz_bench_snapshot(state: *State, output: [*]u64, length: usize) u8 {
    if (length != 19) return 1;
    state.mutex.lock();
    defer state.mutex.unlock();
    for (0..19) |index| output[index] = statLocked(state, @intCast(index));
    return 0;
}

fn statLocked(state: *State, index: u32) u64 {
    return switch (index) {
        0 => state.posted,
        1 => state.acked,
        2 => state.finalized,
        3 => state.live_allocations,
        4 => state.live_bytes,
        5 => state.peak_live_bytes,
        6 => state.peak_unacked,
        7 => state.post_failures,
        8 => state.credit_waits,
        9 => @intFromBool(state.done),
        10 => state.successful_allocations,
        11 => @intFromBool(state.ready),
        12 => state.allocation_failures,
        13 => switch (builtin.mode) {
            .Debug => 0,
            .ReleaseSafe => 1,
            .ReleaseFast => 2,
            .ReleaseSmall => 3,
        },
        14 => builtin.zig_version.major,
        15 => builtin.zig_version.minor,
        16 => builtin.zig_version.patch,
        17 => state.fail_after,
        18 => state.credit_mode,
        else => 0,
    };
}

export fn dz_bench_live_states() usize {
    return live_states.load(.acquire);
}
