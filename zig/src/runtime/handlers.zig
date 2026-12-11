const std = @import("std");
const codec = @import("codec.zig");
const frames = @import("frame.zig");
const protocol = @import("protocol.zig");
const events = @import("events.zig");
const callbacks = @import("callbacks.zig");
const route_id = @import("route_id.zig");
const arch = @import("builtin").cpu.arch;
const HandlerContext = if (arch == .wasm32 or arch == .wasm64)
    @import("runtime_web.zig").Context
else
    @import("runtime.zig").Context;

/// Stable route number derived from a public handler name.
pub fn routeId(comptime name: []const u8) u32 {
    return route_id.fromName(name);
}

pub fn requestType(comptime Handler: type) type {
    const info = @typeInfo(Handler).@"fn";
    @setEvalBranchQuota(1000 + info.params.len * 512);
    if (!hasRequest(Handler)) return void;
    if (requestCount(Handler) == 1) return info.params[requestStart(Handler)].type orelse @compileError("Generic handler requests are unsupported");
    var types: [requestCount(Handler)]type = undefined;
    for (&types, 0..) |*T, index| T.* = info.params[requestStart(Handler) + index].type.?;
    return std.meta.Tuple(&types);
}

fn requestStart(comptime Handler: type) usize {
    return @intFromBool(hasContext(Handler));
}

pub fn requestCount(comptime Handler: type) usize {
    return @typeInfo(Handler).@"fn".params.len - requestStart(Handler);
}

pub fn hasRequest(comptime Handler: type) bool {
    const info = @typeInfo(Handler).@"fn";
    return info.params.len > @intFromBool(hasContext(Handler));
}

pub fn hasContext(comptime Handler: type) bool {
    const info = @typeInfo(Handler).@"fn";
    return info.params.len > 0 and info.params[0].type == *HandlerContext;
}

pub fn validate(comptime Handler: type, comptime name: []const u8) void {
    const info = @typeInfo(Handler).@"fn";
    if (info.is_generic or info.is_var_args) @compileError("Invalid handler " ++ name ++ ": generic and variadic functions are unsupported");
    inline for (info.params, 0..) |param, index| {
        if (param.type == null) @compileError("Invalid handler " ++ name ++ ": generic handler parameters are unsupported");
        if (index == 0 and hasContext(Handler)) continue;
        if (param.type.? == *HandlerContext) @compileError("Invalid handler " ++ name ++ ": *dz.Context is only supported as the leading parameter");
    }
    if (info.return_type == null) @compileError("Invalid handler " ++ name ++ ": declare a return type");
    inline for (info.params) |param| {
        if (callbacks.isCallback(param.type.?) and !callbacks.isDeferred(callbacks.payloadType(info.return_type.?)))
            @compileError("Invalid handler " ++ name ++ ": callback parameters require a Deferred result");
    }
}

/// Shared exclusion policy for handler metadata and runtime dispatch.
pub fn validateExclusions(comptime Api: type) void {
    _ = Exclusions(Api).flags;
}

// Each API type owns one validated table, rather than validating the same
// exclusion list again for every reflected declaration.
fn Exclusions(comptime Api: type) type {
    return struct {
        const flags = buildExclusions(Api);
    };
}

fn ExclusionFlags(comptime Api: type) type {
    @setEvalBranchQuota(1000 + @typeInfo(Api).@"struct".decls.len * 128);
    return std.enums.EnumFieldStruct(std.meta.DeclEnum(Api), bool, false);
}

fn buildExclusions(comptime Api: type) ExclusionFlags(Api) {
    var flags: ExclusionFlags(Api) = .{};
    if (!@hasDecl(Api, "dart_zig_options")) return flags;
    const options = Api.dart_zig_options;
    if (@typeInfo(@TypeOf(options)) != .@"struct")
        @compileError("dart_zig_options must be a struct with an optional exclude field");
    inline for (@typeInfo(@TypeOf(options)).@"struct".fields) |field| {
        if (!std.mem.eql(u8, field.name, "exclude") and !std.mem.eql(u8, field.name, "object_capacity"))
            @compileError("Unknown dart_zig_options field '" ++ field.name ++ "'");
    }
    if (!@hasField(@TypeOf(options), "exclude")) return flags;
    const excluded = options.exclude;
    @setEvalBranchQuota(1000 + excluded.len * 128);
    inline for (excluded) |candidate| {
        if (std.mem.eql(u8, candidate, "dispatch")) {
            @compileError("Invalid handler exclusion 'dispatch': dispatch is reserved for low-level application dispatch");
        }
        if (!@hasDecl(Api, candidate))
            @compileError("Invalid dart_zig_options.exclude entry '" ++ candidate ++ "': no declaration in handler module");
        if (@field(flags, candidate))
            @compileError("Duplicate dart_zig_options.exclude entry '" ++ candidate ++ "' in handler module");
        const declaration = @field(Api, candidate);
        if (@typeInfo(@TypeOf(declaration)) != .@"fn")
            @compileError("Invalid dart_zig_options.exclude entry '" ++ candidate ++ "': declaration is not a function");
        @field(flags, candidate) = true;
    }
    return flags;
}

pub fn isExcluded(comptime Api: type, comptime name: []const u8) bool {
    const flags = Exclusions(Api).flags;
    return if (@hasField(@TypeOf(flags), name)) @field(flags, name) else false;
}

pub fn responseType(comptime Handler: type) type {
    const info = @typeInfo(Handler).@"fn";
    const Return = info.return_type orelse @compileError("A typed handler must declare a return type");
    return callbacks.resultType(Return);
}

pub fn isStream(comptime Handler: type) bool {
    if (isDeferred(Handler)) return false;
    const Response = responseType(Handler);
    return switch (@typeInfo(Response)) {
        .@"struct" => @hasDecl(Response, "Item") and @hasDecl(Response, "next"),
        else => false,
    };
}

pub fn isDeferred(comptime Handler: type) bool {
    return callbacks.isDeferred(callbacks.payloadType(@typeInfo(Handler).@"fn".return_type.?));
}

/// A decoded slice points into the input frame, which is released after dispatch.
pub const hasBorrowedRequest = @import("ownership.zig").hasBorrowedData;

/// Calls public functions in Api by their derived route ID.
pub fn dispatch(comptime Api: type, allocator: std.mem.Allocator, context: anytype, kind: frames.Kind, route: u32, bytes: []const u8) !void {
    comptime validateExclusions(Api);
    if (try @import("objects.zig").dispatch(Api, context, kind, route, bytes)) return;
    inline for (@typeInfo(Api).@"struct".decls) |decl| {
        const handler = @field(Api, decl.name);
        if (comptime @typeInfo(@TypeOf(handler)) == .@"fn" and !isExcluded(Api, decl.name)) {
            comptime validate(@TypeOf(handler), decl.name);
            if (route == routeId(decl.name)) {
                const streaming = isStream(@TypeOf(handler));
                if (kind != (if (streaming) frames.Kind.stream_start else frames.Kind.call)) return error.InvalidOperationMode;
                try invoke(handler, allocator, context, bytes);
                return;
            }
        }
    }
    if (comptime @hasDecl(Api, "events")) {
        const declared = Api.events;
        inline for (@typeInfo(@TypeOf(declared)).@"struct".fields) |field| {
            const spec = @field(declared, field.name);
            const event_kind: protocol.RouteKind = spec.kind;
            if (comptime event_kind != .signal and event_kind != .state) @compileError("Typed handler events must be signal or state routes");
            if (route == events.nameId(declared, field.name)) {
                if (kind != .signal) return error.InvalidOperationMode;
                try events.relayRoute(context, spec, events.nameId(declared, field.name), bytes);
                return;
            }
        }
    }
    return error.UnknownOperation;
}

fn invoke(comptime handler: anytype, allocator: std.mem.Allocator, context: anytype, bytes: []const u8) !void {
    const Request = requestType(@TypeOf(handler));
    if (comptime isStream(@TypeOf(handler)) and hasBorrowedRequest(Request)) {
        @compileError("Stream requests cannot contain borrowed slices; use owned data before retaining a request");
    }
    // Decoded slices live in an arena freed when dispatch returns, after the
    // reply has been encoded and completed. Borrowed views are unaffected.
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var reader: codec.Reader = .{ .bytes = bytes, .allocator = arena.allocator() };
    const Handler = @TypeOf(handler);
    const request: Request = if (comptime requestCount(Handler) > 1) blk: {
        var decoded: Request = undefined;
        inline for (@typeInfo(Request).@"struct".fields, 0..) |field, index| {
            decoded[index] = try reader.decode(field.type);
        }
        break :blk decoded;
    } else if (comptime hasRequest(Handler)) blk: {
        const decoded = try reader.decode(Request);
        break :blk decoded;
    } else undefined;
    // Even a no-input call must reject unexpected trailing bytes.
    try reader.finish();
    const raw_result = callHandler(handler, context, request);
    const result = if (comptime @typeInfo(@TypeOf(raw_result)) == .error_union) try raw_result else raw_result;
    if (comptime isStream(@TypeOf(handler))) {
        const State = StreamState(@TypeOf(result), @TypeOf(context.*));
        const state = try allocator.create(State);
        state.* = .{ .allocator = allocator, .iterator = result };
        try context.deferStream(state, State.resumeStream, State.release);
    } else if (comptime isDeferred(Handler)) {
        try callbacks.finish(context, result);
    } else {
        var writer: codec.Writer = .{ .allocator = allocator, .max_bytes = context.runtime.output.max_bytes };
        defer writer.deinit();
        try writer.encode(result);
        try context.complete(writer.bytes.items);
    }
}

fn callHandler(comptime handler: anytype, context: anytype, request: anytype) @typeInfo(@TypeOf(handler)).@"fn".return_type.? {
    const Handler = @TypeOf(handler);
    const count = comptime requestCount(Handler);
    if (comptime count == 0) {
        if (comptime hasContext(Handler)) return handler(context);
        return handler();
    }
    if (comptime count == 1) {
        if (comptime hasContext(Handler)) return handler(context, request);
        return handler(request);
    }
    const Args = std.meta.ArgsTuple(Handler);
    var args: Args = undefined;
    inline for (0..@typeInfo(Args).@"struct".fields.len) |index| {
        if (comptime hasContext(Handler) and index == 0) {
            args[index] = context;
        } else {
            const request_index = comptime index - @intFromBool(hasContext(Handler));
            args[index] = request[request_index];
        }
    }
    return @call(.auto, handler, args);
}

fn StreamState(comptime Iterator: type, comptime Context: type) type {
    if (!@hasDecl(Iterator, "Item") or !@hasDecl(Iterator, "next")) @compileError("A stream iterator needs Item and next");
    return struct {
        allocator: std.mem.Allocator,
        iterator: Iterator,

        fn release(pointer: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(pointer));
            if (comptime @hasDecl(Iterator, "deinit")) self.iterator.deinit();
            self.allocator.destroy(self);
        }

        fn resumeStream(context: *Context, pointer: *anyopaque) !void {
            const self: *@This() = @ptrCast(@alignCast(pointer));
            const item: ?Iterator.Item = try self.iterator.next();
            if (item) |value| {
                var writer: codec.Writer = .{ .allocator = self.allocator, .max_bytes = context.runtime.output.max_bytes };
                defer writer.deinit();
                try writer.encode(value);
                try context.item(writer.bytes.items);
            } else {
                try context.end();
            }
        }
    };
}
