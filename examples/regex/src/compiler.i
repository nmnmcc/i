// SPDX-License-Identifier: GPL-3.0-or-later

// From a syntax tree to the program of a small machine.

(
	(parse) = regex/parser,
	(#Choice, #Class, #Optional, #Plus, #Sequence, #Star, Node) = regex/syntax,
)

(
	#Read(..),
	#Split(..),
	#Jump(..),
	Instruction,
	regex,
)

// A program for a machine whose threads are positions in it. Jumps are relative, so that programs can be joined
// without being rewritten. A thread that reaches the end of its program has matched.
#Read = (#Class)
#Split = (Int, Int)
#Jump = (Int)
Instruction = #Read | #Split | #Jump

// Thompson's construction.
compile : (Node) -> Array[Instruction] =
	  (class : #Class) { arrays.of(#Read(class)) }
	& (#Sequence(parts)) { arrays.flat_map(parts, compile) }
	& (#Choice(first, second)) {
		first_code = compile(first)
		second_code = compile(second)
		arrays.concat(arrays.of(
			arrays.of(#Split(1, arrays.length(first_code) + 2)),
			first_code,
			arrays.of(#Jump(arrays.length(second_code) + 1)),
			second_code,
		))
	}
	& (#Star(a)) {
		body = compile(a)
		size = arrays.length(body)
		arrays.concat(arrays.of(arrays.of(#Split(1, size + 2)), body, arrays.of(#Jump(-size - 1))))
	}
	& (#Plus(a)) {
		body = compile(a)
		arrays.append(body, arrays.of(#Split(-arrays.length(body), 1)))
	}
	& (#Optional(a)) {
		body = compile(a)
		arrays.append(arrays.of(#Split(1, arrays.length(body) + 1)), body)
	}

regex = (pattern : String) { compile(parse(pattern)) }
