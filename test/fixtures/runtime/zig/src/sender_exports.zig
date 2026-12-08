const fixture = @import("sender_fixture.zig");

export fn test_web_sender_emit(value: u8) u32 {
    return fixture.emitStatus(value);
}

export fn test_web_sender_release() void {
    fixture.release();
}
