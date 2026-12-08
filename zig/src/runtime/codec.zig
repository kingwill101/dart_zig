const std = @import("std");
const protocol = @import("protocol.zig");

/// Explicit little-endian wire codec, independent of native struct layout.
pub const Writer = struct {
    allocator: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    max_bytes: usize,

    pub fn deinit(self: *Writer) void {
        self.bytes.deinit(self.allocator);
    }

    pub fn raw(self: *Writer, value: []const u8) !void {
        if (self.bytes.items.len > self.max_bytes or value.len > self.max_bytes - self.bytes.items.len) return error.TooLarge;
        try self.bytes.appendSlice(self.allocator, value);
    }

    pub fn int(self: *Writer, comptime T: type, value: T) !void {
        var bytes: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &bytes, value, .little);
        try self.raw(&bytes);
    }

    pub fn boolean(self: *Writer, value: bool) !void {
        try self.int(u8, @intFromBool(value));
    }
    pub fn float(self: *Writer, value: f64) !void {
        try self.int(u64, @bitCast(value));
    }

    pub fn float32(self: *Writer, value: f32) !void {
        try self.int(u32, @bitCast(value));
    }

    pub fn blob(self: *Writer, value: []const u8) !void {
        if (value.len > std.math.maxInt(u32)) return error.TooLarge;
        try self.int(u32, @intCast(value.len));
        try self.raw(value);
    }

    pub fn string(self: *Writer, value: []const u8) !void {
        if (!std.unicode.utf8ValidateSlice(value)) return error.InvalidUtf8;
        try self.blob(value);
    }

    /// Encodes a protocol value by walking its Zig fields in declaration order.
    pub fn encode(self: *Writer, input: anytype) !void {
        const T = @TypeOf(input);
        if (T == void) return;
        if (T == protocol.Text) return self.string(input.bytes);
        if (T == []const u8) return self.blob(input);
        switch (@typeInfo(T)) {
            .int => try self.int(T, input),
            .bool => try self.boolean(input),
            .float => switch (@bitSizeOf(T)) {
                32 => try self.float32(input),
                64 => try self.float(input),
                else => @compileError("Unsupported protocol float width"),
            },
            .@"enum" => |info| {
                if (!info.is_exhaustive) @compileError("Nonexhaustive protocol enums are unsupported");
                try self.int(wireIntType(info.tag_type), @intCast(@intFromEnum(input)));
            },
            .@"union" => |info| {
                const Tag = info.tag_type orelse @compileError("Untagged protocol unions are unsupported");
                const tag: Tag = std.meta.activeTag(input);
                try self.encode(tag);
                inline for (info.fields) |field| {
                    if (tag == @field(Tag, field.name)) try self.encode(@field(input, field.name));
                }
            },
            .optional => {
                try self.boolean(input != null);
                if (input) |value| try self.encode(value);
            },
            .array => {
                for (input) |value| try self.encode(value);
            },
            .@"struct" => |info| {
                if (info.is_tuple) @compileError("Tuple protocol values are unsupported");
                inline for (info.fields) |field| try self.encode(@field(input, field.name));
            },
            else => @compileError("Unsupported protocol value type: " ++ @typeName(T)),
        }
    }
};

/// Returned byte/string views borrow the input. Copy them before releasing it.
pub const Reader = struct {
    bytes: []const u8,
    offset: usize = 0,

    pub fn raw(self: *Reader, length: usize) ![]const u8 {
        if (length > self.bytes.len - self.offset) return error.Truncated;
        const result = self.bytes[self.offset..][0..length];
        self.offset += length;
        return result;
    }

    pub fn int(self: *Reader, comptime T: type) !T {
        const bytes = try self.raw(@sizeOf(T));
        return std.mem.readInt(T, bytes[0..@sizeOf(T)], .little);
    }

    pub fn boolean(self: *Reader) !bool {
        return switch (try self.int(u8)) {
            0 => false,
            1 => true,
            else => error.InvalidBoolean,
        };
    }
    pub fn float(self: *Reader) !f64 {
        return @bitCast(try self.int(u64));
    }
    pub fn float32(self: *Reader) !f32 {
        return @bitCast(try self.int(u32));
    }

    pub fn blob(self: *Reader) ![]const u8 {
        return self.raw(try self.int(u32));
    }
    pub fn string(self: *Reader) ![]const u8 {
        const value = try self.blob();
        if (!std.unicode.utf8ValidateSlice(value)) return error.InvalidUtf8;
        return value;
    }
    pub fn finish(self: *Reader) !void {
        if (self.offset != self.bytes.len) return error.TrailingBytes;
    }

    /// Decodes a protocol value using the same field order as [Writer.encode].
    pub fn decode(self: *Reader, comptime T: type) !T {
        if (T == void) return;
        if (T == protocol.Text) return .{ .bytes = try self.string() };
        if (T == []const u8) return try self.blob();
        return switch (@typeInfo(T)) {
            .int => try self.int(T),
            .bool => try self.boolean(),
            .float => switch (@bitSizeOf(T)) {
                32 => try self.float32(),
                64 => try self.float(),
                else => @compileError("Unsupported protocol float width"),
            },
            .@"enum" => |info| blk: {
                if (!info.is_exhaustive) @compileError("Nonexhaustive protocol enums are unsupported");
                const tag_value = try self.int(wireIntType(info.tag_type));
                inline for (info.fields) |field| {
                    if (tag_value == field.value) break :blk @field(T, field.name);
                }
                return error.InvalidTag;
            },
            .@"union" => |info| blk: {
                const Tag = info.tag_type orelse @compileError("Untagged protocol unions are unsupported");
                const tag = try self.decode(Tag);
                inline for (info.fields) |field| {
                    if (tag == @field(Tag, field.name)) break :blk @unionInit(T, field.name, try self.decode(field.type));
                }
                return error.InvalidTag;
            },
            .optional => |info| blk: {
                if (!try self.boolean()) break :blk null;
                break :blk try self.decode(info.child);
            },
            .array => |info| blk: {
                var result: T = undefined;
                for (&result) |*value| value.* = try self.decode(info.child);
                if (comptime info.sentinel()) |sentinel| result[info.len] = sentinel;
                break :blk result;
            },
            .@"struct" => |info| blk: {
                if (info.is_tuple) @compileError("Tuple protocol values are unsupported");
                if (info.fields.len == 0) break :blk .{};
                var result: T = undefined;
                inline for (info.fields) |field| {
                    @field(result, field.name) = try self.decode(field.type);
                }
                break :blk result;
            },
            else => @compileError("Unsupported protocol value type: " ++ @typeName(T)),
        };
    }
};

test "enum and tagged union values use normalized explicit tags" {
    const Color = enum(u2) { red = 0, blue = 2 };
    const Choice = union(enum(u2)) { empty, number: u8, color: Color };
    var writer: Writer = .{ .allocator = std.testing.allocator, .max_bytes = 64 };
    defer writer.deinit();
    try writer.encode(Color.blue);
    try writer.encode(Choice{ .number = 9 });
    try std.testing.expectEqual(@as(usize, 3), writer.bytes.items.len);
    try std.testing.expectEqual(@as(u8, 2), writer.bytes.items[0]);
    try std.testing.expectEqual(@as(u8, 1), writer.bytes.items[1]);
    try std.testing.expectEqual(@as(u8, 9), writer.bytes.items[2]);
    var reader: Reader = .{ .bytes = writer.bytes.items };
    try std.testing.expectEqual(Color.blue, try reader.decode(Color));
    try std.testing.expectEqual(@as(u8, 9), (try reader.decode(Choice)).number);
    try reader.finish();
    var unknown: Reader = .{ .bytes = &.{ 7, 3 } };
    try std.testing.expectError(error.InvalidTag, unknown.decode(Choice));
}

/// Shared tag-width rule for runtime codecs and generated metadata.
pub fn wireIntType(comptime T: type) type {
    if (T == usize or T == isize) @compileError("Enum tags must use fixed-width integers");
    const info = @typeInfo(T).int;
    const bits = info.bits;
    if (info.signedness == .signed) {
        if (bits <= 8) return i8;
        if (bits <= 16) return i16;
        if (bits <= 32) return i32;
    } else {
        if (bits <= 8) return u8;
        if (bits <= 16) return u16;
        if (bits <= 32) return u32;
    }
    @compileError("Enum/union tag width over 32 bits is unsupported");
}
