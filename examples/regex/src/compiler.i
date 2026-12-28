// SPDX-License-Identifier: GPL-3.0-or-later

// From a syntax tree to the program of a small machine, by Thompson's construction.

(
	regex/parser,
	(#Choice, #Class, #Optional, #Plus, #Sequence, #Star, Node) = regex/syntax,
)

(
	#Read(..),
	#Split(..),
	#Jump(..),
	Instruction,
	compile,
)

// #Read reads one character that its class matches, and goes on with the next instruction.
#Read = (#Class)

// #Split starts a thread at each of two places, which are counted from the instruction.
#Split = (first = Int, second = Int)

// #Jump goes on at a place that is counted from the instruction.
#Jump = (Int)

// Instruction is an instruction of a machine whose threads are positions in its program. Jumps are relative, so that
// programs can be joined without being rewritten. A thread that reaches the end of its program has matched.
Instruction = #Read | #Split | #Jump

// compile returns the program that matches what 'pattern' describes. It raises a 'parser.ParseError' if 'pattern' is
// not a regular expression.
compile = (pattern : String) -> Array[Instruction] { translate(parser.parse(pattern)) }

translate : (Node) -> Array[Instruction] =
	  (class : #Class) { arrays.of(#Read(class)) }
	& (#Sequence(parts)) { arrays.flat_map(parts, translate) }
	& (#Choice(first, second)) {
		first_code = translate(first)
		second_code = translate(second)
		arrays.concat(arrays.of(
			arrays.of(#Split(first = 1, second = arrays.length(first_code) + 2)),
			first_code,
			arrays.of(#Jump(arrays.length(second_code) + 1)),
			second_code,
		))
	}
	& (#Star(node)) {
		body = translate(node)
		size = arrays.length(body)
		arrays.concat(arrays.of(arrays.of(#Split(first = 1, second = size + 2)), body, arrays.of(#Jump(-size - 1))))
	}
	& (#Plus(node)) {
		body = translate(node)
		arrays.append(body, arrays.of(#Split(first = -arrays.length(body), second = 1)))
	}
	& (#Optional(node)) {
		body = translate(node)
		arrays.append(arrays.of(#Split(first = 1, second = arrays.length(body) + 1)), body)
	}
