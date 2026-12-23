const std = @import("std");
const builtin = @import("builtin");

/// Resolves the Apple SDK sysroot for Darwin targets, or null when the
/// target does not need one.
///
/// Zig bundles macOS libc headers, so macOS targets build without an SDK.
/// The other Darwin platforms (iOS, tvOS, watchOS, visionOS, Mac Catalyst,
/// DriverKit) have no bundled headers: compiling even the core runtime's
/// C sources fails without SDK headers (`inttypes.h` and friends are
/// `include_next` wrappers around the SDK). For those targets the SDK is
/// resolved in order from:
///
/// 1. an existing `--sysroot` on the build (`b.sysroot`),
/// 2. `-Dapple-sysroot=<path>` passed to this build,
/// 3. `xcrun --sdk <sdk> --show-sdk-path` via
///    `std.zig.system.darwin.getSdk` on macOS hosts.
///
/// Requesting a non-macOS Darwin target with no SDK available panics with
/// guidance instead of failing later inside C compilation. A null result
/// for a macOS target is fine and leaves Zig's bundled headers in use.
pub fn sysroot(b: *std.Build, target: std.Build.ResolvedTarget, sdk_opt: ?[]const u8) ?[]const u8 {
    if (!target.result.os.tag.isDarwin()) return null;
    if (b.sysroot) |existing| return existing;
    if (sdk_opt) |sdk| return sdk;
    if (detectSdk(b, &target.result)) |sdk| return sdk;
    if (target.result.os.tag != .macos) {
        @panic("Apple SDK not found for this target: build on macOS with Xcode installed, or pass -Dapple-sysroot=<path> (e.g. from `xcrun --sdk iphoneos --show-sdk-path`)");
    }
    return null;
}

fn detectSdk(b: *std.Build, target: *const std.Target) ?[]const u8 {
    // Zig 0.16 changed getSdk from (gpa, target) to (gpa, io, target).
    // builtin.zig_version is comptime-known, so only the matching branch
    // is analyzed on each version. The pre-0.16 branch avoids getSdk:
    // merely referencing it breaks build-script linking on current
    // macOS SDKs under Zig 0.15.2, so it probes well-known SDK locations
    // instead of spawning xcrun.
    if (builtin.zig_version.major > 0 or builtin.zig_version.minor >= 16) {
        return std.zig.system.darwin.getSdk(b.allocator, b.graph.io, target);
    } else {
        return probeSdk(b, target);
    }
}

fn probeSdk(b: *std.Build, target: *const std.Target) ?[]const u8 {
    const sim = target.abi == .simulator;
    const platform, const sdk_name = switch (target.os.tag) {
        .driverkit => .{ "DriverKit", "driverkit" },
        .ios => if (sim) .{ "iPhoneSimulator", "iphonesimulator" } else .{ "iPhoneOS", "iphoneos" },
        // No .maccatalyst tag before Zig 0.16 (it is macos + macabi there).
        .macos => .{ "MacOSX", "macosx" },
        .tvos => if (sim) .{ "AppleTVSimulator", "appletvsimulator" } else .{ "AppleTVOS", "appletvos" },
        .visionos => if (sim) .{ "XRSimulator", "xrsimulator" } else .{ "XROS", "xros" },
        .watchos => if (sim) .{ "WatchSimulator", "watchsimulator" } else .{ "WatchOS", "watchos" },
        else => return null,
    };
    if (envVar(b, "SDKROOT")) |root| {
        if (std.mem.indexOfScalar(u8, root, '/') != null and dirExists(b, root)) return root;
    }
    var candidates = std.ArrayList([]const u8).empty;
    defer candidates.deinit(b.allocator);
    if (envVar(b, "DEVELOPER_DIR")) |dev| {
        candidates.append(b.allocator, probePath(b, dev, platform, sdk_name)) catch return null;
    }
    candidates.append(b.allocator, probePath(b, "/Applications/Xcode.app/Contents/Developer", platform, sdk_name)) catch return null;
    candidates.append(b.allocator, b.pathJoin(&.{ "/Library/Developer/CommandLineTools/SDKs", b.fmt("{s}.sdk", .{sdk_name}) })) catch return null;
    for (candidates.items) |candidate| {
        if (dirExists(b, candidate)) return candidate;
    }
    return null;
}

fn probePath(b: *std.Build, developer_dir: []const u8, platform: []const u8, sdk_name: []const u8) []const u8 {
    return b.pathJoin(&.{ developer_dir, "Platforms", b.fmt("{s}.platform", .{platform}), "Developer", "SDKs", b.fmt("{s}.sdk", .{sdk_name}) });
}

fn envVar(b: *std.Build, name: []const u8) ?[]const u8 {
    if (@hasField(std.Build.Graph, "environ_map")) {
        return b.graph.environ_map.get(name);
    }
    return std.process.getEnvVarOwned(b.allocator, name) catch null;
}

fn dirExists(b: *std.Build, path: []const u8) bool {
    if (@hasField(std.Build.Graph, "io")) {
        var dir = std.Io.Dir.openDirAbsolute(b.graph.io, path, .{ .iterate = true }) catch return false;
        dir.close(b.graph.io);
        return true;
    }
    var dir = std.fs.openDirAbsolute(path, .{ .iterate = true }) catch return false;
    dir.close();
    return true;
}
