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

// One character: within one of the ranges or, if the class is negated, outside all of them.
#Class = (Bool, Array[(String, String)])
#Sequence = (Array[Node])
#Choice = (Node, Node)
#Star = (Node)
#Plus = (Node)
#Optional = (Node)
Node = #Class | #Sequence | #Choice | #Star | #Plus | #Optional

literal = (c : String) { #Class(#False(), arrays.of((c, c))) }
