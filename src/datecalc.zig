const std = @import("std");
const win32 = @import("win32");
const date = @import("date.zig");

const Date = date.Date;

pub const Error = error{
    InvalidOffset,
    MissingUnit,
    UnsupportedUnit,
    OffsetOverflow,
    DateOutOfRange,
    FormatFailed,
    InvalidUtf16,
    BufferTooSmall,
    OutOfMemory,
};

pub const Unit = enum { day, week, month, year };

pub const Offset = struct {
    amount: i64,
    unit: Unit,
};

pub fn parse(buf: []u8, allocator: std.mem.Allocator, args: std.process.Args) Error![]const u8 {
    var iterator = std.process.Args.Iterator.initAllocator(
        args,
        allocator,
    ) catch return error.OutOfMemory;

    defer iterator.deinit();

    // Skip the executable name.
    _ = iterator.skip();

    var result = date.today();

    while (iterator.next()) |arg| {
        result = try applyArg(result, arg);
    }

    return format(buf, result);
}

/// Applies every offset in `args` to `start`, from left to right.
pub fn calculate(start: Date, args: []const []const u8) Error!Date {
    var result = start;

    for (args) |arg| {
        result = try applyArg(result, arg);
    }

    return result;
}

fn applyArg(start: Date, arg: []const u8) Error!Date {
    var result = start;
    var tokens = std.mem.tokenizeAny(u8, arg, " \t\r\n");

    while (tokens.next()) |token| {
        result = try applyOffset(result, try parseOffset(token));
    }

    return result;
}

pub fn applyOffset(value: Date, offset: Offset) Error!Date {
    const result = switch (offset.unit) {
        .day => date.addDays(value, offset.amount),
        .week => date.addWeeks(value, offset.amount),
        .month => date.addMonths(value, offset.amount),
        .year => date.addYears(value, offset.amount),
    };

    return result catch error.DateOutOfRange;
}

/// Parses `[+|-]<digits><unit>` where unit is one of `d`, `w`, `m`, `y`.
pub fn parseOffset(token: []const u8) Error!Offset {
    var digits_start: usize = 0;

    if (token.len > 0 and (token[0] == '+' or token[0] == '-')) {
        digits_start = 1;
    }

    var digits_end = digits_start;

    while (digits_end < token.len and std.ascii.isDigit(token[digits_end])) {
        digits_end += 1;
    }

    if (digits_end == digits_start) {
        return error.InvalidOffset;
    }

    const suffix = token[digits_end..];

    if (suffix.len == 0) {
        return error.MissingUnit;
    }

    for (suffix) |char| {
        if (!std.ascii.isAlphabetic(char)) {
            return error.InvalidOffset;
        }
    }

    if (suffix.len != 1) {
        return error.UnsupportedUnit;
    }

    const unit: Unit = switch (suffix[0]) {
        'd' => .day,
        'w' => .week,
        'm' => .month,
        'y' => .year,
        else => return error.UnsupportedUnit,
    };

    // The digits were validated above, so this can only fail on overflow.
    const amount = std.fmt.parseInt(i64, token[0..digits_end], 10) catch
        return error.OffsetOverflow;

    return .{ .amount = amount, .unit = unit };
}

/// Formats `value` as a short date in the current user's locale.
fn format(buf: []u8, value: Date) Error![]const u8 {
    // SYSTEMTIME, and therefore GetDateFormatW, only covers this range.
    if (value.year < 1601 or value.year > 30827) {
        return error.DateOutOfRange;
    }

    const days = date.daysFromCivil(value.year, value.month, value.day);

    const system_time: win32.SYSTEMTIME = .{
        .wYear = @intCast(value.year),
        .wMonth = value.month,
        // 1970-01-01 was Thursday; SYSTEMTIME counts from Sunday = 0.
        .wDayOfWeek = @intCast(@mod(days + 4, 7)),
        .wDay = value.day,
        .wHour = 0,
        .wMinute = 0,
        .wSecond = 0,
        .wMilliseconds = 0,
    };

    var wide_buf: [128]u16 = undefined;

    const written = win32.GetDateFormatW(
        win32.LOCALE_USER_DEFAULT,
        win32.DATE_SHORTDATE,
        &system_time,
        null,
        &wide_buf,
        wide_buf.len,
    );

    if (written <= 0) {
        return if (win32.GetLastError() == win32.ERROR_INSUFFICIENT_BUFFER)
            error.BufferTooSmall
        else
            error.FormatFailed;
    }

    // `written` includes the terminating null.
    const wide = wide_buf[0..@as(usize, @intCast(written - 1))];

    // utf16LeToUtf8 does not bounds-check its destination.
    const utf8_len = std.unicode.calcWtf8Len(wide);

    if (utf8_len > buf.len) {
        return error.BufferTooSmall;
    }

    const len = std.unicode.utf16LeToUtf8(buf[0..utf8_len], wide) catch
        return error.InvalidUtf16;

    return buf[0..len];
}

fn d(year: i32, month: u8, day: u8) Date {
    return .{ .year = year, .month = month, .day = day };
}

test parseOffset {
    try std.testing.expectEqual(Offset{ .amount = 3, .unit = .month }, try parseOffset("+3m"));
    try std.testing.expectEqual(Offset{ .amount = -2, .unit = .week }, try parseOffset("-2w"));
    try std.testing.expectEqual(Offset{ .amount = 1, .unit = .year }, try parseOffset("1y"));
    try std.testing.expectEqual(Offset{ .amount = 0, .unit = .day }, try parseOffset("+0d"));
    try std.testing.expectEqual(
        Offset{ .amount = std.math.minInt(i64), .unit = .day },
        try parseOffset("-9223372036854775808d"),
    );
}

test "parseOffset rejects malformed input" {
    for ([_][]const u8{ "", "+", "-", "d", "+d", "+-3d", "--3d", "3+d", "1_000d", " 3d", "x3d", "3d5", "3%", "3d " }) |token| {
        try std.testing.expectError(error.InvalidOffset, parseOffset(token));
    }

    for ([_][]const u8{ "3", "+3", "-42" }) |token| {
        try std.testing.expectError(error.MissingUnit, parseOffset(token));
    }

    for ([_][]const u8{ "+3h", "3D", "3M", "+1x", "3dd", "3days" }) |token| {
        try std.testing.expectError(error.UnsupportedUnit, parseOffset(token));
    }
}

test "parseOffset rejects integer overflow" {
    try std.testing.expectError(error.OffsetOverflow, parseOffset("9223372036854775808d"));
    try std.testing.expectError(error.OffsetOverflow, parseOffset("-9223372036854775809d"));
    try std.testing.expectError(error.OffsetOverflow, parseOffset("+99999999999999999999999y"));
}

test "calculate without offsets returns start" {
    try std.testing.expectEqual(d(2026, 10, 14), try calculate(d(2026, 10, 14), &.{}));
    try std.testing.expectEqual(d(2026, 10, 14), try calculate(d(2026, 10, 14), &.{ "", " " }));
}

test "calculate days and weeks" {
    const start = d(2026, 10, 14);

    try std.testing.expectEqual(d(2026, 10, 17), try calculate(start, &.{"+3d"}));
    try std.testing.expectEqual(d(2026, 10, 11), try calculate(start, &.{"-3d"}));
    try std.testing.expectEqual(d(2026, 10, 28), try calculate(start, &.{"+2w"}));
    try std.testing.expectEqual(d(2026, 9, 30), try calculate(start, &.{"-2w"}));
}

test "calculate applies offsets left to right" {
    // Rollover makes the order observable: Jan 31 +1m is Mar 3, then -1m
    // is Feb 3, whereas applying -1m first would give Dec 31 then Jan 31.
    try std.testing.expectEqual(d(2026, 2, 3), try calculate(d(2026, 1, 31), &.{ "+1m", "-1m" }));
    try std.testing.expectEqual(d(2026, 1, 31), try calculate(d(2026, 1, 31), &.{ "-1m", "+1m" }));

    try std.testing.expectEqual(d(2027, 8, 17), try calculate(d(2026, 10, 14), &.{ "+1y", "-2m", "+3d" }));

    // A single argument may carry several whitespace-separated offsets.
    try std.testing.expectEqual(d(2027, 8, 17), try calculate(d(2026, 10, 14), &.{"+1y -2m\t+3d"}));
}

test "calculate rolls over month and leap day" {
    try std.testing.expectEqual(d(2026, 3, 3), try calculate(d(2026, 1, 31), &.{"+1m"}));
    try std.testing.expectEqual(d(2024, 3, 2), try calculate(d(2024, 1, 31), &.{"+1m"}));
    try std.testing.expectEqual(d(2025, 3, 1), try calculate(d(2024, 2, 29), &.{"+1y"}));
    try std.testing.expectEqual(d(2028, 2, 29), try calculate(d(2024, 2, 29), &.{"+4y"}));
}

test "calculate crosses year boundaries" {
    try std.testing.expectEqual(d(2027, 1, 3), try calculate(d(2026, 12, 31), &.{"+3d"}));
    try std.testing.expectEqual(d(2025, 12, 29), try calculate(d(2026, 1, 5), &.{"-1w"}));
    try std.testing.expectEqual(d(2027, 2, 28), try calculate(d(2026, 11, 28), &.{"+3m"}));
    try std.testing.expectEqual(d(2025, 11, 28), try calculate(d(2026, 2, 28), &.{"-3m"}));
    try std.testing.expectEqual(d(2016, 10, 14), try calculate(d(2026, 10, 14), &.{"-10y"}));
}

test "calculate reports errors" {
    const start = d(2026, 10, 14);

    try std.testing.expectError(error.InvalidOffset, calculate(start, &.{"abc"}));
    try std.testing.expectError(error.UnsupportedUnit, calculate(start, &.{"+3h"}));
    try std.testing.expectError(error.UnsupportedUnit, calculate(start, &.{ "+1d", "+3q" }));
    try std.testing.expectError(error.MissingUnit, calculate(start, &.{"+3"}));
    try std.testing.expectError(error.OffsetOverflow, calculate(start, &.{"+9223372036854775808d"}));

    try std.testing.expectError(error.DateOutOfRange, calculate(start, &.{"+9223372036854775807d"}));
    try std.testing.expectError(error.DateOutOfRange, calculate(start, &.{"+2000000000000w"}));
    try std.testing.expectError(error.DateOutOfRange, calculate(start, &.{"+9223372036854775807m"}));
    try std.testing.expectError(error.DateOutOfRange, calculate(start, &.{"-3000000000y"}));
    try std.testing.expectError(error.DateOutOfRange, calculate(start, &.{ "+2000000000y", "+2000000000y" }));
}
