const std = @import("std");
const android = @import("android.zig");
const emscripten = @import("emscripten.zig");
const platform = @import("platform.zig");

fn PlatformConfig(comptime Paths: type) type {
    return struct {
        paths: Paths,
        libc_file: std.Build.LazyPath,
    };
}

pub const Tag = enum {
    native,
    android,
    emscripten,
};

pub fn classify(target: std.Target) Tag {
    if (target.abi.isAndroid()) return .android;
    if (target.os.tag == .emscripten) return .emscripten;
    return .native;
}

pub const Options = struct {
    android_sysroot: ?[]const u8 = null,
    emsdk_sysroot: ?[]const u8 = null,
};

pub const TargetConfig = union(enum) {
    native,
    android: PlatformConfig(android.Paths),
    emscripten: PlatformConfig(emscripten.Paths),

    pub fn init(b: *std.Build, target: std.Build.ResolvedTarget, options: Options) !TargetConfig {
        switch (classify(target.result)) {
            .android => {
                const paths = try android.resolvePaths(b, target, options.android_sysroot);
                const libc_file = platform.createLibCConfig(
                    b,
                    b.graph.cwdRelativePath(paths.include),
                    b.graph.cwdRelativePath(paths.include_arch),
                    paths.static_lib_dir,
                    paths.static_lib_dir,
                    "android-libc.conf",
                );
                return .{ .android = .{ .paths = paths, .libc_file = libc_file } };
            },

            .emscripten => {
                const paths = try emscripten.resolvePaths(b, target, options.emsdk_sysroot);
                const libc_file = platform.createLibCConfig(
                    b,
                    b.graph.cwdRelativePath(paths.include),
                    b.graph.cwdRelativePath(paths.include),
                    b.graph.cwdRelativePath(paths.lib),
                    b.graph.cwdRelativePath(paths.lib),
                    "emscripten-libc.conf",
                );
                return .{ .emscripten = .{ .paths = paths, .libc_file = libc_file } };
            },

            .native => return .native,
        }
    }

    pub fn isNative(self: TargetConfig) bool {
        return self == .native;
    }

    pub fn configureTranslateCOnly(translate_c: *std.Build.Step.TranslateC, options: Options) !void {
        const target = translate_c.target;
        if (classify(target.result) == .android) {
            return android.configureTranslateCOnly(translate_c, options.android_sysroot);
        }
        const config = try init(translate_c.step.owner, target, options);
        config.configureTranslateC(translate_c);
    }

    pub fn configureTranslateC(self: TargetConfig, translate_c: *std.Build.Step.TranslateC) void {
        switch (self) {
            .native => {},
            .android => |config| {
                android.configureTranslateC(translate_c, config.paths);
                platform.applyTranslateCMacros(translate_c, &android.macros(config.paths.api_level));
            },
            .emscripten => |config| {
                emscripten.configureTranslateC(translate_c, config.paths);
            },
        }
    }

    pub fn configureCompile(self: TargetConfig, compile: *std.Build.Step.Compile) void {
        switch (self) {
            .native => {},
            .android => |config| {
                android.configureCompile(compile, config.paths, config.libc_file);
                platform.applyCompileMacros(compile, &android.macros(config.paths.api_level));
            },
            .emscripten => |config| {
                emscripten.configureCompile(compile, config.paths, config.libc_file);
            },
        }
    }
};

fn resolveTarget(str: []const u8) !std.Target {
    const query = try std.Target.Query.parse(.{ .arch_os_abi = str });
    return std.zig.system.resolveTargetQuery(std.testing.io, query);
}

test "classify: Android targets" {
    try std.testing.expectEqual(Tag.android, classify(try resolveTarget("aarch64-linux-android")));
    try std.testing.expectEqual(Tag.android, classify(try resolveTarget("arm-linux-androideabi")));
    try std.testing.expectEqual(Tag.android, classify(try resolveTarget("riscv64-linux-android")));
}

test "classify: Emscripten" {
    try std.testing.expectEqual(Tag.emscripten, classify(try resolveTarget("wasm32-emscripten")));
    try std.testing.expectEqual(Tag.emscripten, classify(try resolveTarget("wasm64-emscripten")));
}

test "classify: targets without SDK adaptation" {
    try std.testing.expectEqual(Tag.native, classify(try resolveTarget("x86_64-linux-gnu")));
    try std.testing.expectEqual(Tag.native, classify(try resolveTarget("aarch64-linux-musl")));
    try std.testing.expectEqual(Tag.native, classify(try resolveTarget("aarch64-linux-ohos")));
    try std.testing.expectEqual(Tag.native, classify(try resolveTarget("aarch64-macos")));
    try std.testing.expectEqual(Tag.native, classify(try resolveTarget("x86_64-windows-msvc")));
}
