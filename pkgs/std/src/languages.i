// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The languages of .NET that a region can be written in [6.4]. A language is a function: the compiler calls it with the rest
// of the divider and with the text of the region, and what it returns are the definitions that stand there [7.4]. These two
// pass the text to the compilers of the toolchain. This module has no regions itself, because every other one can.

(
	csharp,
	fsharp,
)

// Members of a static class in C#. The public methods are functions of the module.
csharp = (options : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	compiler.compile("C#", options, text)
}

// The declarations of a module in F#. The functions that are not private are functions of the module.
fsharp = (options : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	compiler.compile("F#", options, text)
}
