// SPDX-License-Identifier: GPL-3.0-or-later

// A type is a set of values. What can be said about sets can be written as a type.

(
	Workday,
	hours,
	percent,
	larger,
)

// Day is a day of the week. A literal is the type of one value, and '|' unites types.
Day = "monday" | "tuesday" | "wednesday" | "thursday" | "friday" | "saturday" | "sunday"

// Workday is a day that is not in the weekend: '-' takes values away from a type.
Workday = Day - "saturday" - "sunday"

// hours returns how many hours of work a day has.
hours : (Workday) -> Int = ("friday") { 6 } & (_) { 8 }

// ratio returns 'part' as a percentage of 'whole'. 'Int - 0' is every whole number but 0, so a division by zero is
// found when the program is compiled, not when it runs.
ratio = (part : Int, whole : Int - 0) -> Int { part * 100 / whole }

// percent returns 'part' as a percentage of 'whole', such as "75%", or "none" if 'whole' is 0.
percent = (part : Int, whole : Int) -> String {
	// After the first branch, 'nonzero' cannot be 0, and the compiler knows it.
	whole |> (0) { "none" } & (nonzero) { show(ratio(part, nonzero)) <> "%" }
}

// larger returns the greater of two values, or 'first' if neither is greater. 'Data' has every value without a function
// in it, which is what can be compared. 'A' stands for any type, and '&' keeps those of its values that are data.
larger = [A](first : A & Data, second : A & Data) -> A { @if(compare(first, second) >= 0, first, second) }
