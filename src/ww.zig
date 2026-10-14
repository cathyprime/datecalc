const std = @import("std");
const win32 = @import("win32");

pub const Error = error{
    InvalidOffset,
    InvalidDay,
    DuplicateOffset,
    DuplicateDay,
    BufferTooSmall,
    OutOfMemory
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

    var local_time: win32.SYSTEMTIME = undefined;
    win32.GetLocalTime(&local_time);

    const current_days = daysFromCivil(
        @intCast(local_time.wYear),
        @intCast(local_time.wMonth),
        @intCast(local_time.wDay),
    );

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

const Date = struct {
    year: i32,
    month: u8,
    day: u8,
};

const IsoWeek = struct {
    year: i32,
    number: u8,
};

fn isoWeek(date: Date) IsoWeek {
    const days = daysFromCivil(date.year, date.month, date.day);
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

fn daysFromCivil(year_input: i32, month_input: u8, day_input: u8) i64 {
    var year: i64 = year_input;
    const month: i64 = month_input;
    const day: i64 = day_input;

    year -= if (month <= 2) 1 else 0;

    const era = @divFloor(year, 400);
    const year_of_era = year - era * 400;
    const adjusted_month = month + if (month > 2) @as(i64, -3) else 9;

    const day_of_year = @divFloor(153 * adjusted_month + 2, 5) + day - 1;

    const day_of_era =
        year_of_era * 365 +
        @divFloor(year_of_era, 4) -
        @divFloor(year_of_era, 100) +
        day_of_year;

    return era * 146097 + day_of_era - 719468;
}

fn civilFromDays(days_input: i64) Date {
    const days = days_input + 719468;
    const era = @divFloor(days, 146097);
    const day_of_era = days - era * 146097;

    const year_of_era = @divFloor(
        day_of_era -
        @divFloor(day_of_era, 1460) +
        @divFloor(day_of_era, 36524) -
        @divFloor(day_of_era, 146096),
        365,
    );

    var year = year_of_era + era * 400;

    const day_of_year =
        day_of_era -
        (365 * year_of_era +
        @divFloor(year_of_era, 4) -
        @divFloor(year_of_era, 100));

    const month_prime = @divFloor(5 * day_of_year + 2, 153);
    const day = day_of_year - @divFloor(153 * month_prime + 2, 5) + 1;

    const month = month_prime + if (month_prime < 10) @as(i64, 3) else -9;

    year += if (month <= 2) 1 else 0;

    return .{
        .year = @intCast(year),
        .month = @intCast(month),
        .day = @intCast(day),
    };
}
