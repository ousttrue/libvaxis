const std = @import("std");
const builtin = @import("builtin");
const vaxis = @import("../main.zig");

/// the original state of the terminal, prior to calling makeRaw
termios: std.posix.termios,

/// The file descriptor of the tty
fd: std.posix.fd_t,

/// File.Writer for efficient buffered writing
tty_writer: std.fs.File.Writer,

pub const SignalHandler = struct {
    context: *anyopaque,
    callback: *const fn (context: *anyopaque) void,
};

/// global signal handlers
var handlers: [8]SignalHandler = undefined;
var handler_mutex: std.Thread.Mutex = .{};
var handler_idx: usize = 0;

var handler_installed: bool = false;

/// initializes a Tty instance by opening /dev/tty and "making it raw". A
/// signal handler is installed for SIGWINCH. No callbacks are installed, be
/// sure to register a callback when initializing the event loop
pub fn init(buffer: []u8) !@This() {
    // Open our tty
    const fd = try std.posix.open("/dev/tty", .{ .ACCMODE = .RDWR }, 0);

    // Set the termios of the tty
    const termios = try std.posix.tcgetattr(fd);

    var act = std.posix.Sigaction{
        .handler = .{ .handler = @This().handleWinch },
        .mask = switch (builtin.os.tag) {
            .macos => 0,
            else => std.posix.sigemptyset(),
        },
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.WINCH, &act, null);
    handler_installed = true;

    const file = std.fs.File{ .handle = fd };

    const this: @This() = .{
        .fd = fd,
        .termios = termios,
        .tty_writer = .initStreaming(file, buffer),
    };

    // global_tty = this;

    return this;
}

/// release resources associated with the Tty return it to its original state
pub fn deinit(this: @This()) void {
    std.posix.tcsetattr(this.fd, .FLUSH, this.termios) catch |err| {
        std.log.err("couldn't restore terminal: {}", .{err});
    };
    if (builtin.os.tag != .macos) // closing /dev/tty may block indefinitely on macos
        std.posix.close(this.fd);
}

/// Resets the signal handler to it's default
pub fn resetSignalHandler() void {
    if (!handler_installed) return;
    handler_installed = false;
    var act = std.posix.Sigaction{
        .handler = .{ .handler = std.posix.SIG.DFL },
        .mask = switch (builtin.os.tag) {
            .macos => 0,
            else => std.posix.sigemptyset(),
        },
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.WINCH, &act, null);
}

pub fn writer(this: *@This()) *std.Io.Writer {
    return &this.tty_writer.interface;
}

pub fn read(this: *const @This(), buf: []u8) !usize {
    return std.posix.read(this.fd, buf);
}

/// Install a signal handler for winsize. A maximum of 8 handlers may be
/// installed
pub fn notifyWinsize(handler: SignalHandler) !void {
    handler_mutex.lock();
    defer handler_mutex.unlock();
    if (handler_idx == handlers.len) return error.OutOfMemory;
    handlers[handler_idx] = handler;
    handler_idx += 1;
}

fn handleWinch(_: c_int) callconv(.c) void {
    handler_mutex.lock();
    defer handler_mutex.unlock();
    var i: usize = 0;
    while (i < handler_idx) : (i += 1) {
        const handler = handlers[i];
        handler.callback(handler.context);
    }
}

/// makeRaw enters the raw state for the terminal.
pub fn makeRaw(this: @This()) !void {
    var raw = this.termios;
    // see termios(3)
    raw.iflag.IGNBRK = false;
    raw.iflag.BRKINT = false;
    raw.iflag.PARMRK = false;
    raw.iflag.ISTRIP = false;
    raw.iflag.INLCR = false;
    raw.iflag.IGNCR = false;
    raw.iflag.ICRNL = false;
    raw.iflag.IXON = false;

    raw.oflag.OPOST = false;

    raw.lflag.ECHO = false;
    raw.lflag.ECHONL = false;
    raw.lflag.ICANON = false;
    raw.lflag.ISIG = false;
    raw.lflag.IEXTEN = false;

    raw.cflag.CSIZE = .CS8;
    raw.cflag.PARENB = false;

    raw.cc[@intFromEnum(std.posix.V.MIN)] = 1;
    raw.cc[@intFromEnum(std.posix.V.TIME)] = 0;
    try std.posix.tcsetattr(this.fd, .FLUSH, raw);
}

/// Get the window size from the kernel
pub fn getWinsize(fd: std.posix.fd_t) !vaxis.Winsize {
    var winsize = std.posix.winsize{
        .row = 0,
        .col = 0,
        .xpixel = 0,
        .ypixel = 0,
    };

    const err = std.posix.system.ioctl(fd, std.posix.T.IOCGWINSZ, @intFromPtr(&winsize));
    if (std.posix.errno(err) == .SUCCESS)
        return vaxis.Winsize{
            .rows = winsize.row,
            .cols = winsize.col,
            .x_pixel = winsize.xpixel,
            .y_pixel = winsize.ypixel,
        };
    return error.IoctlError;
}
