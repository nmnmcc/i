// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// HTML as the text of a region, which a program sends as it is written.
//
//     (html) = std/data/html
//
//     --- html page
//     <p>Hello</p>
//     --- i

(
	std/collections/arrays,
	std/syntax,
)

(
	html,
)

// html is the language of a page: the region '--- html page' defines 'page' as its text, a String. A region without a
// name on the divider is a mistake.
html =
	  ("", _ : String) -> #Syntax { syntax.error("A page has a name, as in '--- html page'.") }
	& (name : String, text : String) <- (compiler : #Compiler) -> #Syntax {
		// The name stands on the divider, which is line 0, where an editor looks for it.
		page = compiler.at(syntax.var(name), 0, 1)
		syntax.definitions(arrays.of((page, syntax.text(text))))
	}
