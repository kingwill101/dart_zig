const dz = @import("dart_zig");

// Test registry is accessed serially. Producer threads receive separate retained
// owners, never a pointer to this mutable optional.
var saved: ?dz.EventSender(u8) = null;

pub fn capture(context: *dz.Context, comptime event: anytype) !void {
    var original = try context.sender(event);
    defer original.deinit();
    const owner = try original.retain();
    release();
    saved = owner;
}

pub fn retained() !dz.EventSender(u8) {
    if (saved) |*sender| return sender.retain();
    return error.Closed;
}

pub fn emit(value: u8) !void {
    if (saved) |*sender| return sender.emitWithAttachment(value, &.{ 9, 8, 7 });
    return error.Closed;
}

pub fn emitStatus(value: u8) u32 {
    emit(value) catch |err| return switch (err) {
        error.Full => 1,
        error.Closed => 2,
        error.OutOfMemory => 4,
        error.TooLarge => 5,
        else => 3,
    };
    return 0;
}

pub fn release() void {
    if (saved) |*sender| sender.deinit();
    saved = null;
}
