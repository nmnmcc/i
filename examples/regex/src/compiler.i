// SPDX-License-Identifier: GPL-3.0-or-later

// From a syntax tree to the program of a small machine.

(
	(#Class, #Sequence, #Choice, #Star, #Plus, #Optional, Node) = regex/syntax,
	(parse) = regex/parser,
)

(#Read(..), #Split(..), #Jump(..), Instruction, regex)

// A program for a machine whose threads are positions in it. Jumps are relative, so that programs can be joined
// without being rewritten. A thread that reaches the end of its program has matched.
#Read = (#Class)
#Split = (Int, Int)
#Jump = (Int)
Instruction = #Read | #Split | #Jump

// Thompson's construction.
compile : (Node) -> Array(Instruction) =
	(class : #Class) { [#Read(class)] }
	& (#Sequence(parts)) { arrays.flat_map(parts, compile) }
	& (#Choice(a, b)) {
		first = compile(a)
		second = compile(b)
		arrays.concat([
			[#Split(1, arrays.length(first) + 2)],
			first,
			[#Jump(arrays.length(second) + 1)],
			second
		])
	}
	& (#Star(a)) {
		body = compile(a)
		size = arrays.length(body)
		arrays.concat([[#Split(1, size + 2)], body, [#Jump(-size - 1)]])
	}
	& (#Plus(a)) {
		body = compile(a)
		arrays.append(body, [#Split(-arrays.length(body), 1)])
	}
	& (#Optional(a)) {
		body = compile(a)
		arrays.append([#Split(1, arrays.length(body) + 1)], body)
	}

regex = (pattern : String) { compile(parse(pattern)) }
