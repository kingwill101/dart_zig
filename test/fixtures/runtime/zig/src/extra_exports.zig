const dz = @import("dart_zig");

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
