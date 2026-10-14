const std = @import("std");
const win32 = @import("win32");

pub const Date = struct {
    year: i32,
    month: u8,
    day: u8,
};

pub const Error = error{Overflow};

const days_per_year = 365;

// The civil-date conversions below are Howard Hinnant's algorithms:
// https://howardhinnant.github.io/date_algorithms.html

/// The Gregorian calendar repeats every 400 years (an "era"). An era has
/// 365 days per year plus 97 leap days, because every 4th year is
/// a leap year, except every 100th, except every 400th.
const years_per_era = 400;
const days_per_era =
    years_per_era * days_per_year +
    years_per_era / 4 -
    years_per_era / 100 +
    years_per_era / 400;

/// Spans counted from the start of an era. The civil-date algorithm starts
/// each year on March 1 so that February 29, when present, is the last
/// day of its year and therefore the last day of each of these spans.
const days_per_4_years = 4 * days_per_year + 1;
const days_per_century = 100 * days_per_year + 24;

/// Days from 0000-03-01, the start of era 0, to 1970-01-01, which is day 0.
const days_to_unix_epoch = daysFromEraOrigin(1970, 1, 1);

/// March-based month lengths repeat in 5-month blocks of 31+30+31+30+31
/// days (March-July, August-December), so `(153 * month + 2) / 5` is the
/// number of days before `month`, counting March as month 0.
const days_per_5_months = 153;

const min_days = daysFromCivil(std.math.minInt(i32), 1, 1);
const max_days = daysFromCivil(std.math.maxInt(i32), 12, 31);

pub fn today() Date {
    var local_time: win32.SYSTEMTIME = undefined;
    win32.GetLocalTime(&local_time);

    return .{
        .year = @intCast(local_time.wYear),
        .month = @intCast(local_time.wMonth),
        .day = @intCast(local_time.wDay),
    };
}

pub fn addDays(value: Date, days: i64) Error!Date {
    const start = daysFromCivil(value.year, value.month, value.day);
    return fromDays(try std.math.add(i64, start, days));
}

pub fn addWeeks(value: Date, weeks: i64) Error!Date {
    return addDays(value, try std.math.mul(i64, weeks, 7));
}

/// Moves by calendar months while keeping the day of month. A day that
/// does not exist in the target month rolls over into the following
/// month(s), so January 31 + 1 month is March 2 or 3.
pub fn addMonths(value: Date, months: i64) Error!Date {
    const month_index = @as(i64, value.year) * 12 + (value.month - 1);
    const target = try std.math.add(i64, month_index, months);

    const year = std.math.cast(i32, @divFloor(target, 12)) orelse
        return error.Overflow;

    const first_of_month: Date = .{
        .year = year,
        .month = @intCast(@mod(target, 12) + 1),
        .day = 1,
    };

    return addDays(first_of_month, value.day - 1);
}

/// Same rollover rule as `addMonths`, so February 29 + 1 year is March 1.
pub fn addYears(value: Date, years: i64) Error!Date {
    return addMonths(value, try std.math.mul(i64, years, 12));
}

fn fromDays(days: i64) Error!Date {
    if (days < min_days or days > max_days) {
        return error.Overflow;
    }

    return civilFromDays(days);
}

pub fn daysFromCivil(year: i32, month: u8, day: u8) i64 {
    return daysFromEraOrigin(year, month, day) - days_to_unix_epoch;
}

/// Days since 0000-03-01, the start of era 0.
fn daysFromEraOrigin(year_input: i32, month_input: u8, day_input: u8) i64 {
    var year: i64 = year_input;
    const month: i64 = month_input;
    const day: i64 = day_input;

    year -= if (month <= 2) 1 else 0;

    const era = @divFloor(year, years_per_era);
    const year_of_era = year - era * years_per_era;
    const adjusted_month = month + if (month > 2) @as(i64, -3) else 9;

    const day_of_year = @divFloor(days_per_5_months * adjusted_month + 2, 5) + day - 1;

    const day_of_era =
        year_of_era * days_per_year +
        @divFloor(year_of_era, 4) -
        @divFloor(year_of_era, 100) +
        day_of_year;

    return era * days_per_era + day_of_era;
}

pub fn civilFromDays(days_input: i64) Date {
    const days = days_input + days_to_unix_epoch;
    const era = @divFloor(days, days_per_era);
    const day_of_era = days - era * days_per_era;

    // Remove the leap days before `day_of_era` so the remainder divides
    // into 365-day years. A leap day ends every 4-year span and the era,
    // hence the `- 1`, which keeps that leap day in the earlier year;
    // century years have no leap day, so one is added back per century.
    // The counts are only exact enough for the division to pick the year.
    const year_of_era = @divFloor(
        day_of_era -
            @divFloor(day_of_era, days_per_4_years - 1) +
            @divFloor(day_of_era, days_per_century) -
            @divFloor(day_of_era, days_per_era - 1),
        days_per_year,
    );

    var year = year_of_era + era * years_per_era;

    const day_of_year =
        day_of_era -
        (days_per_year * year_of_era +
            @divFloor(year_of_era, 4) -
            @divFloor(year_of_era, 100));

    const month_prime = @divFloor(5 * day_of_year + 2, days_per_5_months);
    const day = day_of_year - @divFloor(days_per_5_months * month_prime + 2, 5) + 1;

    const month = month_prime + if (month_prime < 10) @as(i64, 3) else -9;

    year += if (month <= 2) 1 else 0;

    return .{
        .year = @intCast(year),
        .month = @intCast(month),
        .day = @intCast(day),
    };
}

fn d(year: i32, month: u8, day: u8) Date {
    return .{ .year = year, .month = month, .day = day };
}

test "civil day conversion" {
    try std.testing.expectEqual(146097, days_per_era);
    try std.testing.expectEqual(1461, days_per_4_years);
    try std.testing.expectEqual(36524, days_per_century);
    try std.testing.expectEqual(719468, days_to_unix_epoch);
    try std.testing.expectEqual(@as(i64, 0), daysFromCivil(1970, 1, 1));
    try std.testing.expectEqual(@as(i64, 11016), daysFromCivil(2000, 2, 29));
    try std.testing.expectEqual(@as(i64, -1), daysFromCivil(1969, 12, 31));
    try std.testing.expectEqual(d(2000, 2, 29), civilFromDays(11016));
    try std.testing.expectEqual(d(1969, 12, 31), civilFromDays(-1));

    for ([_]Date{
        d(1, 1, 1),
        d(1600, 2, 29),
        d(1900, 3, 1),
        d(2026, 10, 14),
        d(30827, 12, 31),
        d(std.math.minInt(i32), 1, 1),
        d(std.math.maxInt(i32), 12, 31),
    }) |value| {
        const days = daysFromCivil(value.year, value.month, value.day);
        try std.testing.expectEqual(value, civilFromDays(days));
    }
}

test "add days and weeks" {
    try std.testing.expectEqual(d(2026, 10, 14), try addDays(d(2026, 10, 14), 0));
    try std.testing.expectEqual(d(2026, 10, 17), try addDays(d(2026, 10, 14), 3));
    try std.testing.expectEqual(d(2026, 10, 11), try addDays(d(2026, 10, 14), -3));
    try std.testing.expectEqual(d(2027, 1, 2), try addDays(d(2026, 12, 30), 3));
    try std.testing.expectEqual(d(2024, 2, 29), try addDays(d(2024, 2, 28), 1));
    try std.testing.expectEqual(d(2026, 10, 28), try addWeeks(d(2026, 10, 14), 2));
    try std.testing.expectEqual(d(2025, 12, 26), try addWeeks(d(2026, 1, 2), -1));
}

test "add months rolls over missing days" {
    try std.testing.expectEqual(d(2026, 3, 3), try addMonths(d(2026, 1, 31), 1));
    try std.testing.expectEqual(d(2024, 3, 2), try addMonths(d(2024, 1, 31), 1));
    try std.testing.expectEqual(d(2026, 5, 1), try addMonths(d(2026, 3, 31), 1));
    try std.testing.expectEqual(d(2026, 3, 3), try addMonths(d(2025, 12, 31), 2));
    try std.testing.expectEqual(d(2025, 12, 1), try addMonths(d(2026, 1, 31), -2));
    try std.testing.expectEqual(d(2027, 1, 15), try addMonths(d(2026, 11, 15), 2));
    try std.testing.expectEqual(d(2025, 11, 15), try addMonths(d(2026, 2, 15), -3));
    try std.testing.expectEqual(d(2026, 10, 14), try addMonths(d(2026, 10, 14), 0));
}

test "add years rolls over leap day" {
    try std.testing.expectEqual(d(2025, 3, 1), try addYears(d(2024, 2, 29), 1));
    try std.testing.expectEqual(d(2023, 3, 1), try addYears(d(2024, 2, 29), -1));
    try std.testing.expectEqual(d(2028, 2, 29), try addYears(d(2024, 2, 29), 4));
    try std.testing.expectEqual(d(2100, 3, 1), try addYears(d(2096, 2, 29), 4));
    try std.testing.expectEqual(d(2000, 2, 29), try addYears(d(1996, 2, 29), 4));
}

test "date arithmetic overflow" {
    const max_int = std.math.maxInt(i64);
    const min_int = std.math.minInt(i64);

    try std.testing.expectError(error.Overflow, addDays(d(2026, 1, 1), max_int));
    try std.testing.expectError(error.Overflow, addDays(d(2026, 1, 1), min_int));
    try std.testing.expectError(error.Overflow, addWeeks(d(2026, 1, 1), max_int / 2));
    try std.testing.expectError(error.Overflow, addMonths(d(2026, 1, 1), max_int));
    try std.testing.expectError(error.Overflow, addMonths(d(2026, 1, 1), min_int));
    try std.testing.expectError(error.Overflow, addYears(d(2026, 1, 1), max_int / 2));
    try std.testing.expectError(error.Overflow, addYears(d(2026, 1, 1), 3_000_000_000));
    try std.testing.expectError(error.Overflow, addDays(d(std.math.maxInt(i32), 12, 31), 1));
    try std.testing.expectError(error.Overflow, addDays(d(std.math.minInt(i32), 1, 1), -1));

    try std.testing.expectEqual(
        d(std.math.maxInt(i32), 12, 31),
        try addDays(d(std.math.maxInt(i32), 12, 30), 1),
    );
}
