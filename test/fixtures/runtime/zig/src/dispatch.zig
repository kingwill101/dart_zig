const dz = @import("dart_zig");
const handlers = @import("handlers.zig");

// Fixed test-only route exercises the deferred callback protocol independently
// of the generated typed API (which deliberately has no callback parameters).
pub fn dispatch(context: *dz.Context, kind: dz.frames.Kind, route: u32, bytes: []const u8) !void {
    if (context.operation() != 100) return dz.handlers.dispatch(handlers, dz.allocator, context, kind, route, bytes);
    if (kind == .callback_result) return context.complete(bytes);
    if (kind != .call) return error.InvalidOperationMode;
    var reader: dz.codec.Reader = .{ .bytes = bytes };
    const callback_id = try reader.int(u32);
    const value = try reader.int(u8);
    try reader.finish();
    try context.callback(callback_id, &.{value});
}
