// SPDX-License-Identifier: GPL-3.0-or-later

// A stack machine. Its state is a value, and each instruction makes the next one.

((#Add, #Subtract, #Multiply, #Divide, Operator) = virtual_machine/language)

(
	#Push(..), #Load(..), #Store(..), #Apply(..), #JumpIfZero(..), #Jump(..), #Output(..), Instruction,
	#Console(..), #DivisionByZero(..), run,
)

#Push = (Int)
#Load = (Int)
#Store = (Int)
#Apply = (Operator)
#JumpIfZero = (Int)   // a jump skips this number of instructions
#Jump = (Int)
#Output = ()
Instruction = #Push | #Load | #Store | #Apply | #JumpIfZero | #Jump | #Output

#DivisionByZero = ()

#Machine = (next = Int, stack = List(Int), slots = #Map(Int, Int))
#Console = (write = (Int) -> ())

apply = (#Add(), a : Int, b : Int) { a + b }
& (#Subtract(), a : Int, b : Int) { a - b }
& (#Multiply(), a : Int, b : Int) { a * b }
& (#Divide(), a : Int, b : Int) { @if(b == 0, raise(#DivisionByZero()), a / b) }

// Executes one instruction. 'next' already points to the instruction that follows it.
step = (instruction : Instruction, m : #Machine) <- (console : #Console, fail : #Fail(#DivisionByZero)) -> #Machine {
	(instruction, m.stack)
	|> ((#Push(n), stack)) { #Machine(..m, stack = #Cons(n, stack)) }
	& ((#Load(slot), stack)) { #Machine(..m, stack = #Cons(options.get(maps.get(m.slots, slot)), stack)) }
	& ((#Store(slot), #Cons(value, rest))) { #Machine(..m, stack = rest, slots = maps.insert(m.slots, slot, value)) }
	& ((#Apply(operator), #Cons(b, #Cons(a, rest)))) { #Machine(..m, stack = #Cons(apply(operator, a, b), rest)) }
	& ((#JumpIfZero(count), #Cons(value, rest))) {
		#Machine(..m, stack = rest, next = @if(value == 0, m.next + count, m.next))
	}
	& ((#Jump(count), _)) { #Machine(..m, next = m.next + count) }
	& ((#Output(), #Cons(value, rest))) {
		console.write(value)
		#Machine(..m, stack = rest)
	}
	& (_) { panic("The stack is empty, so the compiler has a defect.") }
}

// Executes until no instruction is left. The result is the value on top of the stack.
continue = (code : Array(Instruction), m : #Machine) <- (console : #Console, fail : #Fail(#DivisionByZero)) -> Int {
	arrays.get(code, m.next)
	|> (#None()) { options.get(lists.head(m.stack)) }
	& (#Some(instruction)) { continue(code, step(instruction, #Machine(..m, next = m.next + 1))) }
}

// Executes a program from its first instruction, with an empty stack and no variables.
run = (code : Array(Instruction)) <- (console : #Console, fail : #Fail(#DivisionByZero)) -> Int {
	continue(code, #Machine(next = 0, stack = #Nil(), slots = maps.empty()))
}
