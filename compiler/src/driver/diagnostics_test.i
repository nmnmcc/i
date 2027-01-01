// SPDX-License-Identifier: GPL-3.0-or-later

// A diagnostic retains the user's indentation, sorts by path and names
// the rule in the specification.

(
	(#Place) = compiler/core,
	(describe) = compiler/driver/diagnostics,
	(#Fault) = compiler/faults,
)

(
	positions,
	limits,
)

fault = (file : Int, column : Int) -> #Fault {
	#Fault(rule = "3.10", message = "Undefined.", at = #Some(#Place(file = file, line = 2, column = column)))
}

positions = () {
	text = describe(arrays.of(fault(0, 5), fault(1, 2)), (id) {
		@if(id == 0, ("b.i", "//\n\t🦊 x\r\n"), ("a.i", "\n o"))
	})
	testing.equal(text, "a.i:2:2: I0310: Undefined.\n     o\n     ^\nb.i:2:5: I0310: Undefined.\n    \t🦊 x\n    \t  ^\n")
}

limits = () {
	long = "\n" <> strings.repeat("中", 101)
	report = (count : Int) { describe(arrays.init(count, (i) { fault(0, i + 1) }), (_) { ("file", long) }) }
	testing.equal(arrays.length(strings.lines(report(10))), 10)
	testing.equal(report(11), report(10) <> "error: 1 more error is not shown.\n")
	testing.equal(report(27), report(10) <> "error: 17 more errors are not shown.\n")
}
