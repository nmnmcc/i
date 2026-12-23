// SPDX-License-Identifier: GPL-3.0-or-later

// Translates expressions into instructions.

(
	(#Number, #Name, #Binary, #Let, #IfZero, #Print, Expression) = virtual_machine/language,
	(#Push, #Load, #Store, #Apply, #JumpIfZero, #Jump, #Output, Instruction) = virtual_machine/machine,
)

(#UnknownName(..), compile)

#UnknownName = (String)

// 'scope' maps each visible name to its slot, and 'free' is the first unused slot.
translate = (expression : Expression, scope : #Map(String, Int), free : Int)
	<- (fail : #Fail(#UnknownName)) -> Array(Instruction) {
	expression
	|> (#Number(n)) { [#Push(n)] }
	& (#Name(name)) {
		maps.get(scope, name)
		|> (#Some(slot)) { [#Load(slot)] }
		& (#None()) { raise(#UnknownName(name)) }
	}
	& (#Binary(operator, left, right)) {
		arrays.concat([translate(left, scope, free), translate(right, scope, free), [#Apply(operator)]])
	}
	& (#Let(name, value, body)) {
		arrays.concat([
			translate(value, scope, free),
			[#Store(free)],
			translate(body, maps.insert(scope, name, free), free + 1),
		])
	}
	& (#IfZero(condition, zero, other)) {
		when_zero = translate(zero, scope, free)
		otherwise = translate(other, scope, free)
		arrays.concat([
			translate(condition, scope, free),
			[#JumpIfZero(arrays.length(otherwise) + 1)],
			otherwise,
			[#Jump(arrays.length(when_zero))],
			when_zero,
		])
	}
	& (#Print(value, rest)) {
		arrays.concat([translate(value, scope, free), [#Output()], translate(rest, scope, free)])
	}
}

// Translates a whole program, in which no name is in scope yet.
compile = (program : Expression) <- (fail : #Fail(#UnknownName)) -> Array(Instruction) {
	translate(program, maps.empty(), 0)
}
