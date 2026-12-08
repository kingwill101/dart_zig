const std = @import("std");
const builtin = @import("builtin");
const Table = @import("handles.zig").HandleTable(*Entry, destroyEntry);

/// Identity is scoped to one asset/session. The owner field detects stale or
/// accidentally mixed identities; it is not a security capability.
pub const Identity = struct {
    owner: u32,
    index: u32,
    generation: u32,
};

pub const Entry = struct {
    allocator: std.mem.Allocator,
    data: *anyopaque,
    type_tag: *const anyopaque,
    destroy: *const fn (*Entry) void,
    mutex: @import("../mutex.zig").Mutex = .{},
};

fn destroyEntry(entry: *Entry) void {
    entry.destroy(entry);
}

const OwnerCounter = if (builtin.single_threaded)
    @import("single_thread_value.zig").Value(u32)
else
    std.atomic.Value(u32);
var next_owner: OwnerCounter = OwnerCounter.init(1);

fn allocateOwner() !u32 {
    var current = next_owner.load(.monotonic);
    while (true) {
        if (current == 0) return error.OwnerIdsExhausted;
        const next = if (current == std.math.maxInt(u32)) 0 else current + 1;
        if (next_owner.cmpxchgWeak(current, next, .monotonic, .monotonic)) |observed| {
            current = observed;
        } else {
            return current;
        }
    }
}

pub fn typeTag(comptime T: type) *const anyopaque {
    const marker = struct {
        const Object = T;
        var value: u8 = 0;
    };
    return @ptrCast(&marker.value);
}

pub const Registry = struct {
    allocator: std.mem.Allocator,
    owner: u32,
    table: Table,

    pub fn create(allocator: std.mem.Allocator, capacity: u32) !*Registry {
        const owner = try allocateOwner();
        const registry = try allocator.create(Registry);
        errdefer allocator.destroy(registry);
        registry.* = .{
            .allocator = allocator,
            .owner = owner,
            .table = try Table.init(allocator, capacity),
        };
        return registry;
    }

    pub fn insert(self: *Registry, entry: *Entry) !Identity {
        const handle = try self.table.insert(entry);
        return unpack(self.owner, handle);
    }

    pub fn acquire(self: *Registry, identity: Identity, expected_type: *const anyopaque) !Table.Lease {
        if (identity.owner != self.owner) return error.WrongOwner;
        var lease = try self.table.acquire(pack(identity));
        if (lease.value.*.type_tag != expected_type) {
            lease.release();
            return error.WrongType;
        }
        return lease;
    }

    pub fn remove(self: *Registry, identity: Identity, expected_type: *const anyopaque) !void {
        var lease = try self.acquire(identity, expected_type);
        defer lease.release();
        try self.table.remove(pack(identity));
    }

    pub fn deinit(self: *Registry) void {
        self.table.deinit();
        const allocator = self.allocator;
        allocator.destroy(self);
    }
};

fn pack(identity: Identity) u64 {
    return (@as(u64, identity.generation) << 32) | identity.index;
}

fn unpack(owner: u32, handle: u64) Identity {
    return .{ .owner = owner, .index = @truncate(handle), .generation = @truncate(handle >> 32) };
}
