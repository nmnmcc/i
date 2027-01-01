// SPDX-License-Identifier: GPL-3.0-or-later

// Verify the stable form and a second pass through the same formatter.

(
	(format) = compiler/formatting,
)

(
	ordered_headers,
	separators,
	columns,
	malformed,
)

expect = (input : String, output : String) {
	testing.equal(format(input), output)
	testing.equal(format(output), output)
}

ordered_headers = () {
	input = "(z/b, (b, a) = z/a,\n\na/c)\n(z, a)\nz=1\na=2"
	header = "(\n\t(a, b) = z/a,\n\tz/b,\n\n\ta/c,\n)\n\n(\n\tz,\n\ta,\n)\n\n"
	expect(input, header <> "z = 1\na = 2\n")
}

separators = () {
	expect("f=(){; // Keep\nx; -1}", "f = () { // Keep\n\tx;\n\t-1\n}\n")
	expect("a=(1,\n2 // Last\n)", "a = (\n\t1,\n\t2, // Last\n)\n")
}

columns = () {
	expect("x=\"😀\" // one\ny=\"a\" // two", "x = \"😀\" // one\ny = \"a\" // two\n")
}

malformed = () {
	catch(() { format("x = (") })
	|> (#Error(fault)) { testing.equal(fault.rule, "3.5") }
	 & (#Ok(_)) { panic("Formatted an unclosed group.") }
}
