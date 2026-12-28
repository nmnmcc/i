// SPDX-License-Identifier: GPL-3.0-or-later

// The syntax tree of a regular expression.

(
	#Class(..),
	#Sequence(..),
	#Choice(..),
	#Star(..),
	#Plus(..),
	#Optional(..),
	Node,
	literal,
)

// #Class matches one character: one within one of the ranges or, if it is negated, one outside all of them.
#Class = (negated = Bool, ranges = Array[(low = String, high = String)])

#Sequence = (Array[Node])
#Choice = (first = Node, second = Node)
#Star = (Node)
#Plus = (Node)
#Optional = (Node)

// Node is a node of the syntax tree: a class of characters, parts one after another, a choice between two nodes, or a
// repetition of one, as '*', '+', or '?' writes it.
Node = #Class | #Sequence | #Choice | #Star | #Plus | #Optional

// literal returns the node that matches 'character' and nothing else.
literal = (character : String) -> #Class {
	#Class(negated = #False(), ranges = arrays.of((low = character, high = character)))
}
