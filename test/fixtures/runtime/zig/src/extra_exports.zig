const dz = @import("dart_zig");
const std = @import("std");
const sender_fixture = @import("sender_fixture.zig");

fn emitThread(owner: dz.EventSender(u8), value: u8, success: *bool) void {
    var sender = owner;
    defer sender.deinit();
    sender.emitWithAttachment(value, &.{ 9, 8, 7 }) catch return;
    success.* = true;
}

export fn test_sender_emit_thread(value: u8) bool {
    var sender = sender_fixture.retained() catch return false;
    var success = false;
    const thread = std.Thread.spawn(.{}, emitThread, .{ sender, value, &success }) catch {
        sender.deinit();
        return false;
    };
    thread.join();
    return success;
}

export fn test_sender_emit(value: u8) u32 {
    return sender_fixture.emitStatus(value);
}

export fn test_sender_release() void {
    sender_fixture.release();
}

export fn test_bridge_submit(bridge: *dz.Bridge) u64 {
    return bridge.submit("request") catch 0;
}

// Returns kind+1, allowing zero to represent an empty queue. Packet ownership
// is released here, including failed assertions on the Dart side.
export fn test_bridge_take(bridge: *dz.Bridge, expected_id: u64, expected_byte: u8) u32 {
    var packet = bridge.takeResponse() orelse return 0;
    defer packet.deinit();
    if (packet.id != expected_id) return 99;
    if (packet.kind == .chunk and (packet.bytes.len != 1 or packet.bytes[0] != expected_byte)) return 98;
    return @as(u32, @intFromEnum(packet.kind)) + 1;
}

export fn test_bridge_cancel(bridge: *dz.Bridge, id: u64) bool {
    bridge.cancel(id) catch return false;
    return true;
}

export fn test_bridge_closed(bridge: *dz.Bridge) bool {
    return bridge.isClosed();
}
