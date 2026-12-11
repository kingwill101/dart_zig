const std = @import("std");
const application = @import("handlers");
const dz = @import("dart_zig");
const type_dump = @import("type_dump.zig");
const callbacks = dz.callbacks;

/// Emits the public handler signatures as Dart endpoint metadata.
pub fn write(writer: anytype) !void {
    const declarations = @typeInfo(application).@"struct".decls;
    // Metadata reflection unrolls every signature, including each input type.
    @setEvalBranchQuota(comptime blk: {
        var budget: u32 = 1000;
        for (declarations) |decl| {
            const info = @typeInfo(@TypeOf(@field(application, decl.name)));
            if (info == .@"fn") budget += @intCast(1024 * (1 + info.@"fn".params.len));
        }
        for (@typeInfo(dz.objects.definitions(application)).@"struct".fields) |field| {
            const T = @field(application.objects, field.name);
            budget += 4096;
            if (@TypeOf(T) == type and @typeInfo(T) == .@"struct") {
                for (@typeInfo(T).@"struct".decls) |decl| {
                    const info = @typeInfo(@TypeOf(@field(T, decl.name)));
                    if (info == .@"fn") budget += @intCast(2048 * (1 + info.@"fn".params.len));
                }
            }
        }
        break :blk budget;
    });
    comptime dz.handlers.validateExclusions(application);
    const object_table = if (@hasDecl(application, "objects")) application.objects else .{};
    try writer.writeAll("{\"routes\":[");
    var first = true;
    inline for (declarations) |decl| {
        const handler = @field(application, decl.name);
        if (comptime @typeInfo(@TypeOf(handler)) == .@"fn" and !dz.handlers.isExcluded(application, decl.name)) {
            if (!first) try writer.writeAll(",");
            first = false;
            const Handler = @TypeOf(handler);
            comptime dz.handlers.validate(Handler, decl.name);
            const streaming = comptime dz.handlers.isStream(Handler);
            if (comptime streaming and dz.handlers.hasBorrowedRequest(dz.handlers.requestType(Handler))) {
                @compileError("Stream requests cannot contain borrowed slices: " ++ decl.name);
            }
            try writer.print("{{\"name\":{f},\"id\":{d},\"kind\":{f},\"request\":", .{
                std.json.fmt(decl.name, .{}), dz.handlers.routeId(decl.name), std.json.fmt(if (streaming) "stream" else "call", .{}),
            });
            if (comptime dz.handlers.requestCount(Handler) > 1) {
                // Positional inputs share one wire record. Only this synthetic
                // tuple is exposed as named argN fields; user tuples stay unsupported.
                try writer.writeAll("{\"kind\":\"struct\",\"fields\":[");
                inline for (@typeInfo(dz.handlers.requestType(Handler)).@"struct".fields, 0..) |field, index| {
                    if (index != 0) try writer.writeAll(",");
                    const name = "arg" ++ field.name;
                    try writer.print("{{\"name\":{f},\"type\":", .{std.json.fmt(name, .{})});
                    try writeInput(writer, field.type, decl.name ++ ".request." ++ name, object_table);
                    try writer.writeAll("}");
                }
                try writer.writeAll("]}");
            } else if (comptime dz.handlers.hasRequest(Handler)) {
                try writeInput(writer, dz.handlers.requestType(Handler), decl.name ++ ".request", object_table);
            } else {
                try writer.writeAll("{\"kind\":\"empty\"}");
            }
            try writer.writeAll(",\"hasRequest\":");
            try writer.writeAll(if (dz.handlers.hasRequest(Handler)) "true" else "false");
            try writer.writeAll(",\"positionalArgs\":");
            try writer.writeAll(if (dz.handlers.requestCount(Handler) > 1) "true" else "false");
            try writer.writeAll(",\"callbacks\":[");
            var first_callback = true;
            const start = comptime @intFromBool(dz.handlers.hasContext(Handler));
            inline for (@typeInfo(Handler).@"fn".params[start..], 0..) |param, index| {
                const T = param.type.?;
                if (comptime callbacks.isCallback(T)) {
                    if (!first_callback) try writer.writeAll(",");
                    first_callback = false;
                    try writer.print("{{\"index\":{d},\"input\":", .{index});
                    try type_dump.writeAt(writer, T.Input, decl.name ++ ".callback.input", object_table);
                    try writer.writeAll(",\"output\":");
                    try type_dump.writeAt(writer, T.Output, decl.name ++ ".callback.output", object_table);
                    try writer.writeAll("}");
                }
            }
            try writer.writeAll("]");
            try writer.writeAll(",\"response\":");
            if (comptime streaming) {
                try type_dump.writeAt(writer, dz.handlers.responseType(Handler).Item, decl.name ++ ".item", object_table);
            } else {
                try type_dump.writeAt(writer, dz.handlers.responseType(Handler), decl.name ++ ".response", object_table);
            }
            try writer.writeAll("}");
        }
    }
    if (comptime @hasDecl(application, "events")) {
        const events = application.events;
        inline for (@typeInfo(@TypeOf(events)).@"struct".fields) |field| {
            const route = @field(events, field.name);
            const kind: dz.protocol.RouteKind = route.kind;
            if (comptime kind != .signal and kind != .state) @compileError("Typed handler events must be signal or state routes");
            if (!first) try writer.writeAll(",");
            first = false;
            try writer.print("{{\"name\":{f},\"id\":{d},\"kind\":{f},\"message\":", .{
                std.json.fmt(field.name, .{}), dz.events.nameId(events, field.name), std.json.fmt(@tagName(kind), .{}),
            });
            try type_dump.writeAt(writer, route.message, field.name ++ ".message", object_table);
            try writer.writeAll("}");
        }
    }
    try writer.writeAll("],\"objects\":[");
    comptime dz.objects.validate(application, dz.Context);
    inline for (@typeInfo(dz.objects.definitions(application)).@"struct".fields, 0..) |field, index| {
        if (index != 0) try writer.writeAll(",");
        const T = @field(application.objects, field.name);
        try writer.print("{{\"name\":{f},\"create\":{{\"id\":{d},", .{
            std.json.fmt(field.name, .{}), dz.objects.route(field.name, "init"),
        });
        try writeObjectInput(writer, @TypeOf(T.init), T, true, object_table);
        try writer.print("}},\"closeId\":{d},\"methods\":[", .{dz.objects.route(field.name, "close")});
        var first_method = true;
        inline for (@typeInfo(T).@"struct".decls) |decl| {
            if (comptime std.mem.eql(u8, decl.name, "init") or std.mem.eql(u8, decl.name, "deinit")) continue;
            const function = @field(T, decl.name);
            if (comptime @typeInfo(@TypeOf(function)) != .@"fn") continue;
            if (!first_method) try writer.writeAll(",");
            first_method = false;
            const streaming = comptime dz.objects.isStreamMethod(@TypeOf(function));
            if (comptime streaming) {
                const F = @TypeOf(function);
                const start = comptime dz.objects.inputStart(F, dz.Context, false);
                const params = @typeInfo(F).@"fn".params[start..];
                const borrowed = comptime blk: {
                    var types: [params.len]type = undefined;
                    for (&types, params) |*t, param| t.* = param.type.?;
                    break :blk dz.handlers.hasBorrowedRequest(std.meta.Tuple(&types));
                };
                if (borrowed)
                    @compileError("Stream method requests cannot contain borrowed slices: " ++ field.name ++ "." ++ decl.name);
            }
            try writer.print("{{\"name\":{f},\"id\":{d},\"kind\":{f},", .{
                std.json.fmt(decl.name, .{}), dz.objects.route(field.name, decl.name), std.json.fmt(if (streaming) "stream" else "call", .{}),
            });
            try writeObjectInput(writer, @TypeOf(function), T, false, object_table);
            try writer.writeAll(",\"callbacks\":[");
            var first_callback = true;
            const start = comptime dz.objects.inputStart(@TypeOf(function), dz.Context, false);
            inline for (@typeInfo(@TypeOf(function)).@"fn".params[start..], 0..) |param, param_index| {
                const PT = param.type.?;
                if (comptime callbacks.isCallback(PT)) {
                    if (!first_callback) try writer.writeAll(",");
                    first_callback = false;
                    try writer.print("{{\"index\":{d},\"input\":", .{param_index});
                    try type_dump.writeAt(writer, PT.Input, field.name ++ "." ++ decl.name ++ ".callback.input", object_table);
                    try writer.writeAll(",\"output\":");
                    try type_dump.writeAt(writer, PT.Output, field.name ++ "." ++ decl.name ++ ".callback.output", object_table);
                    try writer.writeAll("}");
                }
            }
            try writer.writeAll("],\"response\":");
            if (comptime streaming) {
                try type_dump.writeAt(writer, callbacks.resultType(@typeInfo(@TypeOf(function)).@"fn".return_type.?).Item, field.name ++ "." ++ decl.name ++ ".item", object_table);
            } else {
                try type_dump.writeAt(writer, callbacks.resultType(@typeInfo(@TypeOf(function)).@"fn".return_type.?), field.name ++ "." ++ decl.name ++ ".response", object_table);
            }
            try writer.writeAll("}");
        }
        try writer.writeAll("]}");
    }
    try writer.writeAll("]}\n");
}

fn writeObjectInput(writer: anytype, comptime F: type, comptime T: type, comptime constructor: bool, comptime objects: anytype) !void {
    const start = comptime dz.objects.inputStart(F, dz.Context, constructor);
    const params = @typeInfo(F).@"fn".params[start..];
    try writer.writeAll("\"request\":");
    if (comptime params.len > 1) {
        try writer.writeAll("{\"kind\":\"struct\",\"fields\":[");
        inline for (params, 0..) |param, index| {
            if (index != 0) try writer.writeAll(",");
            const name = std.fmt.comptimePrint("arg{d}", .{index});
            try writer.print("{{\"name\":{f},\"type\":", .{std.json.fmt(name, .{})});
            try writeInput(writer, param.type.?, @typeName(T) ++ "." ++ name, objects);
            try writer.writeAll("}");
        }
        try writer.writeAll("]}");
    } else if (comptime params.len == 1) {
        try writeInput(writer, params[0].type.?, @typeName(T) ++ ".request", objects);
    } else {
        try writer.writeAll("{\"kind\":\"empty\"}");
    }
    try writer.writeAll(",\"hasRequest\":");
    try writer.writeAll(if (params.len != 0) "true" else "false");
    try writer.writeAll(",\"positionalArgs\":");
    try writer.writeAll(if (params.len > 1) "true" else "false");
}

fn writeInput(writer: anytype, comptime T: type, comptime path: []const u8, comptime objects: anytype) !void {
    if (comptime callbacks.isCallback(T)) {
        try type_dump.writeAt(writer, u32, path, objects);
    } else {
        try type_dump.writeAt(writer, T, path, objects);
    }
}
