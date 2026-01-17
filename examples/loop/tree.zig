const std = @import("std");
const vaxis = @import("vaxis");

fn Tree(T: type) type {
    return struct {
        const Node = struct {
            parent_index: ?usize = null,
            content: T,
        };
        const TreePrintContext = struct {
            const MAX_LEVEL = 64;
            const NodeInfo = struct {
                index: usize,
                node: *const Node,
                sibling_end: usize = 0,
            };
            stack: [MAX_LEVEL]NodeInfo = undefined,
            len: u8 = 0,

            fn push(this: *@This(), index: usize, node: *const Node) void {
                this.stack[this.len] = .{
                    .index = index,
                    .node = node,
                };
                this.len += 1;
            }

            fn peek(this: *@This()) NodeInfo {
                return this.stack[this.len - 1];
            }

            fn pop(this: *@This()) *const Node {
                std.debug.assert(this.len > 0);
                this.len -= 1;
                return this.stack[this.len].node;
            }
        };

        nodes: std.array_list.Managed(Node),

        fn init(allocator: std.mem.Allocator) @This() {
            return .{
                .nodes = .init(allocator),
            };
        }

        fn deinit(this: *@This()) void {
            this.nodes.deinit();
        }

        pub fn format(this: *const @This(), writer: *std.io.Writer) std.io.Writer.Error!void {
            var ctx: TreePrintContext = .{};
            for (this.nodes.items, 0..) |*node, i| {
                var pop: ?*const Node = null;
                if (ctx.len == 0) {
                    ctx.push(i, node);
                } else {
                    if (node.parent_index) |parent_index| {
                        while (parent_index != ctx.peek().index) {
                            pop = ctx.pop();
                        }
                    } else {
                        ctx.len = 0;
                    }
                    ctx.push(i, node);
                }

                // indent
                var sibling_end: usize = 0;
                for (this.nodes.items, 0..) |*item, j| {
                    if (item.parent_index == node.parent_index) {
                        sibling_end = j;
                    }
                }
                ctx.stack[ctx.len - 1].sibling_end = sibling_end;
                for (ctx.stack[0..ctx.len], 0..) |info, j| {
                    if (i < info.sibling_end) {
                        if (j == ctx.len - 1) {
                            // onlu stack top
                            try writer.writeAll("├");
                        } else {
                            try writer.writeAll("│");
                        }
                    } else if (i == info.sibling_end) {
                        try writer.writeAll("└");
                    } else {
                        try writer.writeAll(" ");
                    }
                }
                try writer.print("{s}\n", .{ctx.peek().node.content});
            }
        }

        fn addNode(this: *@This(), parent_index: ?usize, content: T) !usize {

            const index = this.nodes.items.len;
            try this.nodes.append(.{
                .parent_index = parent_index,
                .content = content,
            });

            return index;
        }
    };
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer {
        const deinit_status = gpa.deinit();
        if (deinit_status == .leak) {
            std.log.err("memory leak", .{});
        }
    }
    const alloc = gpa.allocator();

    // // Initialize a tty
    // var buffer: [1024]u8 = undefined;
    // // var tty = try vaxis.Tty.init(&buffer);
    // var tty = try vaxis.tty.WindowsTty.init(&buffer);
    // defer tty.deinit();
    // try tty.makeRaw();
    //
    // // Initialize Vaxis
    // var vx = try vaxis.init(alloc, .{});
    // defer vx.deinit(alloc, tty.writer());
    // if (tty.getWinsize()) |ws| {
    //     try vx.resize(alloc, tty.writer(), ws);
    // } else |_| {
    //     @panic("getWinsize");
    // }
    //
    // // The event loop requires an intrusive init. We create an instance with
    // const Event = union(enum) {
    //     key_press: vaxis.Key,
    //     winsize: vaxis.Winsize,
    //     focus_in,
    //     foo: u8,
    // };
    // var loop: vaxis.Loop(Event) = .{
    //     .tty = &tty,
    //     .vaxis = &vx,
    // };
    // try loop.init();
    // try loop.start();
    // defer loop.stop();
    //
    // // try vx.enterAltScreen(tty.writer());
    // try vx.queryTerminal(tty.writer(), 1 * std.time.ns_per_s);

    var tree = Tree([]const u8).init(alloc);
    defer tree.deinit();
    const node0 = try tree.addNode(null, "a");
    const node1 = try tree.addNode(node0, "b");
    const node2 = try tree.addNode(node1, "c");
    _ = node2;
    const node3 = try tree.addNode(node1, "d");
    _ = node3;
    const node4 = try tree.addNode(null, "e");
    _ = node4;
    std.debug.print("{f}", .{&tree});

    // while (true) {
    //     const event = loop.nextEvent();
    //     switch (event) {
    //         .key_press => |key| {
    //             if (key.matches('q', .{})) {
    //                 break;
    //             }
    //         },
    //         .winsize => |ws| try vx.resize(alloc, tty.writer(), ws),
    //         else => {},
    //     }
    //
    //     // render
    //     const win = vx.window();
    //     win.clear();
    //
    //     // win.fill(.{
    //     //     .style = .{ .bg = .{ .index = 4 } },
    //     // });
    //     // _ = win.print(&.{.{ .text = "hello" }}, .{});
    //
    //     try vx.render(tty.writer());
    //     try tty.writer().flush();
    // }
}
