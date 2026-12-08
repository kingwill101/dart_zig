const std = @import("std");
const registry_mod = @import("object_registry.zig");
const Registry = registry_mod.Registry;
const Entry = registry_mod.Entry;

const Box = struct {
    entry: Entry,
    value: u32,
    destroyed: *u32,

    fn destroy(entry: *Entry) void {
        const box: *Box = @fieldParentPtr("entry", entry);
        box.destroyed.* += 1;
        box.entry.allocator.destroy(box);
    }

    fn create(allocator: std.mem.Allocator, value: u32, destroyed: *u32) !*Box {
        const box = try allocator.create(Box);
        box.* = .{
            .entry = .{
                .allocator = allocator,
                .data = @ptrCast(&box.value),
                .type_tag = registry_mod.typeTag(Box),
                .destroy = destroy,
            },
            .value = value,
            .destroyed = destroyed,
        };
        return box;
    }
};

const Other = struct {};

test "bounded insertion failure leaves entry ownership with caller" {
    var registry = try Registry.create(std.testing.allocator, 1);
    defer registry.deinit();
    var destroyed: u32 = 0;
    const first = try Box.create(std.testing.allocator, 1, &destroyed);
    _ = try registry.insert(&first.entry);
    const second = try Box.create(std.testing.allocator, 2, &destroyed);
    try std.testing.expectError(error.Full, registry.insert(&second.entry));
    try std.testing.expectEqual(@as(u32, 0), destroyed);
    Box.destroy(&second.entry);
}

test "remove and reuse rejects stale generation" {
    var registry = try Registry.create(std.testing.allocator, 1);
    defer registry.deinit();
    var destroyed: u32 = 0;
    const first = try Box.create(std.testing.allocator, 1, &destroyed);
    const stale = try registry.insert(&first.entry);
    try registry.remove(stale, registry_mod.typeTag(Box));
    const second = try Box.create(std.testing.allocator, 2, &destroyed);
    const current = try registry.insert(&second.entry);
    try std.testing.expectEqual(stale.index, current.index);
    try std.testing.expect(stale.generation != current.generation);
    try std.testing.expectError(error.StaleHandle, registry.acquire(stale, registry_mod.typeTag(Box)));
}

test "owner and type mismatches are rejected" {
    var one = try Registry.create(std.testing.allocator, 1);
    defer one.deinit();
    var two = try Registry.create(std.testing.allocator, 1);
    defer two.deinit();
    var destroyed: u32 = 0;
    const box = try Box.create(std.testing.allocator, 1, &destroyed);
    const id = try one.insert(&box.entry);
    const second_box = try Box.create(std.testing.allocator, 2, &destroyed);
    const other_id = try two.insert(&second_box.entry);
    try std.testing.expectEqual(id.index, other_id.index);
    try std.testing.expectEqual(id.generation, other_id.generation);
    try std.testing.expectError(error.WrongOwner, two.acquire(id, registry_mod.typeTag(Box)));
    try std.testing.expectError(error.WrongType, one.acquire(id, registry_mod.typeTag(Other)));
}

test "removal defers destruction until lease release and deinit drops entries" {
    var registry = try Registry.create(std.testing.allocator, 2);
    var destroyed: u32 = 0;
    const box = try Box.create(std.testing.allocator, 1, &destroyed);
    const id = try registry.insert(&box.entry);
    var lease = try registry.acquire(id, registry_mod.typeTag(Box));
    try registry.remove(id, registry_mod.typeTag(Box));
    try std.testing.expectEqual(@as(u32, 0), destroyed);
    lease.release();
    try std.testing.expectEqual(@as(u32, 1), destroyed);
    const remaining = try Box.create(std.testing.allocator, 2, &destroyed);
    _ = try registry.insert(&remaining.entry);
    registry.deinit();
    try std.testing.expectEqual(@as(u32, 2), destroyed);
}
