const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dependency = b.dependency("dart_zig", .{ .target = target, .optimize = optimize });
    const core = dependency.module("dart_zig");
    const application = b.createModule(.{ .root_source_file = b.path("src/handlers.zig"), .target = target, .optimize = optimize });
    application.addImport("dart_zig", core);
    const exports = b.createModule(.{ .root_source_file = dependency.path("src/exports.zig"), .target = target, .optimize = optimize, .link_libc = true, .pic = true });
    exports.addImport("dart_zig", core);
    exports.addImport("application", application);
    const library = b.addLibrary(.{ .name = "fractal_flutter_example", .linkage = .dynamic, .root_module = exports });
    if (isAndroidTarget(target)) library.setLibCFile(androidLibcStub(b, target));
    b.installArtifact(library);

    const web_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const web_dependency = b.dependency("dart_zig", .{ .target = web_target, .optimize = optimize });
    const web_core = web_dependency.module("dart_zig_web");
    const web_application = b.createModule(.{ .root_source_file = b.path("src/handlers.zig"), .target = web_target, .optimize = optimize, .single_threaded = true });
    web_application.addImport("dart_zig", web_core);
    const web_exports = b.createModule(.{ .root_source_file = web_dependency.path("src/exports_web.zig"), .target = web_target, .optimize = optimize, .single_threaded = true });
    web_exports.addImport("dart_zig", web_core);
    web_exports.addImport("application", web_application);
    const wasm = b.addExecutable(.{ .name = "fractal_flutter_example", .root_module = web_exports });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.export_memory = true;
    const wasm_step = b.step("wasm", "Build the WebAssembly asset");
    wasm_step.dependOn(&b.addInstallArtifact(wasm, .{}).step);
}

fn isAndroidTarget(target: std.Build.ResolvedTarget) bool {
    const abi_name = @tagName(target.result.abi);
    return target.result.os.tag == .linux and
        (std.mem.eql(u8, abi_name, "android") or std.mem.eql(u8, abi_name, "androideabi"));
}

/// Zig no longer bundles Android libc stubs, so Android builds point the
/// compiler at the NDK sysroot through a generated libc stub file. The
/// NDK path comes from `-Dndk`, the environment, the project's Android
/// `local.properties`, or the default SDK location. `-Dandroid-api`
/// overrides the target API level; the nearest sysroot lib directory at
/// or below it is used.
fn androidLibcStub(b: *std.Build, target: std.Build.ResolvedTarget) std.Build.LazyPath {
    const ndk = b.option([]const u8, "ndk", "Path to the Android NDK") orelse
        findAndroidNdk(b) orelse
        @panic("Android build requires an NDK: pass -Dndk=<path>, set ANDROID_NDK_HOME, or install one under your Android SDK");
    const api = b.option(u32, "android-api", "Target Android API level; the nearest sysroot lib directory at or below it is used") orelse
        target.result.os.version_range.linux.android;
    const triple_dir: []const u8 = switch (target.result.cpu.arch) {
        .aarch64 => "aarch64-linux-android",
        .arm => "arm-linux-androideabi",
        .x86_64 => "x86_64-linux-android",
        else => @panic("unsupported Android architecture"),
    };
    const prebuilt: []const u8 = switch (@import("builtin").os.tag) {
        .linux => "linux-x86_64",
        .macos => if (@import("builtin").cpu.arch == .aarch64) "darwin-arm64" else "darwin-x86_64",
        else => @panic("unsupported host OS for Android NDK sysroot"),
    };
    const sysroot = b.pathJoin(&.{ ndk, "toolchains", "llvm", "prebuilt", prebuilt, "sysroot" });
    const include_dir = b.pathJoin(&.{ sysroot, "usr/include" });
    const triple_include_dir = b.pathJoin(&.{ sysroot, "usr/include", triple_dir });
    const crt_dir = b.pathJoin(&.{ sysroot, "usr/lib", triple_dir, b.fmt("{d}", .{pickAndroidApi(b, sysroot, triple_dir, api)}) });
    const contents = b.fmt(
        "sys_include_dir={s}\ninclude_dir={s}\ncrt_dir={s}\nmsvc_lib_dir=\nkernel32_lib_dir=\ngcc_dir=\n",
        .{ include_dir, triple_include_dir, crt_dir },
    );
    return b.addWriteFiles().add("android-libc.stub", contents);
}

fn envVar(b: *std.Build, name: []const u8) ?[]const u8 {
    if (@hasField(std.Build.Graph, "environ_map")) {
        return b.graph.environ_map.get(name);
    }
    return std.process.getEnvVarOwned(b.allocator, name) catch null;
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    if (value) |text| return if (text.len == 0) null else text;
    return null;
}

/// Resolves the NDK from the environment, the project's Android
/// `local.properties`, or the default Android SDK location.
fn findAndroidNdk(b: *std.Build) ?[]const u8 {
    inline for (.{ "ANDROID_NDK_HOME", "ANDROID_NDK_ROOT", "NDK_HOME" }) |name| {
        if (nonEmpty(envVar(b, name))) |value| return value;
    }
    const sdk = nonEmpty(envVar(b, "ANDROID_HOME")) orelse
        nonEmpty(envVar(b, "ANDROID_SDK_ROOT")) orelse
        nonEmpty(localProperty(b, "sdk.dir")) orelse
        defaultAndroidSdk(b);
    if (sdk) |path| {
        if (newestNdk(b, path)) |ndk| return ndk;
    }
    return nonEmpty(localProperty(b, "ndk.dir"));
}

fn defaultAndroidSdk(b: *std.Build) ?[]const u8 {
    const home = nonEmpty(envVar(b, "HOME")) orelse return null;
    const candidates = [_][]const u8{
        b.pathJoin(&.{ home, "Android", "Sdk" }),
        b.pathJoin(&.{ home, "Library", "Android", "sdk" }),
    };
    for (candidates) |candidate| {
        if (androidDirExists(b, candidate)) return candidate;
    }
    return null;
}

/// Reads `key=value` from the Flutter project's `android/local.properties`.
fn localProperty(b: *std.Build, key: []const u8) ?[]const u8 {
    const root = b.build_root.path orelse return null;
    const candidates = [_][]const u8{
        b.pathJoin(&.{ root, "..", "android", "local.properties" }),
        b.pathJoin(&.{ root, "android", "local.properties" }),
    };
    for (candidates) |candidate| {
        const contents = readTextFile(b, candidate) orelse continue;
        var lines = std.mem.splitScalar(u8, contents, '\n');
        while (lines.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (trimmed.len == 0 or trimmed[0] == '#') continue;
            const separator = std.mem.indexOfScalar(u8, trimmed, '=') orelse continue;
            const name = std.mem.trim(u8, trimmed[0..separator], " \t");
            if (!std.mem.eql(u8, name, key)) continue;
            return b.dupe(std.mem.trim(u8, trimmed[separator + 1 ..], " \t"));
        }
    }
    return null;
}

fn readTextFile(b: *std.Build, path: []const u8) ?[]const u8 {
    if (@hasField(std.Build.Graph, "io")) {
        const io = b.graph.io;
        const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
        defer file.close(io);
        var buffer: [4096]u8 = undefined;
        var reader = file.reader(io, &buffer);
        return reader.interface.allocRemaining(b.allocator, .limited(1 << 20)) catch null;
    }
    const file = std.fs.openFileAbsolute(path, .{}) catch return null;
    defer file.close();
    return file.readToEndAlloc(b.allocator, 1 << 20) catch null;
}

/// Newest NDK under `<sdk>/ndk`, compared as text like the Dart hook does.
fn newestNdk(b: *std.Build, sdk: []const u8) ?[]const u8 {
    const ndk_root = b.pathJoin(&.{ sdk, "ndk" });
    var best: ?[]const u8 = null;
    if (@hasField(std.Build.Graph, "io")) {
        const io = b.graph.io;
        var dir = std.Io.Dir.openDirAbsolute(io, ndk_root, .{ .iterate = true }) catch return null;
        defer dir.close(io);
        var iterator = dir.iterate();
        while (iterator.next(io) catch null) |entry| {
            if (entry.kind != .directory) continue;
            if (best == null or std.mem.order(u8, best.?, entry.name) == .lt) {
                best = b.dupe(entry.name);
            }
        }
    } else {
        var dir = std.fs.openDirAbsolute(ndk_root, .{ .iterate = true }) catch return null;
        defer dir.close();
        var iterator = dir.iterate();
        while (iterator.next() catch null) |entry| {
            if (entry.kind != .directory) continue;
            if (best == null or std.mem.order(u8, best.?, entry.name) == .lt) {
                best = b.dupe(entry.name);
            }
        }
    }
    if (best) |name| return b.pathJoin(&.{ ndk_root, name });
    return null;
}

/// Nearest API lib directory at or below `target_api` under the sysroot.
fn pickAndroidApi(b: *std.Build, sysroot: []const u8, triple_dir: []const u8, target_api: u32) u32 {
    var chosen = target_api;
    while (chosen > 0) : (chosen -= 1) {
        const candidate = b.pathJoin(&.{ sysroot, "usr/lib", triple_dir, b.fmt("{d}", .{chosen}) });
        if (androidDirExists(b, candidate)) break;
    }
    if (chosen == 0) @panic("No Android API lib directory at or below the target API level in the NDK sysroot. Check -Dandroid-api and -Dndk.");
    return chosen;
}

fn androidDirExists(b: *std.Build, path: []const u8) bool {
    if (@hasField(std.Build.Graph, "io")) {
        var dir = std.Io.Dir.openDirAbsolute(b.graph.io, path, .{}) catch return false;
        dir.close(b.graph.io);
        return true;
    }
    var dir = std.fs.openDirAbsolute(path, .{}) catch return false;
    dir.close();
    return true;
}
