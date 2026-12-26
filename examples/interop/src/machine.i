// SPDX-License-Identifier: GPL-3.0-or-later

// Functions that ask the computer. The region does not promise anything, so each of them needs '#Foreign', and so does
// whoever calls it, up to 'main'.

(
	#Machine(..),
	here,
	fits,
)

#Machine = (processors = () -> Int, has_directory = (String) -> Bool)

--- csharp
using System;
using System.IO;

public static long Processors() => Environment.ProcessorCount;
public static bool HasDirectory(string path) => Directory.Exists(path);

--- i
// A service that asks this computer. Only who makes it needs the permission, not who uses it.
here = () <- (foreign : #Foreign) -> #Machine {
	#Machine(
		processors    = () -> Int { processors() <- (foreign) },
		has_directory = (path : String) -> Bool { has_directory(path) <- (foreign) },
	)
}

// Whether the computer has a processor for each of a number of tasks. A test gives it another computer.
fits = (tasks : Int) <- (machine : #Machine) -> Bool { machine.processors() >= tasks }
