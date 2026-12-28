// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#None, #Some) = std/options,
	(#Console, print, print_error) = std/system/console,
	std/testing,
)

(
	what_is_written_is_kept,
	input_is_read_by_line,
	a_line_is_read_without_the_carriage_return_of_its_break,
	the_rest_of_the_input_is_read,
	a_silent_console_keeps_nothing,
)

what_is_written_is_kept = () {
	kept = console.capture("", () <- (console : #Console) {
		print("a")
		print_error("b")
		console.write("c")
		1
	})
	testing.equal(kept, (value = 1, output = "a\nc", errors = "b\n"))
}

input_is_read_by_line = () {
	read = console.capture("first\n\nlast", () <- (console : #Console) { arrays.init(4, (_) { console.read_line() }) })
	testing.equal(read.value, arrays.of(#Some("first"), #Some(""), #Some("last"), #None()))
}

a_line_is_read_without_the_carriage_return_of_its_break = () {
	read = console.capture("first\r\n\r\nlast\r", () <- (console : #Console) {
		arrays.init(4, (_) { console.read_line() })
	})
	testing.equal(read.value, arrays.of(#Some("first"), #Some(""), #Some("last"), #None()))
}

the_rest_of_the_input_is_read = () {
	read = console.capture("first\nsecond\nthird", () <- (console : #Console) {
		_ = console.read_line()
		(console.read_all(), console.read_all(), console.read_line())
	})
	testing.equal(read.value, ("second\nthird", "", #None()))
}

a_silent_console_keeps_nothing = () {
	testing.equal(console.silent(() <- (console : #Console) {
		print("unheard")
		(console.read_line(), console.read_all())
	}), (#None(), ""))
}
