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

// #UnknownName says that a program uses a name that no 'let' around it binds.
#UnknownName = (name = String)

// compile returns the instructions of 'program'. It raises '#UnknownName' for a name that no 'let' binds.
compile = (program : Expression) -> Array[Instruction] { translate(program, maps.empty(), 0) }

// translate returns the instructions of an expression. 'scope' maps each visible name to its slot, and 'free' is the
// first slot that nothing uses.
translate = (expression : Expression, scope : #Map[String, Int], free : Int) -> Array[Instruction] {
	expression
	|> (#Number(number)) { arrays.of(#Push(number)) }
	 & (#Name(name)) {
		maps.get(scope, name)
		|> (#Some(slot)) { arrays.of(#Load(slot)) }
		 & (#None()) { raise(#UnknownName(name = name)) }
	 }
	 & (#Binary(operator, first, second)) {
		arrays.concat(arrays.of(
			translate(first, scope, free),
			translate(second, scope, free),
			arrays.of(#Apply(operator)),
		))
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
