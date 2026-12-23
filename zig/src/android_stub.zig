const std = @import("std");

/// Returns the generated libc stub for Android targets, or null otherwise.
///
/// Zig no longer bundles Android libc stubs, so Android builds point the
/// compiler at the NDK sysroot through a generated libc stub file. The
/// NDK path comes from `-Dndk`, the environment, the project's Android
/// `local.properties`, or the default SDK location. `-Dandroid-api`
/// overrides the target API level; the nearest sysroot lib directory at
/// or below it is used.
pub fn libcStub(b: *std.Build, target: std.Build.ResolvedTarget, ndk_opt: ?[]const u8, api_opt: ?u32) ?std.Build.LazyPath {
    if (!isAndroidTarget(target)) return null;
    const ndk = ndk_opt orelse
        findAndroidNdk(b) orelse
        @panic("Android build requires an NDK: pass -Dndk=<path>, set ANDROID_NDK_HOME, or install one under your Android SDK");
    const api = api_opt orelse target.result.os.version_range.linux.android;
    const triple_dir: []const u8 = switch (target.result.cpu.arch) {
        .aarch64 => "aarch64-linux-android",
        .arm => "arm-linux-androideabi",
        .x86_64 => "x86_64-linux-android",
        else => @panic("unsupported Android architecture"),
    };
    const prebuilt: []const u8 = blk: {
        switch (@import("builtin").os.tag) {
            .linux => break :blk "linux-x86_64",
            .macos => {
                // Machines often carry the other arch's NDK prebuilt
                // (e.g. darwin-x86_64 under Rosetta on Apple Silicon);
                // the stub only names sysroot paths, so either works.
                const preferred = if (@import("builtin").cpu.arch == .aarch64) "darwin-arm64" else "darwin-x86_64";
                const fallback = if (@import("builtin").cpu.arch == .aarch64) "darwin-x86_64" else "darwin-arm64";
                const prebuilt_root = b.pathJoin(&.{ ndk, "toolchains", "llvm", "prebuilt" });
                if (androidDirExists(b, b.pathJoin(&.{ prebuilt_root, preferred }))) break :blk preferred;
                if (androidDirExists(b, b.pathJoin(&.{ prebuilt_root, fallback }))) break :blk fallback;
                break :blk preferred;
            },
            else => @panic("unsupported host OS for Android NDK sysroot"),
        }
    };
    const sysroot = b.pathJoin(&.{ ndk, "toolchains", "llvm", "prebuilt", prebuilt, "sysroot" });
    const include_dir = b.pathJoin(&.{ sysroot, "usr/include" });
    const triple_include_dir = b.pathJoin(&.{ sysroot, "usr/include", triple_dir });
    const crt_dir = b.pathJoin(&.{ sysroot, "usr/lib", triple_dir, b.fmt("{d}", .{pickAndroidApi(b, sysroot, triple_dir, api)}) });
    const contents = b.fmt(
        "sys_include_dir={s}\ninclude_dir={s}\ncrt_dir={s}\nmsvc_lib_dir=\nkernel32_lib_dir=\ngcc_dir=\n",
        .{ include_dir, triple_include_dir, crt_dir },
    );
    // Per-ABI/API file names: concurrent builds for different ABIs share
    // this package directory and must not overwrite each other's stub
    // (setLibCFile keeps the path, not a snapshot of the contents).
    const stub_name = b.fmt("android-libc-{s}-{d}.stub", .{ triple_dir, api });
    const stub_path = b.pathJoin(&.{ b.build_root.path orelse ".", stub_name });
    writeTextFile(b, stub_path, contents);
    return b.path(stub_name);
}

pub fn isAndroidTarget(target: std.Build.ResolvedTarget) bool {
    const abi_name = @tagName(target.result.abi);
    return target.result.os.tag == .linux and
        (std.mem.eql(u8, abi_name, "android") or std.mem.eql(u8, abi_name, "androideabi"));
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
    // Paths derived from build_root can be relative when zig is invoked
    // with --build-file from another directory; the Absolute APIs assert
    // on relative paths, so open relative paths against the cwd instead.
    if (@hasField(std.Build.Graph, "io")) {
        const io = b.graph.io;
        var file = if (std.fs.path.isAbsolute(path))
            std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null
        else
            std.Io.Dir.cwd().openFile(io, path, .{}) catch return null;
        defer file.close(io);
        var buffer: [4096]u8 = undefined;
        var reader = file.reader(io, &buffer);
        return reader.interface.allocRemaining(b.allocator, .limited(1 << 20)) catch null;
    }
    const file = if (std.fs.path.isAbsolute(path))
        std.fs.openFileAbsolute(path, .{}) catch return null
    else
        std.fs.cwd().openFile(path, .{}) catch return null;
    defer file.close();
    return file.readToEndAlloc(b.allocator, 1 << 20) catch null;
}

fn newestNdk(b: *std.Build, sdk: []const u8) ?[]const u8 {
    const ndk_root = b.pathJoin(&.{ sdk, "ndk" });
    var best: ?[]const u8 = null;
    if (@hasField(std.Build.Graph, "io")) {
        const io = b.graph.io;
        var dir = if (std.fs.path.isAbsolute(ndk_root))
            std.Io.Dir.openDirAbsolute(io, ndk_root, .{ .iterate = true }) catch return null
        else
            std.Io.Dir.cwd().openDir(io, ndk_root, .{ .iterate = true }) catch return null;
        defer dir.close(io);
        var iterator = dir.iterate();
        while (iterator.next(io) catch null) |entry| {
            if (entry.kind != .directory) continue;
            if (best == null or std.mem.order(u8, best.?, entry.name) == .lt) {
                best = b.dupe(entry.name);
            }
        }
    } else {
        var dir = if (std.fs.path.isAbsolute(ndk_root))
            std.fs.openDirAbsolute(ndk_root, .{ .iterate = true }) catch return null
        else
            std.fs.cwd().openDir(ndk_root, .{ .iterate = true }) catch return null;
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
        var dir = if (std.fs.path.isAbsolute(path))
            std.Io.Dir.openDirAbsolute(b.graph.io, path, .{}) catch return false
        else
            std.Io.Dir.cwd().openDir(b.graph.io, path, .{}) catch return false;
        dir.close(b.graph.io);
        return true;
    }
    var dir = if (std.fs.path.isAbsolute(path))
        std.fs.openDirAbsolute(path, .{}) catch return false
    else
        std.fs.cwd().openDir(path, .{}) catch return false;
    dir.close();
    return true;
}

fn writeTextFile(b: *std.Build, path: []const u8, contents: []const u8) void {
    if (@hasField(std.Build.Graph, "io")) {
        const io = b.graph.io;
        var file = if (std.fs.path.isAbsolute(path))
            std.Io.Dir.createFileAbsolute(io, path, .{}) catch @panic("failed to write Android libc stub file")
        else
            std.Io.Dir.cwd().createFile(io, path, .{}) catch @panic("failed to write Android libc stub file");
        defer file.close(io);
        _ = file.writeStreaming(io, "", &.{contents}, 1) catch @panic("failed to write Android libc stub file");
        return;
    }
    const file = if (std.fs.path.isAbsolute(path))
        std.fs.createFileAbsolute(path, .{}) catch @panic("failed to write Android libc stub file")
    else
        std.fs.cwd().createFile(path, .{}) catch @panic("failed to write Android libc stub file");
    defer file.close();
    file.writeAll(contents) catch @panic("failed to write Android libc stub file");
}
