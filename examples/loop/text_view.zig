const std = @import("std");
const log = std.log.scoped(.main);
const vaxis = @import("vaxis");

const TextView = vaxis.widgets.TextView;

const Event = union(enum) {
    key_press: vaxis.Key,
    winsize: vaxis.Winsize,
};

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer {
        const deinit_status = gpa.deinit();
        if (deinit_status == .leak) {
            log.err("memory leak", .{});
        }
    }

    // tty
    var buffer: [1024]u8 = undefined;
    var tty = try vaxis.tty.PosixTty.init(&buffer);
    defer tty.deinit();
    try tty.makeRaw();

    // setup screen
    const alloc = gpa.allocator();
    var vx = try vaxis.Vaxis.init(alloc, .{});
    defer vx.deinit(alloc, tty.writer());

    // event queue
    var loop: vaxis.Loop(Event) = .{
        .vaxis = &vx,
        .tty = &tty,
    };
    try loop.init();
    try loop.start();
    defer loop.stop();

    try vx.enterAltScreen(tty.writer());
    try vx.queryTerminal(tty.writer(), 20 * std.time.ns_per_s);

    var text_view = TextView{};
    var text_view_buffer = TextView.Buffer{};
    defer text_view_buffer.deinit(alloc);
    try text_view_buffer.append(
        alloc,
        .{ .bytes = "Press Enter to add a line, Up/Down to scroll, 'c' to close." },
    );

    var counter: i32 = 0;
    var lineBuf: [128]u8 = undefined;

    while (true) {
        const event = loop.nextEvent();
        switch (event) {
            .key_press => |key| {
                // Close demo
                if (key.matches('c', .{})) break;
                if (key.matches(vaxis.Key.enter, .{})) {
                    counter += 1;
                    const new_content = try std.fmt.bufPrint(&lineBuf, "\nLine {d}", .{counter});
                    try text_view_buffer.append(alloc, .{ .bytes = new_content });
                }
                text_view.input(key);
            },
            .winsize => |ws| try vx.resize(alloc, tty.writer(), ws),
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
            _ = win_bottom.printSegment(.{ .text = "hello!" }, .{});
        }

        try vx.render(tty.writer());
        try tty.writer().flush();
    }
}
