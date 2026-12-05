const dz = @import("dart_zig");

pub const events = dz.events.define(.{
    .status = dz.state(bool),
});

pub fn health(context: *dz.Context) !bool {
    try context.check();
    try context.emit(events.status, true);
    return true;
}

pub fn add(a: i64, b: i64) !i64 {
    const sum = @addWithOverflow(a, b);
    if (sum[1] != 0) return error.Overflow;
    return sum[0];
}

pub fn subtract(context: *dz.Context, a: i64, b: i64) !i64 {
    try context.check();
    const difference = @subWithOverflow(a, b);
    if (difference[1] != 0) return error.Overflow;
    return difference[0];
}
