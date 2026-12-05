const std = @import("std");
const wire = @import("dart_zig").protocol;

/// Describes wire types for the Dart endpoint generator.
pub fn write(writer: anytype, comptime T: type) !void {
    return writeAt(writer, T, @typeName(T));
}

/// Includes the declaration and nested field path in unsupported-type errors.
pub fn writeAt(writer: anytype, comptime T: type, comptime path: []const u8) !void {
    if (T == wire.Text) return writer.writeAll("{\"kind\":\"text\"}");
    if (T == wire.Empty) return writer.writeAll("{\"kind\":\"empty\"}");
    if (T == void) return writer.writeAll("{\"kind\":\"empty\"}");
    if (T == []const u8) return writer.writeAll("{\"kind\":\"bytes\"}");
    switch (@typeInfo(T)) {
        .int => |info| {
            if (info.bits != 8 and info.bits != 16 and info.bits != 32 and info.bits != 64) {
                @compileError("Unsupported message type at " ++ path ++ ": " ++ @typeName(T) ++ "; use an 8-, 16-, 32-, or 64-bit integer");
            }
            try writer.print("{{\"kind\":\"int\",\"bits\":{d},\"signed\":{s}}}", .{
                info.bits, if (info.signedness == .signed) "true" else "false",
            });
        },
        .bool => try writer.writeAll("{\"kind\":\"bool\"}"),
        .float => |info| {
            if (info.bits != 32 and info.bits != 64) {
                @compileError("Unsupported message type at " ++ path ++ ": " ++ @typeName(T) ++ "; use f32 or f64");
            }
            try writer.print("{{\"kind\":\"float\",\"bits\":{d}}}", .{info.bits});
        },
        .@"struct" => |info| {
            if (info.is_tuple) @compileError("Unsupported tuple message at " ++ path ++ "; use a struct with named fields");
            try writer.writeAll("{\"kind\":\"struct\",\"fields\":[");
            inline for (info.fields, 0..) |field, index| {
                if (index != 0) try writer.writeAll(",");
                try writer.print("{{\"name\":{f},\"type\":", .{std.json.fmt(field.name, .{})});
                try writeAt(writer, field.type, path ++ "." ++ field.name);
                try writer.writeAll("}");
            }
            try writer.writeAll("]}");
        },
        else => @compileError("Unsupported message type at " ++ path ++ ": " ++ @typeName(T)),
    }
}
