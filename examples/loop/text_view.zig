const std = @import("std");
const log = std.log.scoped(.main);
const vaxis = @import("vaxis");

var g_alloc: std.mem.Allocator = undefined;

var log_view = vaxis.widgets.TextView{};
var log_view_buffer = vaxis.widgets.TextView.Buffer{};

pub fn logFn(
    comptime message_level: std.log.Level,
    comptime scope: @Type(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    _ = message_level;
    _ = scope;
    var lineBuf: [128]u8 = undefined;
    const new_content = std.fmt.bufPrint(&lineBuf, format, args) catch @panic("OOM");
    log_view_buffer.append(g_alloc, .{ .bytes = new_content }) catch @panic("OOM");
    log_view_buffer.append(g_alloc, .{ .bytes = "\n" }) catch @panic("OOM");
    log_view.scroll_view.scroll.y += 1;
}

pub const std_options: std.Options = .{
    .logFn = logFn,
    .log_level = .debug,
};

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer {
        const deinit_status = gpa.deinit();
        if (deinit_status == .leak) {
            log.err("memory leak", .{});
        }
    }
    g_alloc = gpa.allocator();

    log.info("main...", .{});

    // tty
    var buffer: [1024]u8 = undefined;
    // var tty = try vaxis.tty.PosixTty.init(&buffer);
    var tty = try vaxis.tty.Tty.init(&buffer);
    defer tty.deinit();
    try tty.makeRaw();

    // setup screen
    var vx = try vaxis.Vaxis.init(g_alloc, .{});
    defer vx.deinit(g_alloc, tty.writer());

    // event queue
    const Event = union(enum) {
        key_press: vaxis.Key,
        winsize: vaxis.Winsize,
    };
    var loop: vaxis.Loop(Event) = .{
        .vaxis = &vx,
        .tty = &tty,
    };
    try loop.init();
    try loop.start();
    defer loop.stop();

    try vx.enterAltScreen(tty.writer());
    try vx.queryTerminal(tty.writer(), 20 * std.time.ns_per_s);

    var text_view = vaxis.widgets.TextView{};
    var text_view_buffer = vaxis.widgets.TextView.Buffer{};
    defer text_view_buffer.deinit(g_alloc);
    try text_view_buffer.append(
        g_alloc,
        .{ .bytes = "Press Enter to add a line, Up/Down to scroll, 'c' to close." },
    );

    defer log_view_buffer.deinit(g_alloc);

    var counter: i32 = 0;
    var lineBuf: [128]u8 = undefined;

    log.info("loop...", .{});
    while (true) {
        const event = loop.nextEvent();
        switch (event) {
            .key_press => |key| {
                // Close demo
                log.debug("key => 0x{x}", .{key.codepoint});
                if (key.matches('c', .{})) break;
                if (key.matches(vaxis.Key.enter, .{})) {
                    counter += 1;
                    const new_content = try std.fmt.bufPrint(&lineBuf, "\nLine {d}", .{counter});
                    try text_view_buffer.append(g_alloc, .{ .bytes = new_content });
                }
                text_view.input(key);
            },
            .winsize => |ws| try vx.resize(g_alloc, tty.writer(), ws),
        }

        // render
        const win = vx.window();
        win.clear();

        // split
        const y = @divTrunc(win.height, 2);
        {
            const win_top = win.child(.{
                .height = win.height - y,
            });
            text_view.draw(win_top, text_view_buffer);
        }
        {
            const win_bottom = win.child(.{
                .y_off = y,
                .border = .{ .where = .all },
            });
            log_view.draw(win_bottom, log_view_buffer);
        }

        try vx.render(tty.writer());
        try tty.writer().flush();
    }
}
