const std = @import("std");
const builtin = @import("builtin");

pub fn build(b: *std.Build) void {
    // Resolve the host without a libc version so Zig uses its bundled glibc
    // CRT. The host CRT from GCC 16 carries .sframe relocations Zig cannot
    // link. Pass -Dtarget to cross-compile.
    const target = b.standardTargetOptions(.{
        .default_target = .{
            .cpu_arch = builtin.cpu.arch,
            .os_tag = builtin.os.tag,
            .abi = builtin.abi,
        },
    });
    const optimize = b.standardOptimizeOption(.{});
    const dart_dll = b.option(
        []const u8,
        "dart-dll",
        "Extracted dart_shared_library release (default: .dart_tool/dart_dll)",
    ) orelse ".dart_tool/dart_dll";

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const lib_dir = b.path(b.fmt("{s}/bin", .{dart_dll}));
    // The vendored headers are newer than the fetched VM library and win
    // for `dart_api.h`. The fetched include dir stays second only for
    // `dart_dll.h`, which is not vendored.
    module.addIncludePath(b.path("../../zig/vendor/dart"));
    module.addIncludePath(b.path(b.fmt("{s}/include", .{dart_dll})));
    module.addLibraryPath(lib_dir);
    module.linkSystemLibrary("dart_dll", .{});
    module.addRPath(lib_dir);

    const exe = b.addExecutable(.{
        .name = "dart_embedding_example",
        .root_module = module,
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addArg(b.pathFromRoot("dart/main.dart"));
    // An empty package config keeps the embedded script outside the host
    // package's language version (the prebuilt VM is older than this repo's).
    run.addArg(b.pathFromRoot("dart/package_config.json"));
    const run_step = b.step("run", "Run the embedded Dart example");
    run_step.dependOn(&run.step);
}
