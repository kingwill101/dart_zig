const std = @import("std");
const codec = @import("codec.zig");
const route_id = @import("route_id.zig");
const protocol = @import("protocol.zig");
const SenderGate = @import("sender.zig").Gate;

/// Binds each event's name to a typed descriptor, preserving explicit route IDs.
/// Descriptors contain only comptime metadata; they own no runtime resources.
pub fn define(comptime declarations: anytype) DefinedEvents(declarations) {
    return comptime blk: {
        const fields = @typeInfo(@TypeOf(declarations)).@"struct".fields;
        // Reflection and duplicate checks are compile-time work, not runtime cost.
        @setEvalBranchQuota(1000 + fields.len * fields.len * 8);
        var result: DefinedEvents(declarations) = undefined;
        var ids: [fields.len]u32 = undefined;
        for (fields, 0..) |field, index| {
            const declaration = @field(declarations, field.name);
            const declaration_info = @typeInfo(@TypeOf(declaration));
            if (declaration_info != .@"struct" or !@hasField(@TypeOf(declaration), "kind") or !@hasField(@TypeOf(declaration), "message"))
                @compileError("Invalid event " ++ field.name ++ ": use dz.signal(Message) or dz.state(Message)");
            const event_kind: protocol.RouteKind = declaration.kind;
            if (event_kind != .signal and event_kind != .state) @compileError("Invalid event kind for " ++ field.name);
            const event_id: u32 = if (@hasField(@TypeOf(declaration), "id")) declaration.id else route_id.fromName(field.name);
            // Explicit IDs retain the legacy protocol range. Derived IDs already
            // exclude the runtime-reserved range in route_id.fromName.
            if (event_id == 0) @compileError("Invalid event route ID for " ++ field.name);
            for (ids[0..index]) |prior| {
                if (prior == event_id) @compileError("Duplicate event route ID for " ++ field.name);
            }
            ids[index] = event_id;
            @field(result, field.name) = .{
                .kind = event_kind,
                .message = declaration.message,
                .id = event_id,
            };
        }
        break :blk result;
    };
}

const Descriptor = struct {
    kind: protocol.RouteKind,
    message: type,
    id: u32,
};

fn DefinedEvents(comptime declarations: anytype) type {
    if (@typeInfo(@TypeOf(declarations)) != .@"struct") {
        @compileError("Event definitions must be a named-field struct");
    }
    const info = @typeInfo(@TypeOf(declarations)).@"struct";
    if (info.is_tuple and info.fields.len != 0) {
        @compileError("Event definitions must have named fields");
    }
    return std.enums.EnumFieldStruct(std.meta.FieldEnum(@TypeOf(declarations)), Descriptor, null);
}

/// Shared typed-event wire encoding for native and Web contexts.
pub fn emitTyped(context: anytype, route: u32, message: anytype, binary: []const u8) !void {
    var envelope: codec.Writer = .{ .allocator = std.heap.page_allocator, .max_bytes = context.runtime.output.max_bytes };
    defer envelope.deinit();
    try encodeEvent(&envelope, message, binary);
    try context.signal(route, envelope.bytes.items);
}

fn encodeEvent(envelope: *codec.Writer, message: anytype, binary: []const u8) !void {
    var metadata: codec.Writer = .{ .allocator = envelope.allocator, .max_bytes = envelope.max_bytes };
    defer metadata.deinit();
    try metadata.encode(message);
    try envelope.blob(metadata.bytes.items);
    try envelope.blob(binary);
}

/// A session-scoped owned event sender, independent of its originating task.
/// Move by convention; use retain() rather than copying an owning value.
/// Each owner must deinit(). Do not race deinit with use of that same owner.
/// The runtime allocator must remain valid through the last owner release and
/// support concurrent producer allocations. Native code must remain loaded.
pub fn Sender(comptime Message: type) type {
    return struct {
        const Self = @This();
        gate: ?*SenderGate,
        route: u32,

        /// Runtime integration; acquires one independently releasable gate reference.
        pub fn init(gate: *SenderGate, route: u32) Self {
            gate.retain();
            return .{ .gate = gate, .route = route };
        }

        /// Creates another owner. A retained sender does not keep the runtime alive.
        pub fn retain(self: *const Self) !Self {
            return init(self.gate orelse return error.Closed, self.route);
        }

        /// Releases this owner; repeated calls on this same value are harmless.
        pub fn deinit(self: *Self) void {
            const gate = self.gate orelse return;
            self.gate = null;
            gate.release();
        }

        pub fn emit(self: *const Self, message: Message) !void {
            return self.emitWithAttachment(message, &.{});
        }

        /// Copies metadata and attachment synchronously. Success means admission,
        /// not delivery; Full never waits for queue capacity.
        pub fn emitWithAttachment(self: *const Self, message: Message, binary: []const u8) !void {
            const gate = self.gate orelse return error.Closed;
            try gate.checkOpen();
            var envelope: codec.Writer = .{ .allocator = gate.allocator, .max_bytes = gate.max_bytes };
            defer envelope.deinit();
            try encodeEvent(&envelope, message, binary);
            try gate.send(self.route, envelope.bytes.items);
        }
    };
}

/// Derives a stable route ID from an enum literal such as `.updates`.
/// Explicit IDs remain available for integrations that already have a protocol.
pub fn id(comptime routes: anytype, comptime name: anytype) u32 {
    return nameId(routes, @tagName(name));
}

pub fn nameId(comptime routes: anytype, comptime name: []const u8) u32 {
    const route = @field(routes, name);
    return if (@hasField(@TypeOf(route), "id")) route.id else route_id.fromName(name);
}

/// Emits a typed signal with a separately owned binary attachment.
pub fn emit(context: anytype, comptime routes: anytype, comptime name: anytype, message: @field(routes, @tagName(name)).message, binary: []const u8) !void {
    return emitTyped(context, id(routes, name), message, binary);
}

/// Emits a typed signal without a binary attachment.
pub fn emitValue(context: anytype, comptime routes: anytype, comptime name: anytype, message: @field(routes, @tagName(name)).message) !void {
    return emit(context, routes, name, message, &.{});
}

/// Validates and forwards a Dart signal to its typed listeners.
pub fn relay(context: anytype, comptime routes: anytype, comptime name: anytype, bytes: []const u8) !void {
    const route = @field(routes, @tagName(name));
    try relayRoute(context, route, id(routes, name), bytes);
}

pub fn relayRoute(context: anytype, comptime route: anytype, route_id_value: u32, bytes: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(context.runtime.buffers.allocator);
    defer arena.deinit();
    var envelope: codec.Reader = .{ .bytes = bytes, .allocator = arena.allocator() };
    var metadata: codec.Reader = .{ .bytes = try envelope.blob(), .allocator = arena.allocator() };
    _ = try metadata.decode(route.message);
    try metadata.finish();
    _ = try envelope.blob();
    try envelope.finish();
    try context.signal(route_id_value, bytes);
}
