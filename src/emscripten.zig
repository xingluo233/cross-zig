const std = @import("std");
const platform = @import("platform.zig");

pub const Error = platform.Error || error{
    UnsupportedTargetArchitecture,
};

pub const Paths = struct {
    include: []const u8,
    lib: []const u8,
};

fn targetTriple(cpu_arch: std.Target.Cpu.Arch) ?[]const u8 {
    return switch (cpu_arch) {
        .wasm32 => "wasm32-emscripten",
        .wasm64 => "wasm64-emscripten",
        else => null,
    };
}

pub fn resolvePaths(b: *std.Build, target: std.Build.ResolvedTarget, sysroot: ?[]const u8) Error!Paths {
    const triple = targetTriple(target.result.cpu.arch) orelse {
        std.log.err("Unsupported Emscripten target arch: {s}", .{@tagName(target.result.cpu.arch)});
        return Error.UnsupportedTargetArchitecture;
    };

    if (sysroot) |dir| {
        try platform.checkDirTracked(b, dir, "Emscripten sysroot (Options.emsdk_sysroot)");
        return sysrootPaths(b, dir, triple);
    }

    const emsdk_home = try platform.requireEnvDir(b, "EMSDK", "the Emscripten SDK root");
    return sysrootPaths(b, b.pathJoin(&.{ emsdk_home, "upstream", "emscripten", "cache", "sysroot" }), triple);
}

fn sysrootPaths(b: *std.Build, sysroot: []const u8, triple: []const u8) Error!Paths {
    const io = b.graph.io;
    const include = b.pathJoin(&.{ sysroot, "include" });
    const lib = b.pathJoin(&.{ sysroot, "lib", triple });
    platform.trackDir(b, include);
    platform.trackDir(b, lib);
    if (!platform.dirExists(io, include) or !platform.dirExists(io, lib)) {
        std.log.err(
            "Emscripten sysroot at {s} is incomplete: expected include/ and lib/{s}/. Compile and link a program with emcc for this target to populate the cache, or point Options.emsdk_sysroot at a complete sysroot.",
            .{ sysroot, triple },
        );
        return Error.SysrootNotFound;
    }

    return .{
        .include = include,
        .lib = lib,
    };
}

fn unsupportedOutput(kind: std.Build.Step.Compile.Kind, linkage: ?std.builtin.LinkMode) ?[]const u8 {
    return switch (kind) {
        .exe => "executables",
        .@"test" => "test executables",
        .lib => if (linkage == .dynamic) "shared libraries" else null,
        .obj, .test_obj => null,
    };
}

pub fn configureCompile(compile: *std.Build.Step.Compile, paths: Paths, libc_file: std.Build.LazyPath) void {
    const b = compile.step.owner;
    if (unsupportedOutput(compile.kind, compile.linkage)) |output| {
        const fail = b.addFail(b.fmt(
            "cross does not support Emscripten {s} (target '{s}'); build an object or static library and link it with emcc",
            .{ output, compile.name },
        ));
        compile.step.dependOn(&fail.step);
        return;
    }

    platform.configureCompile(compile, .{
        .include = b.graph.cwdRelativePath(paths.include),
        .lib = &.{b.graph.cwdRelativePath(paths.lib)},
    }, libc_file);
}

pub fn configureTranslateC(translate_c: *std.Build.Step.TranslateC, paths: Paths) void {
    const graph = translate_c.step.owner.graph;
    platform.configureTranslateC(translate_c, .{
        .include = graph.cwdRelativePath(paths.include),
    });
}

test "Emscripten target triples" {
    try std.testing.expectEqualStrings("wasm32-emscripten", targetTriple(.wasm32).?);
    try std.testing.expectEqualStrings("wasm64-emscripten", targetTriple(.wasm64).?);
    try std.testing.expect(targetTriple(.x86_64) == null);
}

test "Emscripten only accepts objects and static libraries" {
    try std.testing.expect(unsupportedOutput(.obj, null) == null);
    try std.testing.expect(unsupportedOutput(.test_obj, null) == null);
    try std.testing.expect(unsupportedOutput(.lib, .static) == null);
    try std.testing.expect(unsupportedOutput(.lib, null) == null);
    try std.testing.expect(unsupportedOutput(.lib, .dynamic) != null);
    try std.testing.expect(unsupportedOutput(.exe, null) != null);
    try std.testing.expect(unsupportedOutput(.@"test", null) != null);
}
