// SPDX-License-Identifier: GPL-3.0-or-later

// The C functions read the state of the computer. Each needs '#Foreign', which 'main' supplies to 'live'.

(
	#Machine(..),
	live,
	fits,
)

// A #Machine is the computer that a program runs on.
#Machine = (
	// processors returns how many processors the computer has.
	processors = () -> Int,
	// has_directory reports whether there is a directory at the path.
	has_directory = (String) -> Bool,
)

processors : () -> Int = @extern("sample_processors")
has_directory : (String) -> Bool = @extern("sample_directory")

// live returns a service that asks this computer. Only who makes it needs the permission, not who uses it.
live = () <- (foreign : #Foreign) -> #Machine {
	#Machine(
		processors    = () -> Int { processors() <- (foreign) },
		has_directory = (path : String) -> Bool { has_directory(path) <- (foreign) },
	)
}

// fits reports whether the computer has a processor for each of 'count' tasks. A test gives it another computer.
fits = (count : Int) <- (machine : #Machine) -> Bool { machine.processors() >= count }
