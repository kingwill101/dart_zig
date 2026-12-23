// dart_zig: managed-api-source
const std = @import("std");
const api_config = @import("dart_zig_config.g.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const ndk = b.option([]const u8, "ndk", "Path to the Android NDK");
    const android_api = b.option(u32, "android-api", "Target Android API level");
    const api_source = b.option([]const u8, "api-source", "Typed handler source relative to zig/ (defaults to the generated selector)") orelse api_config.source;
    const apple_sysroot = b.option([]const u8, "apple-sysroot", "Path to the Apple SDK sysroot (autodetected on macOS hosts)");
    const dependency = b.dependency("dart_zig", .{ .target = target, .optimize = optimize, .ndk = ndk, .@"android-api" = android_api, .@"apple-sysroot" = apple_sysroot });
    // Propagate the shared build's resolved SDK sysroot before creating
    // any modules or compile steps, so every module (application,
    // exports, and any C-importing helpers) compiles against it; Zig
    // derives system include/lib/framework search paths from b.sysroot.
    if (dependency.builder.sysroot) |sdk| b.sysroot = sdk;
    const core = dependency.module("dart_zig");
    const application = b.createModule(.{ .root_source_file = b.path(api_source), .target = target, .optimize = optimize });
    application.addImport("dart_zig", core);
    const exports = b.createModule(.{ .root_source_file = dependency.path("src/exports.zig"), .target = target, .optimize = optimize, .link_libc = true, .pic = true });
    exports.addImport("dart_zig", core);
    exports.addImport("application", application);
    // Point C imports at the SDK. Include paths are absolute (the
    // compiler does not prefix them); framework/library paths are
    // sysroot-rooted and prefixed by the linker via b.sysroot above
    // (absolute SDK paths there would be prefixed a second time).
    if (dependency.builder.sysroot) |sdk| {
        application.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        application.addSystemFrameworkPath(.{ .cwd_relative = "/System/Library/Frameworks" });
        application.addLibraryPath(.{ .cwd_relative = "/usr/lib" });
        exports.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        exports.addSystemFrameworkPath(.{ .cwd_relative = "/System/Library/Frameworks" });
    }
    const abi_name = @tagName(target.result.abi);
    if (target.result.os.tag == .linux and (std.mem.eql(u8, abi_name, "android") or std.mem.eql(u8, abi_name, "androideabi"))) {
        const android_api_level = b.fmt("{d}", .{android_api orelse target.result.os.version_range.linux.android});
        application.addCMacro("__ANDROID_MIN_SDK_VERSION__", android_api_level);
        exports.addCMacro("__ANDROID_MIN_SDK_VERSION__", android_api_level);
    }
    const library = b.addLibrary(.{ .name = "webdev_example", .linkage = .dynamic, .root_module = exports });
    // Flutter's code-assets packaging rewrites the install name to
    // @rpath/<name>.framework/<name> on Apple platforms. Reserve Mach-O
    // headerpad slack so install_name_tool can grow the load commands;
    // this is a no-op for non-Darwin targets. Current Apple SDKs also
    // dropped the dyld symbol std.debug references on iOS, so tolerate
    // that one undefined symbol at link time.
    if (target.result.os.tag.isDarwin()) {
        library.headerpad_max_install_names = true;
        if (target.result.os.tag != .macos) library.linker_allow_shlib_undefined = true;
    }
    if (dependency.builder.libc_file) |libc_file| library.setLibCFile(dependency.path(libc_file));
    b.installArtifact(library);

    const web_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const web_dependency = b.dependency("dart_zig", .{ .target = web_target, .optimize = optimize });
    const web_core = web_dependency.module("dart_zig_web");
    const web_application = b.createModule(.{ .root_source_file = b.path(api_source), .target = web_target, .optimize = optimize, .single_threaded = true });
    web_application.addImport("dart_zig", web_core);
    const web_exports = b.createModule(.{ .root_source_file = web_dependency.path("src/exports_web.zig"), .target = web_target, .optimize = optimize, .single_threaded = true });
    web_exports.addImport("dart_zig", web_core);
    web_exports.addImport("application", web_application);
    const wasm = b.addExecutable(.{ .name = "webdev_example", .root_module = web_exports });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;
    const wasm_step = b.step("wasm", "Build the WebAssembly asset");
    wasm_step.dependOn(&b.addInstallArtifact(wasm, .{}).step);
}

