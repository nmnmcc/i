// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Instants and durations, counted in milliseconds, and the calendar. Reading the time needs '#Clock', so a test can
// set it. 'compare' and '==' order and compare instants and durations.

(
	(#Clock) = std/clock,
	(if, show) = std/core,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	data = std/schema,
	std/strings,
)

(
	#Instant(..),
	#Duration(..),
	#Calendar(..),
	now,
	since_epoch,
	parse,
	format,
	calendar,
	instant,
	is_zone,
	milliseconds,
	seconds,
	minutes,
	hours,
	days,
	add,
	subtract,
	between,
	scale,
	elapsed_since,
	sleep,
	describe,
	schema,
	duration_schema,
)

--- C#
using System;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;

private const long Least = -62135596800000;
private const long Most = 253402300799999;

private static DateTimeOffset Moment(long milliseconds)
{
    if (milliseconds < Least || milliseconds > Most)
        throw new InvalidOperationException("time: the instant is outside the years 1 to 9999.");
    return DateTimeOffset.FromUnixTimeMilliseconds(milliseconds);
}

private static bool TryZone(string name, out TimeZoneInfo zone) => TimeZoneInfo.TryFindSystemTimeZoneById(name, out zone!);

private static DateTimeOffset Local(long milliseconds, string name)
{
    if (name == "UTC") return Moment(milliseconds);
    if (!TryZone(name, out var zone)) throw new InvalidOperationException("time: there is no time zone " + name + ".");
    return TimeZoneInfo.ConvertTime(Moment(milliseconds), zone);
}

public static bool Known(string zone) => zone == "UTC" || TryZone(zone, out _);

// A date and time of ISO 8601, such as "2026-12-24T18:30:00Z" or "2026-12-24T18:30:00.25+09:00". A time without an
// offset is in UTC, and a date without a time is the start of that day.
public static ValueTask<R> Read<R>(string text, Func<long, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    string[] forms =
    {
        "yyyy-MM-dd",
        "yyyy-MM-dd'T'HH:mm",
        "yyyy-MM-dd'T'HH:mm:ss",
        "yyyy-MM-dd'T'HH:mm:ss.FFFFFFF",
        "yyyy-MM-dd'T'HH:mmK",
        "yyyy-MM-dd'T'HH:mm:ssK",
        "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK",
    };
    return DateTimeOffset.TryParseExact(text, forms, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var moment)
        ? found(moment.ToUnixTimeMilliseconds())
        : missing();
}

public static string Write(long milliseconds, string pattern, string zone)
{
    var moment = Local(milliseconds, zone);
    if (pattern.Length > 0) return moment.ToString(pattern, CultureInfo.InvariantCulture);
    var offset = moment.Offset == TimeSpan.Zero ? "'Z'" : "zzz";
    var fraction = moment.Millisecond == 0 ? "" : ".fff";
    return moment.ToString("yyyy-MM-dd'T'HH:mm:ss" + fraction + offset, CultureInfo.InvariantCulture);
}

public static ValueTask<R> Fields<R>(
    long milliseconds, string zone, Func<long, long, long, long, long, long, long, long, long, ValueTask<R>> made)
{
    var moment = Local(milliseconds, zone);
    // Monday is 1 and Sunday is 7, as in ISO 8601.
    var weekday = ((int)moment.DayOfWeek + 6) % 7 + 1;
    return made(moment.Year, moment.Month, moment.Day, moment.Hour, moment.Minute, moment.Second, moment.Millisecond,
        weekday, (long)moment.Offset.TotalMinutes);
}

public static R Compose<R>(
    long year, long month, long day, long hour, long minute, long second, long millisecond, string zone,
    Func<long, R> found, Func<R> missing)
{
    if (year < 1 || year > 9999 || month < 1 || month > 12 || day < 1 || day > DateTime.DaysInMonth((int)year, (int)month))
        return missing();
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59 || millisecond < 0 || millisecond > 999)
        return missing();
    var local = new DateTime((int)year, (int)month, (int)day, (int)hour, (int)minute, (int)second, (int)millisecond, DateTimeKind.Unspecified);
    var offset = TimeSpan.Zero;
    if (zone != "UTC")
    {
        if (!TryZone(zone, out var info)) throw new InvalidOperationException("time: there is no time zone " + zone + ".");
        // A time that a change of the clock skips does not exist. One that it repeats is first at the greater offset.
        if (info.IsInvalidTime(local)) return missing();
        offset = info.IsAmbiguousTime(local) ? info.GetAmbiguousTimeOffsets(local).Max() : info.GetUtcOffset(local);
    }
    return found(new DateTimeOffset(local, offset).ToUnixTimeMilliseconds());
}

--- i
// A moment: the milliseconds since 1970-01-01T00:00:00Z.
#Instant = (milliseconds = Int)

// A length of time in milliseconds. It can be negative.
#Duration = (milliseconds = Int)

// An instant as the date and time that a clock in a time zone shows. 'weekday' is 1 on Monday and 7 on Sunday, and
// 'offset' is what the zone is ahead of UTC, in minutes.
#Calendar = (
	year        = Int,
	month       = Int,
	day         = Int,
	hour        = Int,
	minute      = Int,
	second      = Int,
	millisecond = Int,
	weekday     = Int,
	offset      = Int,
)

// The current instant.
now = () <- (clock : #Clock) -> #Instant { #Instant(milliseconds = clock.now()) }

// The instant that is this long after 1970-01-01T00:00:00Z.
since_epoch = (duration : #Duration) -> #Instant { #Instant(milliseconds = duration.milliseconds) }

// The instant that an ISO 8601 date, or date and time, stands for. A time without an offset is in UTC.
parse = (text : String) -> Option[#Instant] {
	read(
		text,
		(found : Int) -> Option[#Instant] { #Some(#Instant(milliseconds = found)) },
		() -> Option[#Instant] { #None() },
	)
}

// An instant as text. Without a 'pattern' it is ISO 8601, such as "2026-12-24T18:30:00Z"; a pattern is a custom
// format of .NET, such as "yyyy/MM/dd". The zone is "UTC" or a name of the time zone database, such as "Asia/Tokyo".
format = (moment : #Instant, pattern : String = "", zone : String = "UTC") -> String {
	write(moment.milliseconds, pattern, zone)
}

// What a calendar and a clock in the zone show at an instant. A zone that does not exist stops the program.
calendar = (moment : #Instant, zone : String = "UTC") -> #Calendar {
	fields(
		moment.milliseconds,
		zone,
		(
			year        : Int,
			month       : Int,
			day         : Int,
			hour        : Int,
			minute      : Int,
			second      : Int,
			millisecond : Int,
			weekday     : Int,
			offset      : Int,
		) -> #Calendar {
			#Calendar(
				year        = year,
				month       = month,
				day         = day,
				hour        = hour,
				minute      = minute,
				second      = second,
				millisecond = millisecond,
				weekday     = weekday,
				offset      = offset,
			)
		},
	)
}

// The instant at which a clock in the zone shows this date and time, if there is one. If the clock is set back and shows
// the time twice, it is the first.
instant = (
	year        : Int,
	month       : Int,
	day         : Int,
	hour        : Int = 0,
	minute      : Int = 0,
	second      : Int = 0,
	millisecond : Int = 0,
	zone        : String = "UTC",
) -> Option[#Instant] {
	compose(
		year,
		month,
		day,
		hour,
		minute,
		second,
		millisecond,
		zone,
		(found : Int) -> Option[#Instant] { #Some(#Instant(milliseconds = found)) },
		() -> Option[#Instant] { #None() },
	)
}

// Whether there is a time zone with this name.
is_zone = (name : String) -> Bool { known(name) }

milliseconds = (count : Int) -> #Duration { #Duration(milliseconds = count) }

seconds = (count : Int) -> #Duration { #Duration(milliseconds = count * 1000) }

minutes = (count : Int) -> #Duration { #Duration(milliseconds = count * 60000) }

hours = (count : Int) -> #Duration { #Duration(milliseconds = count * 3600000) }

days = (count : Int) -> #Duration { #Duration(milliseconds = count * 86400000) }

// A later instant, or a longer duration.
add = (moment : #Instant, duration : #Duration) {
	#Instant(milliseconds = moment.milliseconds + duration.milliseconds)
} & (first : #Duration, second : #Duration) {
	#Duration(milliseconds = first.milliseconds + second.milliseconds)
}

// An earlier instant, or a shorter duration.
subtract = (moment : #Instant, duration : #Duration) {
	#Instant(milliseconds = moment.milliseconds - duration.milliseconds)
} & (first : #Duration, second : #Duration) {
	#Duration(milliseconds = first.milliseconds - second.milliseconds)
}

// The time from the first instant to the second. It is negative if the second is earlier.
between = (from : #Instant, to : #Instant) -> #Duration {
	#Duration(milliseconds = to.milliseconds - from.milliseconds)
}

// A duration that is 'factor' times as long.
scale = (duration : #Duration, factor : Int) -> #Duration {
	#Duration(milliseconds = duration.milliseconds * factor)
}

// The time that has passed since an instant.
elapsed_since = (start : #Instant) -> #Duration { between(start, now()) }

// Waits for a duration. A negative one does not wait.
sleep = (duration : #Duration) <- (clock : #Clock) -> () { clock.sleep(duration.milliseconds) }

// A duration for people, such as "1d 2h 3m 4.005s".
describe = (duration : #Duration) -> String {
	total = duration.milliseconds
	@if(total < 0, "-" <> positive(0 - total), positive(total))
}

// The schema of an instant: a string of ISO 8601.
schema = data.string
	|> data.format("date-time")
	|> data.transform_or(
		(text : String) {
			parse(text)
			|> (#Some(found)) { #Ok(found) }
			 & (#None()) { #Error("Expected a date and time, such as 2026-12-24T18:30:00Z.") }
		},
		(moment : #Instant) -> String { format(moment) },
	)

// The schema of a duration: a number of milliseconds.
duration_schema = data.int
	|> data.transform(
		(count : Int) -> #Duration { #Duration(milliseconds = count) },
		(duration : #Duration) -> Int { duration.milliseconds },
	)

positive = (total : Int) -> String {
	part = (count : Int, unit : String, rest : String) -> String {
		@if(count == 0, rest, show(count) <> unit <> @if(rest == "", "", " " <> rest))
	}
	rest_seconds = total % 60000
	whole = rest_seconds / 1000
	fraction = rest_seconds % 1000
	last = @if(
		fraction == 0,
		@if(whole == 0 && total >= 60000, "", show(whole) <> "s"),
		show(whole) <> "." <> strings.pad_start(show(fraction), 3, "0") <> "s",
	)
	part(total / 86400000, "d", part(total / 3600000 % 24, "h", part(total / 60000 % 60, "m", last)))
}
