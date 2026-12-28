// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The languages of .NET that a region can be written in [6.4]. A language is a function: the compiler calls it with the
// rest of the divider and with the text of the region, and what it returns are the definitions that stand there [7.4].
// These two pass the text to the compilers of the toolchain.
//
//     --- csharp pure
//     public static long Twice(long number) => 2 * number;
//     --- i
//     four = twice(2)

(
	csharp,
	fsharp,
)

// This module has no regions itself, because every other one can.

// csharp is the language of C#: the text of a region is the members of a static class, whose public static methods are
// the functions of the region.
csharp = (options : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	compiler.compile("C#", options, text)
}

// fsharp is the language of F#: the text of a region is the declarations of a module, whose functions that are not
// private are the functions of the region.
fsharp = (options : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	compiler.compile("F#", options, text)
}
