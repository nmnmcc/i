// SPDX-License-Identifier: GPL-3.0-or-later

// A type is a set of values. What can be said about sets can be written as a type.

(
	Day,
	Workday,
	hours,
	percent,
	larger,
)

// A literal is the type of one value, '|' unites types, and '-' takes values away.
Day = "monday" | "tuesday" | "wednesday" | "thursday" | "friday" | "saturday" | "sunday"
Workday = Day - "saturday" - "sunday"

hours = (day : Workday) -> Int { day |> ("friday") { 6 } & (_) { 8 } }

// Every whole number but 0. Dividing by zero is found when the program is compiled, not when it runs.
ratio = (part : Int, whole : Int - 0) { part * 100 / whole }

// After the first branch, 'some' cannot be 0 any more, and the compiler knows it.
percent = (part : Int, whole : Int) { whole |> (0) { "none" } & (some) { show(ratio(part, some)) <> "%" } }

// 'Data' has every value without a function in it, which is what can be compared. 'A' stands for any type, and '&' keeps
// those of its values that are data.
larger = [A](first : A & Data, second : A & Data) -> A { @if(compare(first, second) >= 0, first, second) }
