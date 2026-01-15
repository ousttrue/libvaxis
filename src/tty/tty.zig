const std = @import("std");
const builtin = @import("builtin");

pub const TestTty = @import("TestTty.zig");
pub const WindowsTty = @import("WindowsTty.zig");
pub const PosixTty = @import("PosixTty.zig");

/// The target TTY implementation
pub const Tty = if (builtin.is_test)
    TestTty
else switch (builtin.os.tag) {
    .windows => WindowsTty,
    else => PosixTty,
};

/// global tty instance, used in case of a panic. Not guaranteed to work if
/// for some reason there are multiple TTYs open under a single vaxis
/// compilation unit - but this is better than nothing
pub var global_tty: ?Tty = null;
