pub const AddRequest = struct {
    a: i64,
    b: i64,
};

/// A no-input operation with a plain result; no dummy request is needed.
pub fn health() bool {
    return true;
}

/// Adds on a native worker; the runtime derives the Dart call from this signature.
pub fn add(a: i64, b: i64) !i64 {
    const sum = @addWithOverflow(a, b);
    if (sum[1] != 0) return error.Overflow;
    return sum[0];
}

/// Existing single-record requests remain supported.
pub fn addRecord(request: AddRequest) !i64 {
    return add(request.a, request.b);
}
