const std = @import("std");
const android_stub = @import("src/android_stub.zig");
const apple_sysroot = @import("src/apple_sysroot.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const android_ndk = b.option([]const u8, "ndk", "Path to the Android NDK");
    const android_api = b.option(u32, "android-api", "Target Android API level");
    const apple_sdk = b.option([]const u8, "apple-sysroot", "Path to the Apple SDK sysroot (autodetected on macOS hosts)");

    const module = b.addModule("dart_zig", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .pic = true,
    });
    module.addIncludePath(b.path("vendor/dart"));
    module.addCSourceFile(.{ .file = b.path("vendor/dart/dart_api_dl.c"), .flags = &.{} });
    // NDK 30 headers require __ANDROID_MIN_SDK_VERSION__ to be defined,
    // which Zig's clang driver does not set for its reconstructed
    // android triples. Define it from the resolved API level.
    if (android_stub.isAndroidTarget(target)) {
        module.addCMacro("__ANDROID_MIN_SDK_VERSION__", b.fmt("{d}", .{android_api orelse target.result.os.version_range.linux.android}));
    }

    // Non-macOS Darwin targets (iOS and friends) cannot use Zig's bundled
    // libc headers; point the core module at the Apple SDK sysroot. The
    // resolved path is exposed as `b.sysroot` for application modules.
    if (apple_sysroot.sysroot(b, target, apple_sdk)) |sdk| {
        b.sysroot = sdk;
        module.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        module.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
        // No addLibraryPath: with b.sysroot set the linker already
        // searches the SDK's usr/lib, and an absolute -L would be
        // prefixed by the sysroot a second time.
    }

    // Compile the reusable runtime itself without inventing an application.
    const core_object = b.addObject(.{ .name = "dart_zig_core", .root_module = module });
    const android_stub_file = android_stub.libcStub(b, target, android_ndk, android_api);
    core_object.setLibCFile(android_stub_file);
    // Exposed relative to this package's root so applications resolve it
    // with dependency.path(...) regardless of where the package lives
    // (managed .dart_tool copy or a direct path dependency).
    if (android_stub_file) |stub| b.libc_file = stub.src_path.sub_path;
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
