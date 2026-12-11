const std = @import("std");
const registry = @import("object_registry.zig");
const callbacks = @import("callbacks.zig");
const codec = @import("codec.zig");
const frames = @import("frame.zig");
const route_id = @import("route_id.zig");

pub const Registry = registry.Registry;
pub const Identity = registry.Identity;

pub fn definitions(comptime Api: type) type {
    if (!@hasDecl(Api, "objects")) return @TypeOf(.{});
    const T = @TypeOf(Api.objects);
    if (@typeInfo(T) != .@"struct" or @typeInfo(T).@"struct".is_tuple)
        @compileError("objects must be a named-field table of native object types");
    return T;
}

pub fn capacity(comptime Api: type) u32 {
    if (@typeInfo(definitions(Api)).@"struct".fields.len == 0) return 0;
    const limit = if (@hasDecl(Api, "dart_zig_options") and @hasField(@TypeOf(Api.dart_zig_options), "object_capacity"))
        Api.dart_zig_options.object_capacity
    else
        64;
    if (limit == 0 or limit >= std.math.maxInt(u32))
        @compileError("object_capacity must be positive and less than 2^32-1");
    return limit;
}

pub fn route(comptime object_name: []const u8, comptime operation: []const u8) u32 {
    return route_id.fromName("object:" ++ object_name ++ ":" ++ operation);
}

pub fn inputStart(comptime F: type, comptime Context: type, comptime constructor: bool) usize {
    const params = @typeInfo(F).@"fn".params;
    const receiver: usize = if (constructor) 0 else 1;
    return receiver + @intFromBool(params.len > receiver and params[receiver].type == *Context);
}

pub fn responseType(comptime F: type) type {
    return callbacks.payloadType(@typeInfo(F).@"fn".return_type.?);
}

pub fn validate(comptime Api: type, comptime Context: type) void {
    _ = capacity(Api);
    inline for (@typeInfo(definitions(Api)).@"struct".fields) |field| {
        const T = @field(Api.objects, field.name);
        if (@TypeOf(T) != type or @typeInfo(T) != .@"struct")
            @compileError("Native object " ++ field.name ++ " must be a struct type");
        if (!@hasDecl(T, "init"))
            @compileError("Native object " ++ field.name ++ " needs a public init constructor");
        validateFunction(@TypeOf(T.init), T, Context, true, field.name ++ ".init");
        if (responseType(@TypeOf(T.init)) != T)
            @compileError("Native object " ++ field.name ++ ".init must return its owned value, not a pointer");
        if (@hasDecl(T, "deinit")) {
            const info = @typeInfo(@TypeOf(T.deinit)).@"fn";
            if (info.is_generic or info.params.len != 1 or info.params[0].type != *T or info.return_type != void)
                @compileError("Native object " ++ field.name ++ ".deinit must be fn (*Self) void");
        }
        inline for (@typeInfo(T).@"struct".decls) |decl| {
            if (comptime std.mem.eql(u8, decl.name, "init") or std.mem.eql(u8, decl.name, "deinit")) continue;
            const member = @field(T, decl.name);
            if (comptime @typeInfo(@TypeOf(member)) != .@"fn") continue;
            if (comptime std.mem.eql(u8, decl.name, "close") or std.mem.eql(u8, decl.name, "isClosed"))
                @compileError("Native object method " ++ decl.name ++ " is reserved for generated lifecycle operations");
            validateFunction(@TypeOf(member), T, Context, false, field.name ++ "." ++ decl.name);
        }
    }
}

fn validateFunction(comptime F: type, comptime T: type, comptime Context: type, comptime constructor: bool, comptime name: []const u8) void {
    const info = @typeInfo(F).@"fn";
    if (info.is_generic or info.is_var_args or info.return_type == null)
        @compileError("Invalid object operation " ++ name ++ ": use concrete parameter and result types");
    if (!constructor and (info.params.len == 0 or (info.params[0].type != *T and info.params[0].type != *const T)))
        @compileError("Object method " ++ name ++ " must begin with *Self or *const Self");
    const start = inputStart(F, Context, constructor);
    inline for (info.params[start..]) |param| {
        if (param.type == *Context or callbacks.isCallback(param.type.?))
            @compileError("Object operation " ++ name ++ ": misplaced context or unsupported callback parameter");
    }
    const Result = responseType(F);
    if (callbacks.isDeferred(Result))
        @compileError("Object operation " ++ name ++ ": deferred methods are not supported yet");
    if (!constructor and @typeInfo(Result) == .@"struct" and @hasDecl(Result, "Item") and @hasDecl(Result, "next"))
        @compileError("Object operation " ++ name ++ ": streaming methods are not supported yet");
}

fn Box(comptime T: type) type {
    return struct {
        entry: registry.Entry,
        value: T,
        fn destroy(entry: *registry.Entry) void {
            const self: *@This() = @alignCast(@fieldParentPtr("entry", entry));
            const allocator = entry.allocator;
            if (comptime @hasDecl(T, "deinit")) self.value.deinit();
            allocator.destroy(self);
        }
    };
}

fn readIdentity(reader: *codec.Reader) !Identity {
    return .{
        .owner = try reader.int(u32),
        .index = try reader.int(u32),
        .generation = try reader.int(u32),
    };
}

fn callDecoded(comptime function: anytype, comptime T: type, comptime constructor: bool, context: anytype, object: ?*T, reader: *codec.Reader) !responseType(@TypeOf(function)) {
    const F = @TypeOf(function);
    const start = comptime inputStart(F, @TypeOf(context.*), constructor);
    var args: std.meta.ArgsTuple(F) = undefined;
    if (comptime !constructor) args[0] = object.?;
    const receiver = comptime if (constructor) 0 else 1;
    if (comptime start > receiver) args[receiver] = context;
    inline for (@typeInfo(F).@"fn".params[start..], start..) |param, index| {
        args[index] = try reader.decode(param.type.?);
    }
    try reader.finish();
    const raw = @call(.auto, function, args);
    return if (comptime @typeInfo(@TypeOf(raw)) == .error_union) try raw else raw;
}

/// Returns false for non-object routes so ordinary handlers/events can dispatch.
pub fn dispatch(comptime Api: type, context: anytype, kind: frames.Kind, route_id_value: u32, bytes: []const u8) !bool {
    comptime validate(Api, @TypeOf(context.*));
    inline for (@typeInfo(definitions(Api)).@"struct".fields) |field| {
        const T = @field(Api.objects, field.name);
        if (route_id_value == route(field.name, "init")) {
            if (kind != .call) return error.InvalidOperationMode;
            const store = context.runtime.objects orelse return error.ObjectsDisabled;
            const allocator = store.allocator;
            var arena: std.heap.ArenaAllocator = .init(allocator);
            defer arena.deinit();
            var reader: codec.Reader = .{ .bytes = bytes, .allocator = arena.allocator() };
            var value = try callDecoded(T.init, T, true, context, null, &reader);
            const owned = allocator.create(Box(T)) catch |err| {
                if (comptime @hasDecl(T, "deinit")) value.deinit();
                return err;
            };
            owned.value = value;
            owned.entry = .{ .allocator = allocator, .data = &owned.value, .type_tag = registry.typeTag(T), .destroy = Box(T).destroy };
            const identity = store.insert(&owned.entry) catch |err| {
                Box(T).destroy(&owned.entry);
                return err;
            };
            errdefer store.remove(identity, registry.typeTag(T)) catch {};
            var writer: codec.Writer = .{ .allocator = allocator, .max_bytes = context.runtime.output.max_bytes };
            defer writer.deinit();
            try writer.int(u32, identity.owner);
            try writer.int(u32, identity.index);
            try writer.int(u32, identity.generation);
            try context.complete(writer.bytes.items);
            return true;
        }
        if (route_id_value == route(field.name, "close")) {
            if (kind != .call) return error.InvalidOperationMode;
            const store = context.runtime.objects orelse return error.ObjectsDisabled;
            var reader: codec.Reader = .{ .bytes = bytes };
            const identity = try readIdentity(&reader);
            try reader.finish();
            try store.remove(identity, registry.typeTag(T));
            try context.complete(&.{});
            return true;
        }
        inline for (@typeInfo(T).@"struct".decls) |decl| {
            if (comptime std.mem.eql(u8, decl.name, "init") or std.mem.eql(u8, decl.name, "deinit")) continue;
            const function = @field(T, decl.name);
            if (comptime @typeInfo(@TypeOf(function)) != .@"fn") continue;
            if (route_id_value == route(field.name, decl.name)) {
                if (kind != .call) return error.InvalidOperationMode;
                const store = context.runtime.objects orelse return error.ObjectsDisabled;
                var arena: std.heap.ArenaAllocator = .init(store.allocator);
                defer arena.deinit();
                var reader: codec.Reader = .{ .bytes = bytes, .allocator = arena.allocator() };
                const identity = try readIdentity(&reader);
                var writer: codec.Writer = .{ .allocator = store.allocator, .max_bytes = context.runtime.output.max_bytes };
                defer writer.deinit();
                {
                    var lease = try store.acquire(identity, registry.typeTag(T));
                    defer lease.release();
                    const entry = lease.value.*;
                    try context.check();
                    entry.mutex.lock();
                    defer entry.mutex.unlock();
                    const object: *T = @ptrCast(@alignCast(entry.data));
                    try context.check();
                    const result = try callDecoded(function, T, false, context, object, &reader);
                    try writer.encode(result);
                }
                // User data is encoded before releasing the lease; completion does
                // not need the object's storage to remain live.
                try context.complete(writer.bytes.items);
                return true;
            }
        }
    }
    return false;
}
