const std = @import("std");
const date = @import("date.zig");

const Date = date.Date;
const daysFromCivil = date.daysFromCivil;
const civilFromDays = date.civilFromDays;

pub const Error = error{
    InvalidOffset,
    InvalidDay,
    DuplicateOffset,
    DuplicateDay,
    BufferTooSmall,
    OutOfMemory,
};

pub fn parse(buf: []u8, allocator: std.mem.Allocator, args: std.process.Args) Error![]const u8 {
    var offset: i32 = 0;
    var offset_seen = false;
    var day: ?u3 = null;

    var iterator = std.process.Args.Iterator.initAllocator(
        args,
        allocator,
    ) catch return error.OutOfMemory;

    defer iterator.deinit();

    // Skip the executable name.
    _ = iterator.skip();

    while (iterator.next()) |arg_z| {
        var tokens = std.mem.tokenizeAny(u8, arg_z, " \t\r\n");

        while (tokens.next()) |arg| {
            if (isOffset(arg)) {
                if (offset_seen) {
                    return error.DuplicateOffset;
                }

                offset = std.fmt.parseInt(i32, arg, 10) catch
                    return error.InvalidOffset;

                offset_seen = true;
            } else {
                if (day != null) {
                    return error.DuplicateDay;
                }

                day = parseDay(arg) orelse
                    return error.InvalidDay;
            }
        }
    }

    const today = date.today();
    const current_days = daysFromCivil(today.year, today.month, today.day);

    const target_days = current_days + @as(i64, offset) * 7;
    const target_date = civilFromDays(target_days);
    const week = isoWeek(target_date);

    return std.fmt.bufPrint(
        buf,
        "{d}WW{d:0>2}{s}",
        .{
            week.year,
            week.number,
            if (day) |value| daySuffix(value) else "",
        },
    ) catch error.BufferTooSmall;
}

fn isOffset(arg: []const u8) bool {
    return std.ascii.isDigit(arg[0]) or
        arg[0] == '+' or
        arg[0] == '-';
}

fn parseDay(input: []const u8) ?u3 {
    const weekdays = [_][]const u8{
        "sunday",
        "monday",
        "tuesday",
        "wednesday",
        "thursday",
        "friday",
        "saturday",
    };

    var result: ?u3 = null;

    for (weekdays, 0..) |weekday, index| {
        if (input.len > weekday.len) {
            continue;
        }

        if (!std.ascii.eqlIgnoreCase(input, weekday[0..input.len])) {
            continue;
        }

        // More than one prefix match means the input is ambiguous,
        // such as "s" or "t".
        if (result != null) {
            return null;
        }

        result = @intCast(index);
    }

    return result;
}

fn daySuffix(day: u3) []const u8 {
    return switch (day) {
        0 => ".0",
        1 => ".1",
        2 => ".2",
        3 => ".3",
        4 => ".4",
        5 => ".5",
        6 => ".6",
        else => unreachable,
    };
}

const IsoWeek = struct {
    year: i32,
    number: u8,
};

fn isoWeek(value: Date) IsoWeek {
    const days = daysFromCivil(value.year, value.month, value.day);
    const weekday = isoWeekday(days);

    // The ISO week-year is the Gregorian year containing this week's
    // Thursday.
    const thursday_days = days + 4 - weekday;
    const thursday = civilFromDays(thursday_days);
    const first_day = daysFromCivil(thursday.year, 1, 1);

    return .{
        .year = thursday.year,
        .number = @intCast(
            @divFloor(thursday_days - first_day, 7) + 1,
        ),
    };
}

fn isoWeekday(days: i64) i64 {
    // 1970-01-01 was Thursday (ISO weekday 4).
    return @mod(days + 3, 7) + 1;
}

test isoWeek {
    const cases = [_]struct { Date, IsoWeek }{
        .{ .{ .year = 2026, .month = 10, .day = 14 }, .{ .year = 2026, .number = 42 } },
        .{ .{ .year = 2021, .month = 1, .day = 3 }, .{ .year = 2020, .number = 53 } },
        .{ .{ .year = 2024, .month = 12, .day = 30 }, .{ .year = 2025, .number = 1 } },
        .{ .{ .year = 2026, .month = 1, .day = 1 }, .{ .year = 2026, .number = 1 } },
    };

    for (cases) |case| {
        try std.testing.expectEqual(case[1], isoWeek(case[0]));
    }
}

test parseDay {
    try std.testing.expectEqual(@as(?u3, 1), parseDay("mon"));
    try std.testing.expectEqual(@as(?u3, 4), parseDay("TH"));
    try std.testing.expectEqual(@as(?u3, null), parseDay("t"));
    try std.testing.expectEqual(@as(?u3, null), parseDay("mondays"));
}
