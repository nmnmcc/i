// SPDX-License-Identifier: GPL-3.0-or-later

// Uses the macros of 'macros', and a table that was computed while the program compiled.

(
	(crc32) = macros/checksums,
	macros/macros,
)

// Defines 'red' as 0, 'green' as 1, and 'blue' as 2.
@macros.enumerate((red, green, blue))

main = () {
	text = "checked while compiling"
	@macros.inspect(text)
	@macros.inspect(blue)
	print(show((red, green, blue)))
	print(show(@macros.percent(40)))
	print(show(crc32(encoding.to_utf8("123456789"))))
}
