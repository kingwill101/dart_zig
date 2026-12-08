const protocol = @import("protocol.zig");

/// Conservative check for data that could borrow storage from a dispatch frame.
pub fn hasBorrowedData(comptime T: type) bool {
    if (T == protocol.Text) return true;
    return switch (@typeInfo(T)) {
        .pointer, .@"fn", .@"opaque" => true,
        .array => |info| hasBorrowedData(info.child),
        .vector => |info| hasBorrowedData(info.child),
        .optional => |info| hasBorrowedData(info.child),
        .error_union => |info| hasBorrowedData(info.payload),
        .@"struct" => |info| blk: {
            inline for (info.fields) |field| {
                if (hasBorrowedData(field.type)) break :blk true;
            }
            break :blk false;
        },
        .@"union" => |info| blk: {
            inline for (info.fields) |field| {
                if (hasBorrowedData(field.type)) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}
