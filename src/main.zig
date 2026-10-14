const std = @import("std");
const ww = @import("ww.zig");
const datecalc = @import("datecalc.zig");
const win32 = @import("win32");
const builtin = @import("builtin");
const findParentProcessName = @import("parent.zig").findParentProcessName;

const Mode = enum { ww, datecalc };

/// Picks the behavior from the executable name. This is a convenience so a
/// single binary can be installed under several names; it is not a
/// security boundary, since callers control argv[0].
fn modeFromArgv0(argv0: []const u8) Mode {
    var name = std.fs.path.basenameWindows(argv0);

    if (std.ascii.endsWithIgnoreCase(name, ".exe")) {
        name = name[0 .. name.len - ".exe".len];
    }

    return if (std.ascii.eqlIgnoreCase(name, "ww")) .ww else .datecalc;
}

fn detectMode(args: std.process.Args, allocator: std.mem.Allocator) Mode {
    var iterator = std.process.Args.Iterator.initAllocator(
        args,
        allocator,
    ) catch return .datecalc;

    defer iterator.deinit();

    return modeFromArgv0(iterator.next() orelse "");
}

fn modeCaption(mode: Mode) [*:0]const u16 {
    return switch (mode) {
        .ww => std.unicode.utf8ToUtf16LeStringLiteral("Work week"),
        .datecalc => std.unicode.utf8ToUtf16LeStringLiteral("Date"),
    };
}

/// Converts `text` into a null-terminated string in `buf`, or returns null
/// if it is not valid UTF-8 or does not fit.
fn toWide(buf: []u16, text: []const u8) ?[:0]const u16 {
    const len = std.unicode.calcUtf16LeLen(text) catch return null;

    // utf8ToUtf16Le does not bounds-check its destination.
    if (len >= buf.len) {
        return null;
    }

    _ = std.unicode.utf8ToUtf16Le(buf[0..len], text) catch return null;
    buf[len] = 0;

    return buf[0..len :0];
}

fn msgBox(text: []const u8, caption: [*:0]const u16, flags: win32.UINT) c_int {
    var wide_buf: [512]u16 = undefined;

    const wide = toWide(&wide_buf, text) orelse return 0;

    return win32.MessageBoxW(
        null,
        wide.ptr,
        caption,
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

    if (builtin.mode == .debug) {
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

    const mode = detectMode(init.minimal.args, init.gpa);
    const caption = modeCaption(mode);

    var result_buf: [128]u8 = undefined;
    const result = switch (mode) {
        .ww => ww.parse(&result_buf, init.gpa, init.minimal.args),
        .datecalc => datecalc.parse(&result_buf, init.gpa, init.minimal.args),
    };

    const text = result catch |err| {
        const error_text = @errorName(err);

        if (launched_from_explorer) {
            _ = msgBox(error_text, caption, win32.MB_OK | win32.MB_ICONERROR);
        } else {
            stderr_w.interface.print("{s}: {s}\n", .{ @tagName(mode), error_text }) catch {};
            stderr_w.interface.flush() catch {};
        }

        return;
    };

    if (launched_from_explorer) {
        var message_buf: [256]u8 = undefined;

        const message = std.fmt.bufPrint(
            &message_buf,
            "{s}\n\nCopy to clipboard?",
            .{text},
        ) catch {
            _ = msgBox("BufferTooSmall", caption, win32.MB_OK | win32.MB_ICONERROR);
            return;
        };

        const selected = msgBox(
            message,
            caption,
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
    var wide_buf: [256]u16 = undefined;

    const wide = toWide(&wide_buf, text) orelse return false;
    const wide_len = wide.len;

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

test modeFromArgv0 {
    try std.testing.expectEqual(Mode.ww, modeFromArgv0("ww"));
    try std.testing.expectEqual(Mode.ww, modeFromArgv0("ww.exe"));
    try std.testing.expectEqual(Mode.ww, modeFromArgv0("WW.EXE"));
    try std.testing.expectEqual(Mode.ww, modeFromArgv0("Ww.ExE"));
    try std.testing.expectEqual(Mode.ww, modeFromArgv0("C:\\Program Files\\tools\\ww.exe"));
    try std.testing.expectEqual(Mode.ww, modeFromArgv0("C:/tools/WW"));
    try std.testing.expectEqual(Mode.ww, modeFromArgv0("\\\\server\\share\\ww.exe"));
    try std.testing.expectEqual(Mode.ww, modeFromArgv0("..\\bin\\ww.exe"));

    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0("datecalc.exe"));
    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0("C:\\tools\\DATECALC.EXE"));
    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0("something-else.exe"));
    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0("C:\\ww\\other.exe"));
    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0("www.exe"));
    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0("ww.exe.exe"));
    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0("ww.com"));
    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0(".exe"));
    try std.testing.expectEqual(Mode.datecalc, modeFromArgv0(""));
}

test toWide {
    var buf: [4]u16 = undefined;

    const wide = toWide(&buf, "abc").?;
    try std.testing.expectEqualSlices(u16, &.{ 'a', 'b', 'c' }, wide);
    try std.testing.expectEqual(@as(u16, 0), buf[3]);

    try std.testing.expectEqual(@as(?[:0]const u16, null), toWide(&buf, "abcd"));
    try std.testing.expectEqual(@as(?[:0]const u16, null), toWide(&buf, "\xff"));
}

test {
    _ = @import("date.zig");
    _ = datecalc;
    _ = ww;
}
