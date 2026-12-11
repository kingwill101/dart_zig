const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dependency = b.dependency("dart_zig", .{ .target = target, .optimize = optimize });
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
    application.addImport("benchmark_external", benchmark_external);
    application.addIncludePath(dependency.path("vendor/dart"));
    const exports = b.createModule(.{ .root_source_file = dependency.path("src/exports.zig"), .target = target, .optimize = optimize, .link_libc = true, .pic = true });
    exports.addImport("dart_zig", core);
    exports.addImport("application", application);
    const library = b.addLibrary(.{ .name = "runtime_features_example", .linkage = .dynamic, .root_module = exports });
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
