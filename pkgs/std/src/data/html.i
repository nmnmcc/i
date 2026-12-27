// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// HTML as the text of a region.

(
	std/collections/arrays,
	std/syntax,
)

(
	html,
)

// A page as it is written, which is a String with the name on the divider: '--- html page'.
html =
	  ("", _ : String) -> #Syntax { syntax.error("A page has a name, as in '--- html page'.") }
	& (name : String, text : String) <- (compiler : #Compiler) -> #Syntax {
		// The name stands on the divider, which is line 0, where an editor looks for it.
		page = compiler.at(syntax.var(name), 0, 1)
		syntax.definitions(arrays.of((page, syntax.text(text))))
	}
