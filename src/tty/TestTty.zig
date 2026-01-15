const std = @import("std");
const builtin = @import("builtin");
const vaxis = @import("../main.zig");

/// Used for API compat
fd: std.posix.fd_t,
pipe_read: std.posix.fd_t,
pipe_write: std.posix.fd_t,
tty_writer: *std.Io.Writer.Allocating,

/// Initializes a @This().
pub fn init(buffer: []u8) !@This() {
    _ = buffer;

    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const list = try std.testing.allocator.create(std.Io.Writer.Allocating);
    list.* = .init(std.testing.allocator);
    const r, const w = try std.posix.pipe();
    return .{
        .fd = r,
        .pipe_read = r,
        .pipe_write = w,
        .tty_writer = list,
    };
}

pub fn deinit(self: @This()) void {
    std.posix.close(self.pipe_read);
    std.posix.close(self.pipe_write);
    self.tty_writer.deinit();
    std.testing.allocator.destroy(self.tty_writer);
}

pub fn writer(self: *@This()) *std.Io.Writer {
    return &self.tty_writer.writer;
}

pub fn read(self: *const @This(), buf: []u8) !usize {
    return std.posix.read(self.fd, buf);
}

/// Get the window size from the kernel
pub fn getWinsize(_: std.posix.fd_t) !vaxis.Winsize {
    return .{
        .rows = 40,
        .cols = 80,
        .x_pixel = 40 * 8,
        .y_pixel = 40 * 8 * 2,
    };
}

/// Implemented for the Windows API
pub fn nextEvent(_: *@This(), _: *vaxis.Parser, _: ?std.mem.Allocator) !vaxis.Event {
    return error.SkipZigTest;
}

pub fn resetSignalHandler() void {
    return;
}
