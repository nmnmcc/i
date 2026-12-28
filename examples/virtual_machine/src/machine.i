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

// #Push pushes a number.
#Push = (Int)

// #Load pushes the value of a variable slot.
#Load = (Int)

// #Store pops a value into a variable slot.
#Store = (Int)

// #Apply pops two numbers and pushes the result of the operator on them.
#Apply = (Operator)

// #JumpIfZero pops a value, and skips this number of instructions if it is 0.
#JumpIfZero = (Int)

// #Jump skips this number of instructions.
#Jump = (Int)

// #Output pops a value and writes it.
#Output = ()

// Instruction is an instruction of the machine.
Instruction = #Push | #Load | #Store | #Apply | #JumpIfZero | #Jump | #Output

// #DivisionByZero says that a program divides by 0.
#DivisionByZero = ()

#Machine = (next = Int, stack = List[Int], slots = #Map[Int, Int])

// run executes 'code' from its first instruction, with an empty stack and no variables, and returns the value that is
// on top of the stack at the end. It raises '#DivisionByZero' where the code divides by 0.
run = (code : Array[Instruction]) -> Int { continue(code, #Machine(next = 0, stack = #Nil(), slots = maps.empty())) }

// continue executes instructions until none is left, and returns the value on top of the stack.
continue = (code : Array[Instruction], machine : #Machine) -> Int {
	arrays.get(code, machine.next)
	|> (#None()) { options.or_panic(lists.head(machine.stack)) }
	 & (#Some(instruction)) { continue(code, step(instruction, #Machine(..machine, next = machine.next + 1))) }
}

// step executes one instruction. 'next' of the machine already points to the instruction that follows it.
step = (instruction : Instruction, machine : #Machine) -> #Machine {
	(instruction, machine.stack)
	|> ((#Push(number), stack)) { #Machine(..machine, stack = #Cons(number, stack)) }
	 & ((#Load(slot), stack)) {
		#Machine(..machine, stack = #Cons(options.or_panic(maps.get(machine.slots, slot)), stack))
	 }
	 & ((#Store(slot), #Cons(value, rest))) {
		#Machine(..machine, stack = rest, slots = maps.insert(machine.slots, slot, value))
	 }
	 & ((#Apply(operator), #Cons(second, #Cons(first, rest)))) {
		#Machine(..machine, stack = #Cons(apply(operator, first, second), rest))
	 }
	 & ((#JumpIfZero(count), #Cons(value, rest))) {
		#Machine(..machine, stack = rest, next = @if(value == 0, machine.next + count, machine.next))
	 }
	 & ((#Jump(count), _)) { #Machine(..machine, next = machine.next + count) }
	 & ((#Output(), #Cons(value, rest))) {
		print("output " <> show(value))
		#Machine(..machine, stack = rest)
	 }
	 & ((_ : #Store | #Apply | #JumpIfZero | #Output, _)) {
		panic("machine.step: the stack holds too few values, so the compiler has a defect.")
	 }
}

apply : (Operator, Int, Int) <- (#Fail[#DivisionByZero]) -> Int =
	  (#Add(), first, second) { first + second }
	& (#Subtract(), first, second) { first - second }
	& (#Multiply(), first, second) { first * second }
	& (#Divide(), first, second) { @if(second == 0, raise(#DivisionByZero()), first / second) }
