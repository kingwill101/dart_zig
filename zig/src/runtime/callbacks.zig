const std = @import("std");
const codec = @import("codec.zig");
const ownership = @import("ownership.zig");

/// A typed call either finishes immediately or has installed a callback continuation.
/// Construct `.done` for an immediate result; Callback.call/then produce `.pending`.
pub fn Deferred(comptime T: type) type {
    return union(enum) {
        pub const dart_zig_deferred = true;
        pub const Result = T;
        done: T,
        pending,
    };
}

pub fn isDeferred(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"union" => @hasDecl(T, "dart_zig_deferred") and @hasDecl(T, "Result"),
        else => false,
    };
}

pub fn isCallback(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct" => @hasDecl(T, "dart_zig_callback") and @hasDecl(T, "Input") and @hasDecl(T, "Output"),
        else => false,
    };
}

pub fn payloadType(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .error_union => |info| info.payload,
        else => T,
    };
}

pub fn resultType(comptime T: type) type {
    const Payload = payloadType(T);
    return if (isDeferred(Payload)) Payload.Result else Payload;
}

/// Encodes a final result, or verifies that a pending result owns a continuation.
pub fn finish(context: anytype, result: anytype) !void {
    if (comptime isDeferred(@TypeOf(result))) {
        switch (result) {
            .pending => {
                if (!context.hasDeferredCallback()) return error.MissingDeferredCallback;
            },
            .done => |value| try finish(context, value),
        }
    } else {
        if (context.hasDeferredCallback()) return error.UnexpectedDeferredCallback;
        var writer: codec.Writer = .{ .allocator = context.runtime.buffers.allocator, .max_bytes = context.runtime.output.max_bytes };
        defer writer.deinit();
        try writer.encode(result);
        try context.complete(writer.bytes.items);
    }
}

/// An operation-scoped Dart callback. Only its registration ID crosses the wire.
/// It is not a function pointer and must not escape the enclosing operation.
pub fn Callback(comptime I: type, comptime O: type) type {
    return struct {
        pub const dart_zig_callback = true;
        pub const Input = I;
        pub const Output = O;
        const Self = @This();

        id: u32,

        /// Forwards the Dart reply as the result of the enclosing Zig operation.
        pub fn call(self: Self, context: anytype, input: I) !Deferred(O) {
            const Forward = struct {
                fn forward(_: @TypeOf(context), _: void, output: O) O {
                    return output;
                }
            };
            return self.then(context, input, {}, Forward.forward);
        }

        /// Continues after Dart replies without blocking a worker or retaining context.
        ///
        /// resume(context, state, reply) returns a result or another Deferred result,
        /// optionally in an error union. State must contain no pointers/slices.
        /// On success the SDK owns state and calls its optional deinit exactly once.
        /// On failure ownership remains with the caller.
        pub fn then(
            self: Self,
            context: anytype,
            input: I,
            state: anytype,
            comptime continuation: anytype,
        ) !Deferred(resultType(@typeInfo(@TypeOf(continuation)).@"fn".return_type.?)) {
            const info = @typeInfo(@TypeOf(continuation)).@"fn";
            if (info.is_generic or info.is_var_args or info.params.len != 3)
                @compileError("Callback continuation must accept (context, state, reply)");
            if (info.params[0].type != @TypeOf(context) or info.params[2].type != O)
                @compileError("Callback continuation context or reply type does not match");
            const State = info.params[1].type.?;
            if (comptime ownership.hasBorrowedData(State))
                @compileError("Callback continuation state cannot contain borrowed pointers or slices");
            const Pending = struct {
                allocator: std.mem.Allocator,
                value: State,

                fn release(pointer: *anyopaque) void {
                    const self_state: *@This() = @ptrCast(@alignCast(pointer));
                    const has_deinit = switch (@typeInfo(State)) {
                        .@"struct", .@"union", .@"enum" => @hasDecl(State, "deinit"),
                        else => false,
                    };
                    if (comptime has_deinit) self_state.value.deinit();
                    self_state.allocator.destroy(self_state);
                }

                fn resumeReply(ctx: @TypeOf(context), pointer: *anyopaque, bytes: []const u8) !void {
                    const self_state: *@This() = @ptrCast(@alignCast(pointer));
                    var arena: std.heap.ArenaAllocator = .init(self_state.allocator);
                    defer arena.deinit();
                    var reader: codec.Reader = .{ .bytes = bytes, .allocator = arena.allocator() };
                    const reply = try reader.decode(O);
                    try reader.finish();
                    const raw = @call(.auto, continuation, .{ ctx, self_state.value, reply });
                    const result = if (comptime @typeInfo(@TypeOf(raw)) == .error_union) try raw else raw;
                    try finish(ctx, result);
                }
            };
            if (@sizeOf(State) > context.runtime.output.max_bytes) return error.TooLarge;
            var writer: codec.Writer = .{ .allocator = context.runtime.buffers.allocator, .max_bytes = context.runtime.output.max_bytes };
            defer writer.deinit();
            try writer.encode(input);
            const allocator = context.runtime.buffers.allocator;
            const pending = try allocator.create(Pending);
            errdefer allocator.destroy(pending);
            pending.* = .{ .allocator = allocator, .value = state };
            try context.deferCallback(self.id, writer.bytes.items, pending, Pending.resumeReply, Pending.release);
            return .pending;
        }
    };
}
