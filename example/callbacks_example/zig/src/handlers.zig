const dz = @import("dart_zig");

pub fn add(a: i64, b: i64) !i64 {
    const sum = @addWithOverflow(a, b);
    if (sum[1] != 0) return error.Overflow;
    return sum[0];
}

/// The SDK suspends this operation, not its worker, until Dart replies.
pub fn askDart(context: *dz.Context, value: i64, callback: dz.Callback(i64, i64)) !dz.Deferred(i64) {
    return callback.call(context, value);
}
