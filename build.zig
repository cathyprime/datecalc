const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});

    const win32 = b.addTranslateC(.{
        .root_source_file = b.addWriteFiles().add("win32.h",
            \\#define WIN32_LEAN_AND_MEAN
            \\#include <windows.h>
            \\#include <tlhelp32.h>
        ),
        .target = target,
        .optimize = .ReleaseFast
    }).createModule();

    const datecalc_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseFast }),
        .strip = true,
        .link_libc = true,
        .imports = &.{
            .{ .name = "win32", .module = win32 }
        }
    });
    datecalc_mod.linkSystemLibrary("kernel32", .{});
    datecalc_mod.linkSystemLibrary("user32", .{});

    const exe = b.addExecutable(.{
        .name = "datecalc",
        .root_module = datecalc_mod
    });
    exe.subsystem = .windows;
    b.installArtifact(exe);
}
