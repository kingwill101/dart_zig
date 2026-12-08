const dz = @import("dart_zig");
const handlers = @import("handlers.zig");
pub const objects = handlers.objects;
pub const dart_zig_options = handlers.dart_zig_options;
comptime {
    _ = @import("sender_exports.zig");
}

// Fixed test-only route exercises the deferred callback protocol independently
// of the generated typed API (which deliberately has no callback parameters).
pub fn dispatch(context: *dz.Context, kind: dz.frames.Kind, route: u32, bytes: []const u8) !void {
    if (context.operation() != 100 and context.operation() != 101) return dz.handlers.dispatch(handlers, dz.allocator, context, kind, route, bytes);
    if (kind == .callback_result) return context.complete(bytes);
    if (kind != .call) return error.InvalidOperationMode;
    var reader: dz.codec.Reader = .{ .bytes = bytes };
    const callback_id = try reader.int(u32);
    // Test-only probe for registration lifetime, with an arbitrary encoded input.
    if (context.operation() == 101) return context.callback(callback_id, bytes[4..]);
    const value = try reader.int(u8);
    try reader.finish();
    try context.callback(callback_id, &.{value});
}
