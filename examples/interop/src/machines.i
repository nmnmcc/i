// SPDX-License-Identifier: GPL-3.0-or-later

// Functions that ask the computer. The region does not promise anything, so each of them needs '#Foreign', and so does
// whoever calls it, up to 'main'.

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

--- csharp
using System;
using System.IO;

public static long Processors() => Environment.ProcessorCount;
public static bool HasDirectory(string path) => Directory.Exists(path);

--- i
// live returns a service that asks this computer. Only who makes it needs the permission, not who uses it.
live = () <- (foreign : #Foreign) -> #Machine {
	#Machine(
		processors    = () -> Int { processors() <- (foreign) },
		has_directory = (path : String) -> Bool { has_directory(path) <- (foreign) },
	)
}

// fits reports whether the computer has a processor for each of 'count' tasks. A test gives it another computer.
fits = (count : Int) <- (machine : #Machine) -> Bool { machine.processors() >= count }
