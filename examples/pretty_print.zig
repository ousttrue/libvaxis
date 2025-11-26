const std = @import("std");
const vaxis = @import("vaxis");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer {
        const deinit_status = gpa.deinit();
        //fail test; can't try in defer as defer is executed after we return
        if (deinit_status == .leak) {
            std.log.err("memory leak", .{});
        }
    }
    const alloc = gpa.allocator();

    // Initialize a tty
    var buffer: [1024]u8 = undefined;
    var tty = try vaxis.Tty.init(&buffer);
    defer tty.deinit();

    // Initialize Vaxis
    var vx = try vaxis.init(alloc, .{});
    // deinit takes an optional allocator. If your program is exiting, you can
    // choose to pass a null allocator to save some exit time.
    defer vx.deinit(alloc, tty.writer());

    var ws = try tty.getWinsize();
    ws.rows = 1;
    try vx.resize(alloc, tty.writer(), ws);

    const win = vx.window();
    _ = win.printSegment(.{
        .text = "hello",
        .style = .{
            .fg = .{
                .index = 1,
            },
        },
    }, .{
    });

    try vx.prettyPrint(tty.writer());
}
