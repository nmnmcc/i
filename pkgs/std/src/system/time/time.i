// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The part of 'std/system/time' that 'std/data/schemas' needs as well: its types, and how they are written and read. It
// cannot be in 'std/system/time', whose schemas need 'std/data/schemas'. It has the name of that module, which is what
// messages call its types.
//
// Not for other packages: import 'std/system/time'.

(
	std/collections/arrays,
	(Option) = std/options,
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

known : (String) -> Bool = @extern("i_p_zone", pure = #True())
read_iso : (String) -> Array[Int] = @extern("i_p_parse_iso", pure = #True())
write : (Int, String, String) -> String = @extern("i_p_format_time", pure = #True())
fields : (Int, String) -> Array[Int] = @extern("i_p_calendar", pure = #True())
compose : (Int, Int, Int, Int, Int, Int, Int, String) -> Array[Int] = @extern("i_p_instant", pure = #True())

// parse returns the instant of an ISO 8601 date or date and time. The default offset is UTC.
parse = (text : String) -> Option[#Instant] {
	as_instant(read_iso(text))
}

as_instant = (moments : Array[Int]) -> Option[#Instant] {
	options.map(arrays.first(moments), (value) { #Instant(milliseconds = value) })
}

// format returns an instant as text. Without a 'pattern' it is ISO 8601, such as "2026-12-24T18:30:00Z"; a pattern is a
// custom date and time format, such as "yyyy/MM/dd". The zone is "UTC" or a name of the time zone database, such as
// "Asia/Tokyo". A zone that does not exist, or an instant outside the years 1 to 9999, stops the program.
format = (moment : #Instant, pattern : String = "", zone : String = "UTC") -> String {
	write(moment.milliseconds, pattern, zone)
}

// calendar returns what a calendar and a clock in the zone show at an instant. A zone that does not exist, or an
// instant outside the years 1 to 9999, stops the program.
calendar = (moment : #Instant, zone : String = "UTC") -> #Calendar {
	parts = fields(moment.milliseconds, zone)
	#Calendar(
		year        = arrays.at(parts, 0),
		month       = arrays.at(parts, 1),
		day         = arrays.at(parts, 2),
		hour        = arrays.at(parts, 3),
		minute      = arrays.at(parts, 4),
		second      = arrays.at(parts, 5),
		millisecond = arrays.at(parts, 6),
		weekday     = arrays.at(parts, 7),
		offset      = arrays.at(parts, 8),
	)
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
	as_instant(compose(year, month, day, hour, minute, second, millisecond, zone))
}

// is_zone reports whether there is a time zone with this name.
is_zone = (name : String) -> Bool { known(name) }
