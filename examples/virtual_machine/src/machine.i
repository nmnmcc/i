// SPDX-License-Identifier: GPL-3.0-or-later

// A stack machine. Its state is a value, and each instruction makes the next one.

(
	(#Add, #Divide, #Multiply, #Subtract, Operator) = virtual_machine/language,
)

(
	#Push(..),
	#Load(..),
	#Store(..),
	#Apply(..),
	#JumpIfZero(..),
	#Jump(..),
	#Output(..),
	Instruction,
	#DivisionByZero(..),
	run,
)

#Push = (Int)
#Load = (Int)
#Store = (Int)
#Apply = (Operator)
#JumpIfZero = (Int) // a jump skips this number of instructions
#Jump = (Int)
#Output = ()
Instruction = #Push | #Load | #Store | #Apply | #JumpIfZero | #Jump | #Output

#DivisionByZero = ()

#Machine = (next = Int, stack = List[Int], slots = #Map[Int, Int])

apply =
	  (#Add(), first : Int, second : Int) { first + second }
	& (#Subtract(), first : Int, second : Int) { first - second }
	& (#Multiply(), first : Int, second : Int) { first * second }
	& (#Divide(), first : Int, second : Int) { @if(second == 0, raise(#DivisionByZero()), first / second) }

// Executes one instruction. 'next' already points to the instruction that follows it.
step = (instruction : Instruction, m : #Machine) -> #Machine {
	(instruction, m.stack)
	|> ((#Push(n), stack)) { #Machine(..m, stack = #Cons(n, stack)) }
	 & ((#Load(slot), stack)) { #Machine(..m, stack = #Cons(options.or_panic(maps.get(m.slots, slot)), stack)) }
	 & ((#Store(slot), #Cons(value, rest))) { #Machine(..m, stack = rest, slots = maps.insert(m.slots, slot, value)) }
	 & ((#Apply(operator), #Cons(second, #Cons(first, rest)))) { #Machine(..m, stack = #Cons(apply(operator, first, second), rest)) }
	 & ((#JumpIfZero(count), #Cons(value, rest))) {
		#Machine(..m, stack = rest, next = @if(value == 0, m.next + count, m.next))
	 }
	 & ((#Jump(count), _)) { #Machine(..m, next = m.next + count) }
	 & ((#Output(), #Cons(value, rest))) {
		print("output " <> show(value))
		#Machine(..m, stack = rest)
	 }
	 & (_) { panic("The stack is empty, so the compiler has a defect.") }
}

// Executes until no instruction is left. The result is the value on top of the stack.
continue = (code : Array[Instruction], m : #Machine) -> Int {
	arrays.get(code, m.next)
	|> (#None()) { options.or_panic(lists.head(m.stack)) }
	 & (#Some(instruction)) { continue(code, step(instruction, #Machine(..m, next = m.next + 1))) }
}

// Executes a program from its first instruction, with an empty stack and no variables.
run = (code : Array[Instruction]) -> Int {
	continue(code, #Machine(next = 0, stack = #Nil(), slots = maps.empty()))
}
