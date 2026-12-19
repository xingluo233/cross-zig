const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    const by_path = try cwd.statFile(io, ".", .{});
    const dir = try cwd.openDir(io, ".", .{});
    defer dir.close(io);
    const by_fd = try dir.stat(io);
    if (by_path.kind != .directory or by_fd.kind != .directory) return error.ExpectedDirectory;
    std.debug.print("ohos-statx-ok\n", .{});
}
