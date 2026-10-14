const std = @import("std");
const ww = @import("ww.zig");
const win32 = @import("win32");
const builtin = @import("builtin");
const findParentProcessName = @import("parent.zig").findParentProcessName;

fn msgBox(text: []const u8, flags: win32.UINT) c_int {
    var wide_buf: [128]u16 = undefined;

    const wide_len = std.unicode.utf8ToUtf16Le(
        wide_buf[0 .. wide_buf.len - 1],
        text,
    ) catch return 0;

    wide_buf[wide_len] = 0;

    return win32.MessageBoxW(
        null,
        @ptrCast(wide_buf[0..].ptr),
        std.unicode.utf8ToUtf16LeStringLiteral("Work week"),
        flags,
    );
}

fn showParent(name: [*:0]const u16) void {
    _ = win32.MessageBoxW(
        null,
        name,
        std.unicode.utf8ToUtf16LeStringLiteral("Parent name"),
        win32.MB_OK | win32.MB_ICONINFORMATION,
    );
}

pub fn main(init: std.process.Init) void {
    var buf: [win32.MAX_PATH + 1]u16 = undefined;

    const parent_name: [*:0]const u16 =
        if (findParentProcessName(&buf))
            @ptrCast(buf[0..].ptr)
        else
            std.unicode.utf8ToUtf16LeStringLiteral(
                "Parent process not found",
            );

    if (builtin.mode == .Debug) {
        var args = std.process.Args.Iterator.initAllocator(
            init.minimal.args,
            init.gpa,
        ) catch return;

        defer args.deinit();

        _ = args.skip();

        var arg_buf: std.ArrayList(u8) = .empty;
        defer arg_buf.deinit(init.gpa);

        var print_args: bool = false;
        while (args.next()) |arg| {
            arg_buf.appendSlice(init.gpa, arg) catch unreachable;
            arg_buf.append(init.gpa, ';') catch unreachable;

            var tokens = std.mem.tokenizeAny(u8, arg, " \t\r\n");
            while (tokens.next()) |token| {
                if (std.mem.eql(u8, token, "--parent")) {
                    showParent(parent_name);
                    return;
                }
                if (std.mem.eql(u8, token, "--show-args")) {
                    print_args = true;
                }
            }
        }
        if (print_args) {
            var utf16 = std.unicode.utf8ToUtf16LeAlloc(
                init.gpa,
                arg_buf.items,
            ) catch unreachable;

            utf16 = init.gpa.realloc(utf16, utf16.len + 1) catch unreachable;
            defer init.gpa.free(utf16);

            utf16[utf16.len - 1] = 0;
            showParent(utf16[0 .. utf16.len - 1 :0].ptr);
            return;
        }
    }

    const explorer =
        std.unicode.utf8ToUtf16LeStringLiteral("explorer.exe");

    const flow =
        std.unicode.utf8ToUtf16LeStringLiteral("flow.launcher.exe");

    const launched_from_explorer = std.mem.eql(
        u16,
        std.mem.sliceTo(parent_name, 0),
        std.mem.sliceTo(explorer, 0),
    ) or std.mem.eql(
        u16,
        std.mem.sliceTo(parent_name, 0),
        std.mem.sliceTo(flow, 0),
    );

    if (!launched_from_explorer) {
        _ = win32.AttachConsole(win32.ATTACH_PARENT_PROCESS);
    }

    var stdout_buf = std.mem.zeroes([128]u8);
    var stderr_buf = std.mem.zeroes([128]u8);
    var stdout_w: std.Io.File.Writer = .init(.stdout(), init.io, &stdout_buf);
    var stderr_w: std.Io.File.Writer = .init(.stderr(), init.io, &stderr_buf);

    var ww_buf: [64]u8 = undefined;
    const text = ww.parse(&ww_buf, init.gpa, init.minimal.args) catch |err| {
        const error_text = @errorName(err);

        if (launched_from_explorer) {
            _ = msgBox(error_text, win32.MB_OK | win32.MB_ICONERROR);
        } else {
            stderr_w.interface.print("ww: {s}\n", .{error_text}) catch {};
            stderr_w.interface.flush() catch {};
        }

        return;
    };

    if (launched_from_explorer) {
        var message_buf: [128]u8 = undefined;

        const message = std.fmt.bufPrint(
            &message_buf,
            "{s}\n\nCopy to clipboard?",
            .{text},
        ) catch return;

        const selected = msgBox(
            message,
            win32.MB_YESNO | win32.MB_ICONINFORMATION,
        );

        if (selected == win32.IDYES) {
            _ = copyToClipboard(text);
        }
    } else {
        stdout_w.interface.print("{s}\n", .{text}) catch {};
        stdout_w.interface.flush() catch {};
    }
}

fn copyToClipboard(text: []const u8) bool {
    var wide_buf: [128]u16 = undefined;

    const wide_len = std.unicode.utf8ToUtf16Le(
        wide_buf[0 .. wide_buf.len - 1],
        text,
    ) catch return false;

    wide_buf[wide_len] = 0;

    const byte_count = (wide_len + 1) * @sizeOf(u16);
    const memory = win32.GlobalAlloc(win32.GMEM_MOVEABLE, byte_count);

    if (memory == null) return false;

    const destination = win32.GlobalLock(memory);

    if (destination == null) {
        _ = win32.GlobalFree(memory);
        return false;
    }

    @memcpy(
        @as([*]u16, @ptrCast(@alignCast(destination)))[0 .. wide_len + 1],
        wide_buf[0 .. wide_len + 1],
    );

    _ = win32.GlobalUnlock(memory);

    if (win32.OpenClipboard(null) == 0) {
        _ = win32.GlobalFree(memory);
        return false;
    }

    defer _ = win32.CloseClipboard();

    if (win32.EmptyClipboard() == 0) {
        _ = win32.GlobalFree(memory);
        return false;
    }

    if (win32.SetClipboardData(win32.CF_UNICODETEXT, memory) == null) {
        _ = win32.GlobalFree(memory);
        return false;
    }

    // Windows owns `memory` after successful SetClipboardData.
    return true;
}
