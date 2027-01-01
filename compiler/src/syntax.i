// SPDX-License-Identifier: GPL-3.0-or-later

// The syntax of a module [3]. A key, a label, or a spread has the same place on an expression,
// a pattern, and a written type. Keep the original token even when a shorthand changes its name.

(
	(#Place) = compiler/core,
	(#Token) = compiler/tokens,
)

(
	Form,
	Rest,
	#Spelling(..),
	#Node(..),
	#Import(..),
	#Export(..),
	#SourceFile(..),
	node,
	synthetic,
	unary,
	binary,
	part,
)

// Form distinguishes the uses of the same tree. In a pattern a variable binds a name.
// In an expression it reads that name.
Form = "literal" | "var" | "keys" | "call" | "get" | "function" | "branch" | "block" | "bind" | "define" | "provide" | "op" | "named" | "choice" | "both" | "except" | "arrow" | "macro" | "quote" | "insert" | "hole" | "foreign" | "frozen" | "input"

// Rest says which keys an item stands for [3.8].
Rest = "single" | "positions" | "labels" | "others"

// A #Spelling keeps source positions that would otherwise disappear when
// the parser applies a generic type or attaches a label to a value.
#Spelling = (key = Option[#Place], variables = Array[#Token], applied = Option[#Node])

plain = #Spelling(key = #None(), variables = arrays.of(), applied = #None())

// A #Node has its parts in source order. The label, parameter name, rest and default value
// belong to this occurrence of the node in a set. An absent name is the empty string.
// The resolver gives each node an id. A binding is the id of a declaration, or zero
// for a name that denotes no definition. A row carries a list of services [4.6].
// A generated node comes from an expansion. A nonzero point identifies a statement for coverage.
#Node = (
	id         = Int,
	point      = Int,
	binding    = Int,
	row        = Bool,
	generated  = Bool,
	form       = Form,
	token      = #Token,
	spelling   = #Spelling,
	name       = String,
	parts      = Array[#Node],
	label      = String,
	parameter  = String,
	rest       = Rest,
	fallback   = Option[#Node],
	annotation = Option[#Node],
	guard      = Option[#Node],
	parameters = Array[String],
	arguments  = Array[#Node],
	needs      = Array[#Node],
)

// An #Import names a module, with an optional alias and names to use unqualified [3.14].
#Import = (at = #Place, path_at = #Place, alias = Option[String], names = Array[(#Place, String)], path = String)

// An #Export can make a constructor available with its type [3.14].
#Export = (at = #Place, name = String, constructor = Bool)

// A #SourceFile contains the imports, the exports and a block of top-level definitions.
#SourceFile = (imports = Array[#Import], exports = Array[#Export], body = #Node)

// node makes a tree at a token.
node = (form : Form, token : #Token, name : String = "", parts : Array[#Node] = arrays.of()) -> #Node {
	#Node(
		id         = 0,
		point      = 0,
		binding    = 0,
		row        = #False(),
		generated  = #False(),
		form       = form,
		token      = token,
		spelling   = plain,
		name       = name,
		parts      = parts,
		label      = "",
		parameter  = "",
		rest       = "single",
		fallback   = #None(),
		annotation = #None(),
		guard      = #None(),
		parameters = arrays.of(),
		arguments  = arrays.of(),
		needs      = arrays.of(),
	)
}

// synthetic builds an inferred or implicit node without a written occurrence.
synthetic = (form : Form, name : String) -> #Node {
	at = #Place(file = -2, line = 0, column = 0)
	node(form, #Token(kind = "symbol", text = name, at = at, close = 0), name)
}

// unary makes a node with one part and the name of its token.
unary = (form : Form, token : #Token, value : #Node) -> #Node {
	node(form, token, token.text, arrays.of(value))
}

// binary makes a node with two parts and the name of its token.
binary = (form : Form, token : #Token, left : #Node, right : #Node) -> #Node {
	node(form, token, token.text, arrays.of(left, right))
}

// part reads a child by its position.
part = (tree : #Node, index : Int) -> #Node { arrays.at(tree.parts, index) }
