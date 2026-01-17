const std = @import("std");

const LoopExample = enum { cli, image, main, table, text_input, text_view, vaxis, view, vt, tree };
const VxfwExample = enum { counter, fuzzy, scroll, split_view, list_view };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const vaxis_dep = b.dependency("vaxis", .{
        .target = target,
        .optimize = optimize,
    });

    const example = b.option(LoopExample, "example", "Example to run (default: text_input)") orelse .vaxis;
    const exe = build_loop(b, target, optimize, vaxis_dep.module("vaxis"), @tagName(example));
    b.installArtifact(exe);
    const exe_run = b.addRunArtifact(exe);
    b.step("run", "Run example").dependOn(&exe_run.step);
}

fn build_loop(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    vaxis_mod: *std.Build.Module,
    name: []const u8,
) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(
                b.fmt("loop/{s}.zig", .{name}),
            ),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "vaxis", .module = vaxis_mod },
            },
        }),
    });
    return exe;
}
