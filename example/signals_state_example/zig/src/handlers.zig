const dz = @import("dart_zig");

pub const events = dz.events.define(.{
    .notifications = dz.signal(dz.protocol.Text),
    .updates = dz.state(dz.protocol.Text),
});

pub fn publish(context: *dz.Context, message: dz.protocol.Text) !void {
    try context.emit(events.notifications, message);
}
