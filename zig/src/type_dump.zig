const std = @import("std");
const wire = @import("dart_zig").protocol;
const callbacks = @import("dart_zig").callbacks;

/// Describes wire types for the Dart endpoint generator.
pub fn write(writer: anytype, comptime T: type) !void {
    return writeAt(writer, T, @typeName(T), .{});
}

/// Includes the declaration and nested field path in unsupported-type errors.
pub fn writeAt(writer: anytype, comptime T: type, comptime path: []const u8, comptime objects: anytype) !void {
    inline for (@typeInfo(@TypeOf(objects)).@"struct".fields) |field| {
        const ObjT = @field(objects, field.name);
        if (T == ObjT)
            @compileError("Bare object type at " ++ path ++ " is unsupported; use dz.ObjectRef(" ++ @typeName(T) ++ ")");
        if (comptime isObjectRef(T)) {
            if (T.ObjectType == ObjT) {
                try writer.print("{{\"kind\":\"object\",\"name\":{f}}}", .{std.json.fmt(field.name, .{})});
                return;
            }
        }
    }
    if (T == usize or T == isize)
        @compileError("Wire types must use fixed-width integers, not usize/isize: " ++ path);
    if (comptime callbacks.isCallback(T)) @compileError("Callback at " ++ path ++ " must be a top-level handler parameter");
    if (comptime callbacks.isDeferred(T)) @compileError("Deferred at " ++ path ++ " must be the handler result");
    if (T == wire.Text) return writer.writeAll("{\"kind\":\"text\"}");
    if (T == wire.Empty) return writer.writeAll("{\"kind\":\"empty\"}");
    if (T == void) return writer.writeAll("{\"kind\":\"empty\"}");
    if (T == []const u8) return writer.writeAll("{\"kind\":\"bytes\"}");
    switch (@typeInfo(T)) {
        .optional => |info| {
            try writer.writeAll("{\"kind\":\"optional\",\"type\":");
            try writeAt(writer, info.child, path ++ ".optional", objects);
            try writer.writeAll("}");
        },
        .array => |info| {
            try writer.print("{{\"kind\":\"array\",\"length\":{d},\"type\":", .{info.len});
            try writeAt(writer, info.child, path ++ "[]", objects);
            try writer.writeAll("}");
        },
        .pointer => |info| {
            if (info.size != .slice)
                @compileError("Unsupported pointer type at " ++ path ++ ": " ++ @typeName(T) ++ "; use a slice");
            if (T != if (info.is_const) []const info.child else []info.child)
                @compileError("Sentinel or qualified slice at " ++ path ++ " is unsupported");
            if (@sizeOf(info.child) == 0)
                @compileError("Slice of empty values at " ++ path ++ " is unsupported");
            try writer.writeAll("{\"kind\":\"slice\",\"type\":");
            try writeAt(writer, info.child, path ++ "[]", objects);
            try writer.writeAll("}");
        },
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
        .@"enum" => |info| {
            if (info.fields.len == 0) @compileError("Empty enum at " ++ path ++ " is unsupported");
            const name = nominalName(T, path);
            const bits = wireTagBits(info.tag_type, path);
            try writer.print("{{\"kind\":\"enum\",\"name\":{f},\"identity\":{f},\"qualifiedName\":{f},\"bits\":{d},\"signed\":{s},\"exhaustive\":{s},\"cases\":[", .{
                std.json.fmt(name, .{}),
                std.json.fmt(nominalIdentity(T), .{}),
                std.json.fmt(@typeName(T), .{}),
                bits,
                if (@typeInfo(info.tag_type).int.signedness == .signed) "true" else "false",
                if (info.is_exhaustive) "true" else "false",
            });
            inline for (info.fields, 0..) |field, index| {
                if (index != 0) try writer.writeAll(",");
                try writer.print("{{\"name\":{f},\"value\":{d}}}", .{
                    std.json.fmt(field.name, .{}), @intFromEnum(@field(T, field.name)),
                });
            }
            try writer.writeAll("]}");
        },
        .@"union" => |info| {
            if (info.fields.len == 0) @compileError("Empty union at " ++ path ++ " is unsupported");
            if (info.tag_type == null) @compileError("Untagged union at " ++ path ++ " is unsupported");
            const name = nominalName(T, path);
            const Tag = info.tag_type.?;
            const bits = wireTagBits(Tag, path);
            try writer.print("{{\"kind\":\"union\",\"name\":{f},\"identity\":{f},\"qualifiedName\":{f},\"bits\":{d},\"signed\":{s},\"cases\":[", .{
                std.json.fmt(name, .{}),
                std.json.fmt(nominalIdentity(T), .{}),
                std.json.fmt(@typeName(T), .{}),
                bits,
                if (@typeInfo(Tag).@"enum".tag_type != void and @typeInfo(@typeInfo(Tag).@"enum".tag_type).int.signedness == .signed) "true" else "false",
            });
            inline for (info.fields, 0..) |field, index| {
                if (index != 0) try writer.writeAll(",");
                try writer.print("{{\"name\":{f},\"value\":{d},\"type\":", .{
                    std.json.fmt(field.name, .{}), @intFromEnum(@field(Tag, field.name)),
                });
                try writeAt(writer, field.type, path ++ "." ++ field.name, objects);
                try writer.writeAll("}");
            }
            try writer.writeAll("]}");
        },
        .@"struct" => |info| {
            if (info.is_tuple) @compileError("Unsupported tuple message at " ++ path ++ "; use a struct with named fields");
            try writer.writeAll("{\"kind\":\"struct\",\"fields\":[");
            inline for (info.fields, 0..) |field, index| {
                if (index != 0) try writer.writeAll(",");
                try writer.print("{{\"name\":{f},\"type\":", .{std.json.fmt(field.name, .{})});
                try writeAt(writer, field.type, path ++ "." ++ field.name, objects);
                try writer.writeAll("}");
            }
            try writer.writeAll("]}");
        },
        else => @compileError("Unsupported message type at " ++ path ++ ": " ++ @typeName(T)),
    }
}

// @typeName alone can alias distinct types from a/schema.zig and a.schema.zig.
// A marker specialized on the actual type supplies a per-dump identity. Its
// compiler-generated name is never used as a public Dart name or wire value.
fn nominalIdentity(comptime T: type) []const u8 {
    const Marker = struct {
        const Underlying = T;
    };
    return @typeName(Marker);
}

fn nominalName(comptime T: type, comptime path: []const u8) []const u8 {
    return comptime blk: {
        const full = @typeName(T);
        const dot = std.mem.lastIndexOfScalar(u8, full, '.') orelse {
            @compileError("Anonymous enum/union at " ++ path ++ " is unsupported (" ++ full ++ "); declare a named const type");
        };
        const name = full[dot + 1 ..];
        if (std.mem.indexOfScalar(u8, name, '(') != null or std.mem.indexOfScalar(u8, name, ':') != null or
            std.mem.indexOf(u8, name, "__enum_") != null or std.mem.indexOf(u8, name, "__union_") != null)
        {
            @compileError("Anonymous enum/union at " ++ path ++ " is unsupported (" ++ full ++ "); declare a named const type");
        }
        break :blk name;
    };
}

fn wireTagBits(comptime T: type, comptime path: []const u8) u16 {
    if (@typeInfo(T) == .@"enum" and !@typeInfo(T).@"enum".is_exhaustive)
        @compileError("Nonexhaustive union tag at " ++ path ++ " is unsupported");
    const Raw = if (@typeInfo(T) == .@"enum") @typeInfo(T).@"enum".tag_type else T;
    return @bitSizeOf(@import("dart_zig").codec.wireIntType(Raw));
}

fn isObjectRef(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => @hasDecl(T, "dart_zig_object_ref") and @hasDecl(T, "ObjectType"),
        else => false,
    };
}
