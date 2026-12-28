// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Cron: times that repeat on the calendar, written as the expressions of the cron of Unix:
//
//     cron.run(cron.of("0 9 * * mon-fri"), (_) { send_report() }, zone = "Europe/Berlin")
//
// An expression has five fields, or six with the seconds first: minute (0-59), hour (0-23), day of the month (1-31),
// month (1-12 or jan-dec), and day of the week (0-7 or sun-sat, where 0 and 7 are Sunday). A field is a list of items
// separated by commas, each of them '*', a number, a range as '9-17', or one of these with a step, as '*/15' and
// '10-40/10'; '5/15' is from 5 to the end in steps of 15. '@yearly', '@monthly', '@weekly', '@daily', and '@hourly'
// stand for the obvious expressions.
//
// When both the day of the month and the day of the week are restricted, a day that matches either is taken, as the
// cron of Unix does: '0 0 13 * fri' is every Friday and every 13th. When one of the two fields starts with '*', a day
// has to match both.
//
// The times are those of a time zone. A time that the clocks skip when they move forward comes as much later as they
// moved. A time that they repeat when they move back comes once, at its first occurrence; but a schedule whose minute
// or hour field starts with '*', such as every 15 minutes, follows elapsed time and runs in both.

(
	(if, show) = std/core,
	(catch) = std/failures,
	(csharp) = std/languages,
	(#Error, #Ok, Result) = std/results,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	#Cron,
	#InvalidSchedule(..),
	parse,
	of,
	next,
	run,
	to_source,
)

// A #Cron is a schedule of times. Each of its fields of numbers is the set of those that it allows, as bits.
#Cron = (
	text     = String,
	seconds  = Int,
	minutes  = Int,
	hours    = Int,
	days     = Int,
	months   = Int,
	weekdays = Int,
	// Whether a day that matches the day of the month or the day of the week is taken, not only one that matches both.
	matches_either = Bool,
	// Whether the schedule runs in both of the times that a change of the clocks repeats.
	follows_elapsed_time = Bool,
)

// #InvalidSchedule says why an expression describes no schedule.
#InvalidSchedule = (message = String)

--- csharp pure

using System;
using System.Collections.Generic;
using System.Globalization;

private static readonly string[] MonthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
private static readonly string[] DayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"];

private sealed class Wrong(string message) : Exception(message);

public static Result<global::Cron, global::InvalidSchedule> Read(string text)
{
    try
    {
        var expression = text.Trim().ToLowerInvariant() switch
        {
            "@yearly" or "@annually" => "0 0 1 1 *",
            "@monthly" => "0 0 1 * *",
            "@weekly" => "0 0 * * 0",
            "@daily" or "@midnight" => "0 0 * * *",
            "@hourly" => "0 * * * *",
            var other => other,
        };
        var fields = expression.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        if (fields.Length != 5 && fields.Length != 6) throw new Wrong("it has " + fields.Length + " fields instead of 5 or 6");
        var first = fields.Length - 5;
        var seconds = first == 1 ? Field(fields[0], "second", 0, 59, null) : 1L;
        var minutes = Field(fields[first], "minute", 0, 59, null);
        var hours = Field(fields[first + 1], "hour", 0, 23, null);
        var days = Field(fields[first + 2], "day of the month", 1, 31, null);
        var months = Field(fields[first + 3], "month", 1, 12, MonthNames);
        var weekdays = Field(fields[first + 4], "day of the week", 0, 7, DayNames);
        // 7 is Sunday, as 0 is.
        weekdays = (weekdays | weekdays >> 7) & 0x7F;
        var matchesEither = !fields[first + 2].StartsWith('*') && !fields[first + 4].StartsWith('*');
        var followsElapsedTime = fields[first].StartsWith('*') || fields[first + 1].StartsWith('*');
        if (!matchesEither && !SomeDay(days, months)) throw new Wrong("no month has a day that it allows");
        return new Ok<global::Cron>(
            new global::Cron(text, seconds, minutes, hours, days, months, weekdays, matchesEither, followsElapsedTime));
    }
    catch (Wrong wrong)
    {
        var message = "'" + text + "' is not an expression of cron: " + wrong.Message + ".";
        return new Error<global::InvalidSchedule>(new global::InvalidSchedule(message));
    }
}

private static long Field(string field, string name, int least, int most, string[]? names)
{
    long bits = 0;
    foreach (var item in field.Split(','))
    {
        var slash = item.IndexOf('/');
        var step = 1;
        if (slash >= 0 && (!int.TryParse(item.AsSpan(slash + 1), NumberStyles.None, CultureInfo.InvariantCulture, out step) || step < 1))
            throw new Wrong("the step of the " + name + " '" + item + "' is not a number from 1");
        var range = slash < 0 ? item : item[..slash];
        int low, high;
        if (range == "*") (low, high) = (least, most);
        else
        {
            var dash = range.IndexOf('-');
            low = Number(dash < 0 ? range : range[..dash], name, least, most, names);
            high = dash < 0 ? (slash < 0 ? low : most) : Number(range[(dash + 1)..], name, least, most, names);
            // Sunday also ends a week, as in 'mon-sun'.
            if (names == DayNames && high == 0 && low > 0) high = 7;
            if (high < low) throw new Wrong("the range of the " + name + " '" + range + "' ends before it starts");
        }
        // A step can be longer than the field, whose numbers are small.
        for (long value = low; value <= high; value += step) bits |= 1L << (int)value;
    }
    return bits;
}

private static int Number(string text, string name, int least, int most, string[]? names)
{
    if (names != null)
    {
        var found = Array.IndexOf(names, text);
        if (found >= 0) return names == MonthNames ? found + 1 : found;
    }
    if (!int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out var value) || value < least || value > most)
        throw new Wrong("the " + name + " '" + text + "' is not from " + least + " to " + most);
    return value;
}

private static bool SomeDay(long days, long months)
{
    for (var month = 1; month <= 12; month++)
        if ((months >> month & 1) != 0 && (days & (2L << DateTime.DaysInMonth(2000, month)) - 2) != 0) return true;
    return false;
}

// The first time of the calendar at or after 'start', to the second, that the fields allow.
private static DateTime Match(global::Cron schedule, DateTime start)
{
    var time = new DateTime(start.Year, start.Month, start.Day, start.Hour, start.Minute, start.Second);
    // The calendar repeats after 400 years.
    var last = time.Year + 400;
    while (time.Year <= last)
    {
        if ((schedule.Months >> time.Month & 1) == 0) time = new DateTime(time.Year, time.Month, 1).AddMonths(1);
        else if (!DayAllowed(schedule, time)) time = time.Date.AddDays(1);
        else if ((schedule.Hours >> time.Hour & 1) == 0) time = time.Date.AddHours(time.Hour + 1);
        else if ((schedule.Minutes >> time.Minute & 1) == 0) time = time.Date.AddHours(time.Hour).AddMinutes(time.Minute + 1);
        else if ((schedule.Seconds >> time.Second & 1) == 0) time = time.AddSeconds(1);
        else return time;
    }
    throw new InvalidOperationException("cron.next: no time matches '" + schedule.Text + "'.");
}

private static bool DayAllowed(global::Cron schedule, DateTime time)
{
    var day = (schedule.Days >> time.Day & 1) != 0;
    var weekday = (schedule.Weekdays >> (int)time.DayOfWeek & 1) != 0;
    return schedule.MatchesEither ? day || weekday : day && weekday;
}

private static long Milliseconds(DateTime utc) => new DateTimeOffset(utc.Ticks, TimeSpan.Zero).ToUnixTimeMilliseconds();

private static DateTime Shown(long instant, TimeZoneInfo zone) =>
    TimeZoneInfo.ConvertTime(DateTimeOffset.FromUnixTimeMilliseconds(instant), zone).DateTime;

// Whether the clocks of the zone change within a day of the instant.
private static bool Changing(long instant, TimeZoneInfo zone) =>
    zone.GetUtcOffset(DateTimeOffset.FromUnixTimeMilliseconds(instant - 86400000))
        != zone.GetUtcOffset(DateTimeOffset.FromUnixTimeMilliseconds(instant + 86400000));

public static long Following(global::Cron schedule, long after, string name)
{
    if (name == "UTC")
        return Milliseconds(Match(schedule, DateTimeOffset.FromUnixTimeMilliseconds(after).UtcDateTime.AddSeconds(1)));
    if (!TimeZoneInfo.TryFindSystemTimeZoneById(name, out var zone))
        throw new InvalidOperationException($"cron.next: there is no time zone '{name}'.");
    // Where the clocks change, a later time of the calendar can come earlier, so the search starts a few hours back and
    // takes the earliest instant after 'after'.
    var from = Shown(after, zone);
    var time = Match(schedule, Changing(after, zone) ? from.AddHours(-3) : from.AddSeconds(1));
    long? best = null;
    while (true)
    {
        foreach (var instant in Instants(schedule, time, zone))
            if (instant > after && (best == null || instant < best)) best = instant;
        if (best is long found && (!Changing(found, zone) || time > Shown(found, zone).AddHours(3))) return found;
        time = Match(schedule, time.AddSeconds(1));
    }
}

// The instants at which the clocks of the zone show the time.
private static IEnumerable<long> Instants(global::Cron schedule, DateTime time, TimeZoneInfo zone)
{
    if (zone.IsInvalidTime(time))
        // Skipped: as much later as the clocks moved.
        yield return Milliseconds(time - zone.GetUtcOffset(time.AddDays(-1)));
    else if (zone.IsAmbiguousTime(time))
    {
        var offsets = zone.GetAmbiguousTimeOffsets(time);
        yield return Milliseconds(time - offsets.Max());
        if (schedule.FollowsElapsedTime) yield return Milliseconds(time - offsets.Min());
    }
    else yield return Milliseconds(time - zone.GetUtcOffset(time));
}

--- i
// parse returns the schedule that 'text' describes. A text that describes none raises '#InvalidSchedule'.
parse = (text : String) <- (_ : #Fail[#InvalidSchedule]) -> #Cron { results.or_raise(read(text)) }

// of returns the schedule of an expression that the program writes. A text that is none stops the program.
of = (text : String) -> #Cron {
	catch(() { parse(text) })
	|> (#Ok(schedule)) { schedule }
	 & (#Error(#InvalidSchedule(message))) { panic("cron.of: " <> message) }
}

// next returns the first time of the schedule after the instant 'after', in the zone: "UTC" or a name of the time zone
// database, such as "Asia/Tokyo". A zone that does not exist stops the program.
next = (schedule : #Cron, after : time.#Instant, zone : String = "UTC") -> time.#Instant {
	time.#Instant(milliseconds = following(schedule, after.milliseconds, zone))
}

// run calls 'task' at every time of the schedule, with the time at which it was due, until it is cancelled. A time that
// passes while 'task' runs is left out, so one call ends before the next starts.
run = [A, N](schedule : #Cron, task : (time.#Instant) <- (..N) -> A, zone : String = "UTC") <- (clock : #Clock) -> Never {
	due = next(schedule, time.#Instant(milliseconds = clock.now()), zone)
	wait_until(due.milliseconds)
	_ = task(due)
	run(schedule, task, zone)
}

// to_source returns what 'show' writes for a schedule.
to_source = (schedule : #Cron) -> String { "cron.of(" <> show(schedule.text) <> ")" }

wait_until = (due : Int) <- (clock : #Clock) -> () {
	left = due - clock.now()
	@if(left > 0, {
		clock.sleep(left)
		wait_until(due)
	}, ())
}
