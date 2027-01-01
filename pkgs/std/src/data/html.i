// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Define a page at compile time with @html("page", "<p>Hello</p>").

(
	std/collections/arrays,
	std/data/strings,
	std/syntax,
)

(
	html,
)

// html defines a String with the given name. It joins the lines with a line feed and preserves the markup as written.
html = (name : String, ..lines : String) <- (compiler : #Compiler) -> #Syntax {
	name
	|> ("") { syntax.error("A page needs a name.") }
	 & (_) {
		page = compiler.at(syntax.var(name), 1, 1)
		text = strings.join(arrays.of(..lines), "\n")
		syntax.definitions(arrays.of((page, syntax.text(text))))
	 }
}
