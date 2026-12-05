const dz = @import("dart_zig");
pub const events = dz.events.define(.{
    .notice = dz.signal(u8),
    .current = dz.state(u8),
});

pub fn add(a: i32, b: i32) !i32 {
    const result = @addWithOverflow(a, b);
    if (result[1] != 0) return error.Overflow;
    return result[0];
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
