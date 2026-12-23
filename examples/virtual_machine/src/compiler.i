// SPDX-License-Identifier: GPL-3.0-or-later

// Translates expressions into instructions.

(
	(#Binary, #IfZero, #Let, #Name, #Number, #Print, Expression) = virtual_machine/language,
	(#Apply, #Jump, #JumpIfZero, #Load, #Output, #Push, #Store, Instruction) = virtual_machine/machine,
)

(
	#UnknownName(..),
	compile,
)

#UnknownName = (String)

// 'scope' maps each visible name to its slot, and 'free' is the first unused slot.
translate = (expression : Expression, scope : #Map[String, Int], free : Int)
	<- (fail : #Fail[#UnknownName]) -> Array[Instruction] {
	expression
	|> (#Number(n)) { arrays.of(#Push(n)) }
	 & (#Name(name)) {
		maps.get(scope, name)
		|> (#Some(slot)) { arrays.of(#Load(slot)) }
		 & (#None()) { raise(#UnknownName(name)) }
	 }
	 & (#Binary(operator, left, right)) {
		arrays.concat(arrays.of(translate(left, scope, free), translate(right, scope, free), arrays.of(#Apply(operator))))
	 }
	 & (#Let(name, value, body)) {
		arrays.concat(arrays.of(
			translate(value, scope, free),
			arrays.of(#Store(free)),
			translate(body, maps.insert(scope, name, free), free + 1),
		))
	 }
	 & (#IfZero(condition, zero, other)) {
		when_zero = translate(zero, scope, free)
		otherwise = translate(other, scope, free)
		arrays.concat(arrays.of(
			translate(condition, scope, free),
			arrays.of(#JumpIfZero(arrays.length(otherwise) + 1)),
			otherwise,
			arrays.of(#Jump(arrays.length(when_zero))),
			when_zero,
		))
	 }
	 & (#Print(value, rest)) {
		arrays.concat(arrays.of(translate(value, scope, free), arrays.of(#Output()), translate(rest, scope, free)))
	 }
}

// Translates a whole program, in which no name is in scope yet.
compile = (program : Expression) <- (fail : #Fail[#UnknownName]) -> Array[Instruction] {
	translate(program, maps.empty(), 0)
}
