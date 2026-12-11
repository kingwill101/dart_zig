const std = @import("std");
const registry = @import("object_registry.zig");
const callbacks = @import("callbacks.zig");
const codec = @import("codec.zig");
const frames = @import("frame.zig");
const route_id = @import("route_id.zig");

const arch = @import("builtin").cpu.arch;
const is_web = arch == .wasm32 or arch == .wasm64;
const HandlerContext = if (is_web) @import("runtime_web.zig").Context else @import("runtime.zig").Context;

pub const Registry = registry.Registry;
pub const Identity = registry.Identity;

/// Continuation release lives in `release_state` natively and `release` on
/// Web; the native runtime also guards task fields with its mutex.
fn getRelease(task: anytype) *const fn (*anyopaque) void {
    return if (is_web) task.release.? else task.release_state.?;
}

fn setRelease(task: anytype, release: *const fn (*anyopaque) void) void {
    if (is_web) {
        task.release = release;
    } else {
        task.release_state = release;
    }
}

fn lockRuntime(context: *HandlerContext) void {
    if (!is_web) context.runtime.mutex.lock();
}

fn unlockRuntime(context: *HandlerContext) void {
    if (!is_web) context.runtime.mutex.unlock();
}

fn tableFieldType() type {
    inline for (@typeInfo(Registry).@"struct".fields) |field| {
        if (std.mem.eql(u8, field.name, "table")) return field.type;
    }
    unreachable;
}

const ObjectLease = tableFieldType().Lease;

/// A leased native object acquired from an [Ref]. Release exactly once.
pub fn Acquired(comptime T: type) type {
    return struct {
        lease: ObjectLease,

        const Self = @This();

        /// The object value; valid until [release].
        pub fn value(self: *const Self) *T {
            const entry = self.lease.value.*;
            return @ptrCast(@alignCast(entry.data));
        }

        /// Locks the entry mutex, serializing with method dispatch.
        pub fn lock(self: *const Self) void {
            self.lease.value.*.mutex.lock();
        }

        /// Unlocks a previous [lock].
        pub fn unlock(self: *const Self) void {
            self.lease.value.*.mutex.unlock();
        }

        /// Releases the lease exactly once.
        pub fn release(self: *Self) void {
            self.lease.release();
        }
    };
}

/// A pass-by-value handle to a native object, usable as a message field,
/// handler parameter, or result. Carries no ownership: [acquire] leases the
/// object for the duration of one use and fails with `error.Closed` once
/// the object is removed or the identity belongs to another runtime.
pub fn Ref(comptime T: type) type {
    return struct {
        pub const dart_zig_object_ref = true;
        pub const ObjectType = T;

        identity: Identity,

        const Self = @This();

        /// Leases the object in the context's runtime.
        pub fn acquire(self: Self, context: anytype) !Acquired(T) {
            const store = context.runtime.objects orelse return error.ObjectsDisabled;
            const lease = store.acquire(self.identity, registry.typeTag(T)) catch return error.Closed;
            return .{ .lease = lease };
        }

        /// Reports whether the identity currently leases successfully.
        pub fn valid(self: Self, context: anytype) bool {
            var acquired = self.acquire(context) catch return false;
            acquired.release();
            return true;
        }
    };
}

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
    var has_callback = false;
    inline for (info.params[start..]) |param| {
        if (param.type == *Context)
            @compileError("Object operation " ++ name ++ ": misplaced context parameter");
        if (callbacks.isCallback(param.type.?)) has_callback = true;
    }
    const Result = responseType(F);
    if (has_callback and !callbacks.isDeferred(Result))
        @compileError("Object operation " ++ name ++ ": callback parameters require a Deferred result");
    const Final = callbacks.resultType(info.return_type.?);
    if (!constructor and isStreamResult(Final) and (has_callback or callbacks.isDeferred(Result)))
        @compileError("Object operation " ++ name ++ ": streaming methods cannot defer or take callbacks");
}

fn isStreamResult(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct" => @hasDecl(T, "Item") and @hasDecl(T, "next"),
        else => false,
    };
}

/// True when an object method returns an iterator consumed as a stream.
pub fn isStreamMethod(comptime F: type) bool {
    return isStreamResult(callbacks.resultType(@typeInfo(F).@"fn".return_type.?));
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
                const streaming = comptime isStreamMethod(@TypeOf(function));
                if (kind != (if (streaming) frames.Kind.stream_start else frames.Kind.call)) return error.InvalidOperationMode;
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
                    if (comptime streaming) {
                        const State = ObjectStreamState(@TypeOf(result), T);
                        const state = try store.allocator.create(State);
                        errdefer store.allocator.destroy(state);
                        state.* = .{ .allocator = store.allocator, .store = store, .identity = identity, .iterator = result };
                        try context.deferStream(state, State.resumeStream, State.release);
                        return true;
                    }
                    if (comptime callbacks.isDeferred(@TypeOf(result))) {
                        switch (result) {
                            .done => |value| try writer.encode(value),
                            .pending => {
                                // The lease and mutex release with this block;
                                // resume re-acquires them by identity.
                                try wrapDeferred(context, store, identity, T);
                                return true;
                            },
                        }
                    } else {
                        try writer.encode(result);
                    }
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

/// Wraps a pending deferred-method continuation so resume re-acquires the
/// object lease by identity. Ownership of the inner state/release transfers
/// to the wrapper exactly once; see `transferred` for chained callbacks.
fn wrapDeferred(context: *HandlerContext, store: *Registry, identity: Identity, comptime T: type) !void {
    const Wrap = DeferredWrap(T);
    const wrap = try store.allocator.create(Wrap);
    errdefer store.allocator.destroy(wrap);
    wrap.* = .{
        .allocator = store.allocator,
        .store = store,
        .type_tag = registry.typeTag(T),
        .identity = identity,
        .inner_resume = context.task.callback_continuation orelse return error.MissingDeferredCallback,
        .inner_state = context.task.state.?,
        .inner_release = getRelease(context.task),
    };
    lockRuntime(context);
    context.task.state = wrap;
    context.task.callback_continuation = Wrap.resumeReply;
    setRelease(context.task, Wrap.release);
    unlockRuntime(context);
}

fn DeferredWrap(comptime T: type) type {
    return struct {
        allocator: std.mem.Allocator,
        store: *Registry,
        type_tag: *const anyopaque,
        identity: Identity,
        inner_resume: *const fn (*HandlerContext, *anyopaque, []const u8) anyerror!void,
        inner_state: *anyopaque,
        inner_release: *const fn (*anyopaque) void,
        transferred: bool = false,

        const Self = @This();

        fn resumeReply(ctx: *HandlerContext, pointer: *anyopaque, bytes: []const u8) anyerror!void {
            const self: *Self = @ptrCast(@alignCast(pointer));
            var lease = self.store.acquire(self.identity, self.type_tag) catch return error.Closed;
            defer lease.release();
            const entry = lease.value.*;
            entry.mutex.lock();
            defer entry.mutex.unlock();
            try self.inner_resume(ctx, self.inner_state, bytes);
            // A chained callback registered a fresh continuation during
            // resume; wrap it so the next leg is protected too. Allocation
            // failure degrades to the unwrapped registration, which the
            // task still owns and releases correctly.
            if (ctx.task.callback_continuation != null) self.rewrap(ctx) catch {};
        }

        fn rewrap(self: *Self, ctx: *HandlerContext) !void {
            const Wrap = DeferredWrap(T);
            const next = try self.allocator.create(Wrap);
            errdefer self.allocator.destroy(next);
            next.* = .{
                .allocator = self.allocator,
                .store = self.store,
                .type_tag = self.type_tag,
                .identity = self.identity,
                .inner_resume = ctx.task.callback_continuation.?,
                .inner_state = ctx.task.state.?,
                .inner_release = getRelease(ctx.task),
            };
            lockRuntime(ctx);
            ctx.task.state = next;
            ctx.task.callback_continuation = Wrap.resumeReply;
            setRelease(ctx.task, Wrap.release);
            unlockRuntime(ctx);
            self.transferred = true;
        }

        fn release(pointer: *anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(pointer));
            if (!self.transferred) self.inner_release(self.inner_state);
            self.allocator.destroy(self);
        }
    };
}

/// Streaming state for one object-method stream. Each step leases the object
/// again, so a closed or removed object ends the stream as done.
fn ObjectStreamState(comptime Iterator: type, comptime T: type) type {
    return struct {
        allocator: std.mem.Allocator,
        store: *Registry,
        identity: Identity,
        type_tag: *const anyopaque = registry.typeTag(T),
        iterator: Iterator,

        const Self = @This();

        fn resumeStream(ctx: *HandlerContext, pointer: *anyopaque) anyerror!void {
            const self: *Self = @ptrCast(@alignCast(pointer));
            var lease = self.store.acquire(self.identity, self.type_tag) catch {
                try ctx.end();
                return;
            };
            defer lease.release();
            const entry = lease.value.*;
            entry.mutex.lock();
            defer entry.mutex.unlock();
            const raw = self.iterator.next();
            const item: ?Iterator.Item = if (comptime @typeInfo(@TypeOf(raw)) == .error_union) try raw else raw;
            if (item) |value| {
                var writer: codec.Writer = .{ .allocator = self.allocator, .max_bytes = ctx.runtime.output.max_bytes };
                defer writer.deinit();
                try writer.encode(value);
                try ctx.item(writer.bytes.items);
            } else {
                try ctx.end();
            }
        }

        fn release(pointer: *anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(pointer));
            if (comptime @hasDecl(Iterator, "deinit")) self.iterator.deinit();
            self.allocator.destroy(self);
        }
    };
}
