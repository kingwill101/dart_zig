const dz = @import("dart_zig");

pub const AttachmentMessage = struct {
    label: dz.protocol.Text,
    tag: []const u8,
};

pub const events = dz.events.define(.{
    .attachments = dz.signal(AttachmentMessage),
});

pub const AttachmentRequest = struct {
    message: AttachmentMessage,
    binary: []const u8,
};

pub fn publish(context: *dz.Context, request: AttachmentRequest) !void {
    try context.emitWithAttachment(events.attachments, request.message, request.binary);
}
