/// UTF-8 text carried as a length-prefixed protocol value.
/// Decoded bytes borrow their input frame.
pub const Text = struct {
    bytes: []const u8,
};

/// A message with no encoded payload.
pub const Empty = struct {};

/// Route modes used by Zig protocol declarations.
pub const RouteKind = enum { call, stream, signal, state };

fn TypedEvent(comptime event_kind: RouteKind, comptime Message: type) type {
    return struct {
        comptime kind: RouteKind = event_kind,
        comptime message: type = Message,
    };
}

/// Declares a typed signal route.
pub fn signal(comptime Message: type) TypedEvent(.signal, Message) {
    return .{};
}

/// Declares a typed, replaying state route.
pub fn state(comptime Message: type) TypedEvent(.state, Message) {
    return .{};
}
