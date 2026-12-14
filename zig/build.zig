const std = @import("std");
const android_stub = @import("src/android_stub.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const android_ndk = b.option([]const u8, "ndk", "Path to the Android NDK");
    const android_api = b.option(u32, "android-api", "Target Android API level");

    const module = b.addModule("dart_zig", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .pic = true,
    });
    module.addIncludePath(b.path("vendor/dart"));
    module.addCSourceFile(.{ .file = b.path("vendor/dart/dart_api_dl.c"), .flags = &.{} });

    // Compile the reusable runtime itself without inventing an application.
    const core_object = b.addObject(.{ .name = "dart_zig_core", .root_module = module });
    const android_stub_file = android_stub.libcStub(b, target, android_ndk, android_api);
    core_object.setLibCFile(android_stub_file);
    if (android_stub_file != null) b.libc_file = "../.dart_tool/dart_zig/zig/android-libc.stub";
    b.getInstallStep().dependOn(&core_object.step);

    // Applications use the same public runtime module with a different root
    // file when they compile their WebAssembly dispatcher.
    _ = b.addModule("dart_zig_web", .{
        .root_source_file = b.path("src/root_web.zig"),
        .target = target,
        .optimize = optimize,
        .single_threaded = true,
    });

    const test_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    // Zig 0.15/0.16's standalone Debug backend can miscompile nested optional
    // union values passed by value. LLVM matches the working native-asset path.
    const tests = b.addTest(.{ .root_module = test_module, .use_llvm = true });
    const test_step = b.step("test", "Run Zig runtime tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
