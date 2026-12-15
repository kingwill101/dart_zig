const std = @import("std");

const c = @cImport({
    @cInclude("dart_api.h");
});

/// Mirrors `DartDllConfig` from the dart_shared_library header. The struct is
/// declared here instead of imported because the header is C++.
const DartDllConfig = extern struct {
    start_service_isolate: bool,
    service_port: c_int,
};

// Thin wrappers around the Dart VM embedding API, provided by libdart_dll.
extern fn DartDll_Initialize(config: *const DartDllConfig) bool;
extern fn DartDll_LoadScript(script_uri: [*:0]const u8, package_config: ?[*:0]const u8, isolate_data: ?*anyopaque) c.Dart_Isolate;
extern fn DartDll_RunMain(library: c.Dart_Handle) c.Dart_Handle;
extern fn DartDll_DrainMicrotaskQueue() c.Dart_Handle;
extern fn DartDll_Shutdown() bool;

fn check(handle: c.Dart_Handle) !void {
    if (c.Dart_IsError(handle)) {
        std.log.err("Dart error: {s}", .{c.Dart_GetError(handle)});
        return error.DartError;
    }
}

pub fn main(init: std.process.Init.Minimal) !void {
    const allocator = std.heap.c_allocator;
    var args = init.args.iterate();
    _ = args.next();
    const script = args.next() orelse "dart/main.dart";
    const package_config = args.next();

    const script_z = try allocator.dupeZ(u8, script);
    defer allocator.free(script_z);
    const package_config_z = if (package_config) |path| try allocator.dupeZ(u8, path) else null;
    defer if (package_config_z) |path| allocator.free(path);
    const package_config_ptr: ?[*:0]const u8 = if (package_config_z) |path| path.ptr else null;

    // 1. Start the Dart VM. It stays alive for the process lifetime.
    var config = DartDllConfig{ .start_service_isolate = false, .service_port = 0 };
    if (!DartDll_Initialize(&config)) return error.DartInitialize;

    // 2. Load a Dart script and get its main isolate.
    const isolate = DartDll_LoadScript(script_z.ptr, package_config_ptr, null) orelse
        return error.DartLoadScript;

    // 3. Every call into the VM happens on its isolate thread, inside a scope.
    c.Dart_EnterIsolate(isolate);
    {
        c.Dart_EnterScope();
        defer c.Dart_ExitScope();

        // 4. Run the script's main(), then call a Dart function from Zig.
        const library = c.Dart_RootLibrary();
        try check(library);
        try check(DartDll_RunMain(library));

        const add = c.Dart_GetField(library, c.Dart_NewStringFromCString("add"));
        try check(add);
        var arguments = [_]c.Dart_Handle{
            c.Dart_NewInteger(20),
            c.Dart_NewInteger(22),
        };
        const result = c.Dart_InvokeClosure(add, arguments.len, &arguments);
        try check(result);
        var value: i64 = 0;
        try check(c.Dart_IntegerToInt64(result, &value));
        std.debug.print("Zig called Dart add(20, 22) = {d}\n", .{value});

        try check(DartDll_DrainMicrotaskQueue());
    }

    // 5. Tear the isolate down before shutting the VM down.
    c.Dart_ShutdownIsolate();
    if (!DartDll_Shutdown()) return error.DartShutdown;
}
