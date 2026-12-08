const std = @import("std");
const Mutex = @import("../mutex.zig").Mutex;

/// A small lifetime gate for senders that must not keep a Runtime alive.
/// The allocator must outlive every reference. Delivery/status callbacks run
/// under the gate mutex and must not reenter it; lock order is gate -> runtime.
pub const Gate = struct {
    allocator: std.mem.Allocator,
    max_bytes: usize,
    refs: usize = 1,
    target: ?*anyopaque,
    deliver: *const fn (*anyopaque, u32, []const u8) anyerror!void,
    is_stopped: *const fn (*anyopaque) bool,
    mutex: Mutex = .{},

    pub fn create(
        allocator: std.mem.Allocator,
        target: *anyopaque,
        max_bytes: usize,
        deliver: *const fn (*anyopaque, u32, []const u8) anyerror!void,
        is_stopped: *const fn (*anyopaque) bool,
    ) !*Gate {
        const gate = try allocator.create(Gate);
        gate.* = .{
            .allocator = allocator,
            .max_bytes = max_bytes,
            .target = target,
            .deliver = deliver,
            .is_stopped = is_stopped,
        };
        return gate;
    }

    /// Caller must already own a live reference.
    pub fn retain(self: *Gate) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.refs += 1;
    }

    pub fn release(self: *Gate) void {
        self.mutex.lock();
        std.debug.assert(self.refs > 0);
        self.refs -= 1;
        const destroy = self.refs == 0;
        self.mutex.unlock();
        if (destroy) self.allocator.destroy(self);
    }

    /// Prevents future calls and waits for any current delivery to finish.
    pub fn detach(self: *Gate) void {
        self.mutex.lock();
        self.target = null;
        self.mutex.unlock();
    }

    pub fn checkOpen(self: *Gate) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const target = self.target orelse return error.Closed;
        if (self.is_stopped(target)) return error.Closed;
    }

    pub fn send(self: *Gate, route: u32, bytes: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const target = self.target orelse return error.Closed;
        if (self.is_stopped(target)) return error.Closed;
        if (bytes.len > self.max_bytes) return error.TooLarge;
        try self.deliver(target, route, bytes);
    }
};
