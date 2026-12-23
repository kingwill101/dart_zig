const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const ndk = b.option([]const u8, "ndk", "Path to the Android NDK");
    const android_api = b.option(u32, "android-api", "Target Android API level");
    const apple_sysroot = b.option([]const u8, "apple-sysroot", "Path to the Apple SDK sysroot (autodetected on macOS hosts)");
    const api_source = b.option([]const u8, "api-source", "Typed handler source relative to zig/");
    _ = api_source; // Accepted for hook compatibility; this build's API module is fixed.
    const dependency = b.dependency("dart_zig", .{ .target = target, .optimize = optimize, .ndk = ndk, .@"android-api" = android_api, .@"apple-sysroot" = apple_sysroot });
    // Propagate the shared build's resolved SDK sysroot before creating
    // any modules or compile steps, so every module compiles against
    // it; Zig derives system search paths from b.sysroot itself.
    if (dependency.builder.sysroot) |sdk| b.sysroot = sdk;
    const core = dependency.module("dart_zig");
    const benchmark_payload = b.createModule(.{ .root_source_file = b.path("src/benchmark_payload.zig"), .target = target, .optimize = optimize });
    const models = b.createModule(.{ .root_source_file = b.path("src/models.zig"), .target = target, .optimize = optimize });
    models.addImport("dart_zig", core);
    const application = b.createModule(.{ .root_source_file = b.path("src/application.zig"), .target = target, .optimize = optimize });
    application.addImport("dart_zig", core);
    application.addImport("models", models);
    application.addImport("benchmark_payload", benchmark_payload);
    const benchmark_external = b.createModule(.{
        .root_source_file = b.path("src/benchmark_external.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .pic = true,
    });
    benchmark_external.addImport("dart_zig", core);
    benchmark_external.addImport("benchmark_payload", benchmark_payload);
    benchmark_external.addIncludePath(dependency.path("vendor/dart"));
    // benchmark_external @imports C headers, so it needs the SDK paths
    // too; b.sysroot alone does not reach @cImport translation.
    if (dependency.builder.sysroot) |sdk| {
        benchmark_external.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        benchmark_external.addSystemFrameworkPath(.{ .cwd_relative = "/System/Library/Frameworks" });
    }
    application.addImport("benchmark_external", benchmark_external);
    application.addIncludePath(dependency.path("vendor/dart"));
    const exports = b.createModule(.{ .root_source_file = dependency.path("src/exports.zig"), .target = target, .optimize = optimize, .link_libc = true, .pic = true });
    exports.addImport("dart_zig", core);
    exports.addImport("application", application);
    if (dependency.builder.sysroot) |sdk| {
        application.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        application.addSystemFrameworkPath(.{ .cwd_relative = "/System/Library/Frameworks" });
        application.addLibraryPath(.{ .cwd_relative = "/usr/lib" });
    }
    const abi_name = @tagName(target.result.abi);
    if (target.result.os.tag == .linux and (std.mem.eql(u8, abi_name, "android") or std.mem.eql(u8, abi_name, "androideabi"))) {
        const android_api_level = b.fmt("{d}", .{android_api orelse target.result.os.version_range.linux.android});
        application.addCMacro("__ANDROID_MIN_SDK_VERSION__", android_api_level);
        exports.addCMacro("__ANDROID_MIN_SDK_VERSION__", android_api_level);
    }
    const library = b.addLibrary(.{ .name = "runtime_features_example", .linkage = .dynamic, .root_module = exports });
    // Reserve Mach-O headerpad slack for Flutter's install-name rewrite on Apple targets.
    if (target.result.os.tag.isDarwin()) {
        library.headerpad_max_install_names = true;
        if (target.result.os.tag != .macos) library.linker_allow_shlib_undefined = true;
    }
    if (dependency.builder.libc_file) |libc_file| library.setLibCFile(dependency.path(libc_file));
    b.installArtifact(library);

    const web_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const web_dependency = b.dependency("dart_zig", .{ .target = web_target, .optimize = optimize });
    const web_core = web_dependency.module("dart_zig_web");
    const web_payload = b.createModule(.{ .root_source_file = b.path("src/benchmark_payload.zig"), .target = web_target, .optimize = optimize });
    const web_models = b.createModule(.{ .root_source_file = b.path("src/models.zig"), .target = web_target, .optimize = optimize });
    web_models.addImport("dart_zig", web_core);
    const web_application = b.createModule(.{ .root_source_file = b.path("src/application.zig"), .target = web_target, .optimize = optimize, .single_threaded = true });
    web_application.addImport("dart_zig", web_core);
    web_application.addImport("models", web_models);
    web_application.addImport("benchmark_payload", web_payload);
    const web_exports = b.createModule(.{ .root_source_file = web_dependency.path("src/exports_web.zig"), .target = web_target, .optimize = optimize, .single_threaded = true });
    web_exports.addImport("dart_zig", web_core);
    web_exports.addImport("application", web_application);
    const wasm = b.addExecutable(.{ .name = "runtime_features_example", .root_module = web_exports });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;
    const wasm_step = b.step("wasm", "Build the WebAssembly asset");
    wasm_step.dependOn(&b.addInstallArtifact(wasm, .{}).step);
}
