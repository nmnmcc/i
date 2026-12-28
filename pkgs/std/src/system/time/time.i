// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The part of 'std/system/time' that 'std/data/schemas' needs as well: its types, and how they are written and read. It
// cannot be in 'std/system/time', whose schemas need 'std/data/schemas'. It has the name of that module, which is what
// messages call its types.
//
// Not for other packages: import 'std/system/time'.

(
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	#Instant(..),
	#Duration(..),
	#Calendar(..),
	parse,
	format,
	calendar,
	instant,
	is_zone,
)

// An #Instant is a moment: the milliseconds since 1970-01-01T00:00:00Z.
#Instant = (milliseconds = Int)

// A #Duration is a length of time in milliseconds. It can be negative.
#Duration = (milliseconds = Int)

// A #Calendar is an instant as the date and time that a clock in a time zone shows. 'weekday' is 1 on Monday and 7 on
// Sunday, and 'offset' is what the zone is ahead of UTC, in minutes.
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

--- csharp pure
using System;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;

private const long Least = -62135596800000;
private const long Most = 253402300799999;

// 'function' is the function of i that a panic names.
private static DateTimeOffset Moment(long milliseconds, string function)
{
    if (milliseconds < Least || milliseconds > Most)
        throw new InvalidOperationException(function + ": the instant is outside the years 1 to 9999.");
    return DateTimeOffset.FromUnixTimeMilliseconds(milliseconds);
}

private static bool TryZone(string name, out TimeZoneInfo zone) => TimeZoneInfo.TryFindSystemTimeZoneById(name, out zone!);

private static TimeZoneInfo Zone(string name, string function) =>
    TryZone(name, out var zone) ? zone : throw new InvalidOperationException($"{function}: there is no time zone '{name}'.");

private static DateTimeOffset Local(long milliseconds, string name, string function)
{
    if (name == "UTC") return Moment(milliseconds, function);
    var zone = Zone(name, function);
    return TimeZoneInfo.ConvertTime(Moment(milliseconds, function), zone);
}

public static bool Known(string zone) => zone == "UTC" || TryZone(zone, out _);

// parse returns the instant that a date and time of ISO 8601 writes, such as "2026-12-24T18:30:00Z" or
// "2026-12-24T18:30:00.25+09:00", or '#None' if the text is none. A time without an offset is in UTC, and a date
// without a time is the start of that day.
public static Option<Instant> Parse(string text)
{
    // '.FFFFFFF' and 'K' also stand for nothing.
    var form = text.Length <= 10 ? "yyyy-MM-dd"
        : text.Length > 16 && text[16] == ':' ? "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK"
        : "yyyy-MM-dd'T'HH:mmK";
    return DateTimeOffset.TryParseExact(text, form, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var moment)
        ? new Some<Instant>(new(moment.ToUnixTimeMilliseconds()))
        : new None();
}

public static string Write(long milliseconds, string pattern, string zone)
{
    var moment = Local(milliseconds, zone, "time.format");
    if (pattern.Length > 0) return moment.ToString(pattern, CultureInfo.InvariantCulture);
    var offset = moment.Offset == TimeSpan.Zero ? "'Z'" : "zzz";
    var fraction = moment.Millisecond == 0 ? "" : ".fff";
    return moment.ToString("yyyy-MM-dd'T'HH:mm:ss" + fraction + offset, CultureInfo.InvariantCulture);
}

public static global::Calendar Shown(Instant instant, string zone)
{
    var moment = Local(instant.Milliseconds, zone, "time.calendar");
    // Monday is 1 and Sunday is 7, as in ISO 8601.
    var weekday = ((int)moment.DayOfWeek + 6) % 7 + 1;
    return new(moment.Year, moment.Month, moment.Day, moment.Hour, moment.Minute, moment.Second, moment.Millisecond,
        weekday, (long)moment.Offset.TotalMinutes);
}

public static Option<Instant> Compose(
    long year, long month, long day, long hour, long minute, long second, long millisecond, string zone)
{
    if (year < 1 || year > 9999 || month < 1 || month > 12 || day < 1 || day > DateTime.DaysInMonth((int)year, (int)month))
        return new None();
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59 || millisecond < 0 || millisecond > 999)
        return new None();
    var local = new DateTime((int)year, (int)month, (int)day, (int)hour, (int)minute, (int)second, (int)millisecond, DateTimeKind.Unspecified);
    var offset = TimeSpan.Zero;
    if (zone != "UTC")
    {
        var info = Zone(zone, "time.instant");
        // A time that a change of the clock skips does not exist. One that it repeats is first at the greater offset.
        if (info.IsInvalidTime(local)) return new None();
        offset = info.IsAmbiguousTime(local) ? info.GetAmbiguousTimeOffsets(local).Max() : info.GetUtcOffset(local);
    }
    return new Some<Instant>(new(new DateTimeOffset(local, offset).ToUnixTimeMilliseconds()));
}

--- i
// format returns an instant as text. Without a 'pattern' it is ISO 8601, such as "2026-12-24T18:30:00Z"; a pattern is a
// custom format of .NET, such as "yyyy/MM/dd". The zone is "UTC" or a name of the time zone database, such as
// "Asia/Tokyo". A zone that does not exist, or an instant outside the years 1 to 9999, stops the program.
format = (moment : #Instant, pattern : String = "", zone : String = "UTC") -> String {
	write(moment.milliseconds, pattern, zone)
}

// calendar returns what a calendar and a clock in the zone show at an instant. A zone that does not exist, or an
// instant outside the years 1 to 9999, stops the program.
calendar = (moment : #Instant, zone : String = "UTC") -> #Calendar {
	shown(moment, zone)
}

// instant returns the instant at which a clock in the zone shows this date and time, if there is one. If the clock is
// set back and shows the time twice, it is the first. A zone that does not exist stops the program.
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
	compose(year, month, day, hour, minute, second, millisecond, zone)
}

// is_zone reports whether there is a time zone with this name.
is_zone = (name : String) -> Bool { known(name) }
