const std = @import("std");
const application = @import("handlers");
const dz = @import("dart_zig");
const type_dump = @import("type_dump.zig");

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
        break :blk budget;
    });
    comptime dz.handlers.validateExclusions(application);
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
                    try type_dump.writeAt(writer, field.type, decl.name ++ ".request." ++ name);
                    try writer.writeAll("}");
                }
                try writer.writeAll("]}");
            } else if (comptime dz.handlers.hasRequest(Handler)) {
                try type_dump.writeAt(writer, dz.handlers.requestType(Handler), decl.name ++ ".request");
            } else {
                try writer.writeAll("{\"kind\":\"empty\"}");
            }
            try writer.writeAll(",\"hasRequest\":");
            try writer.writeAll(if (dz.handlers.hasRequest(Handler)) "true" else "false");
            try writer.writeAll(",\"positionalArgs\":");
            try writer.writeAll(if (dz.handlers.requestCount(Handler) > 1) "true" else "false");
            try writer.writeAll(",\"response\":");
            if (comptime streaming) {
                try type_dump.writeAt(writer, dz.handlers.responseType(Handler).Item, decl.name ++ ".item");
            } else {
                try type_dump.writeAt(writer, dz.handlers.responseType(Handler), decl.name ++ ".response");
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
            try type_dump.writeAt(writer, route.message, field.name ++ ".message");
            try writer.writeAll("}");
        }
    }
    try writer.writeAll("]}\n");
}
