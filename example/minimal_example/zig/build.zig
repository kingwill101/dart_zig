const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exports = b.createModule(.{ .root_source_file = b.path("src/exports.zig"), .target = target, .optimize = optimize, .pic = true });
    const library = b.addLibrary(.{ .name = "minimal_example", .linkage = .dynamic, .root_module = exports });
    // Reserve Mach-O headerpad slack for Flutter's install-name rewrite on Apple targets.
    // Current Apple SDKs also dropped the dyld symbol std.debug references
    // on iOS, so tolerate that one undefined symbol at link time.
    if (target.result.os.tag.isDarwin()) {
        library.headerpad_max_install_names = true;
        library.linker_allow_shlib_undefined = true;
    }
    b.installArtifact(library);
}
