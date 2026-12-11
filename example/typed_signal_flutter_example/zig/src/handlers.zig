const dz = @import("dart_zig");

pub const MyMessage = struct {
    currentNumber: i32,
    otherBool: bool,
};

pub const events = dz.events.define(.{
    .myMessage = dz.signal(MyMessage),
});

pub fn publish(context: *dz.Context, number: i32) !void {
    try context.emit(events.myMessage, MyMessage{
        .currentNumber = number,
        .otherBool = @import("value.zig").otherBool(number),
    });
}
