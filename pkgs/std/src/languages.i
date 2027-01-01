// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The interface to a language of a region. A language of i can produce C
// declarations by calling 'c' with the same text that follows a divider.

(
	c,
)

// c returns the syntax of the declarations that bind i functions to C symbols.
// Their definitions belong to the C file beside the module.
c = (options : String, text : String) <- (compiler : #Compiler) -> #Syntax {
	compiler.compile("C", options, text)
}
