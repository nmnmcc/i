// SPDX-License-Identifier: GPL-3.0-or-later

// A virtual machine. 'compile' turns an expression tree into instructions for a stack machine, and 'run' executes
// them. The program demonstrates unions of nominal types, patterns over a pair of values, maps and lists from the
// standard library, failures for the mistakes of a source program, and a service through which the machine writes.

// ---- the source language ----

#Number = (Int)
#Name = (String)
#Binary = (Operator, Expression, Expression)
#Let = (String, Expression, Expression)
#IfZero = (Expression, Expression, Expression)
#Print = (Expression, Expression)   // prints the first value and continues with the second
Expression = #Number | #Name | #Binary | #Let | #IfZero | #Print

#Add = ()
#Subtract = ()
#Multiply = ()
#Divide = ()
Operator = #Add | #Subtract | #Multiply | #Divide

// ---- the machine ----

#Push = (Int)
#Load = (Int)
#Store = (Int)
#Apply = (Operator)
#JumpIfZero = (Int)   // a jump skips this number of instructions
#Jump = (Int)
#Output = ()
Instruction = #Push | #Load | #Store | #Apply | #JumpIfZero | #Jump | #Output

#UnknownName = (String)
#DivisionByZero = ()

// 'scope' maps each visible name to its slot, and 'free' is the first unused slot.
compile = (expression : Expression, scope : #Map(String, Int), free : Int)
	<- (fail : #Fail(#UnknownName)) -> Array(Instruction) {
	expression
	|> (#Number(n)) { [#Push(n)] }
	& (#Name(name)) {
		maps.get(scope, name)
		|> (#Some(slot)) { [#Load(slot)] }
		& (#None()) { raise(#UnknownName(name)) }
	}
	& (#Binary(operator, left, right)) {
		arrays.concat([compile(left, scope, free), compile(right, scope, free), [#Apply(operator)]])
	}
	& (#Let(name, value, body)) {
		arrays.concat([
			compile(value, scope, free),
			[#Store(free)],
			compile(body, maps.insert(scope, name, free), free + 1),
		])
	}
	& (#IfZero(condition, zero, other)) {
		when_zero = compile(zero, scope, free)
		otherwise = compile(other, scope, free)
		arrays.concat([
			compile(condition, scope, free),
			[#JumpIfZero(arrays.length(otherwise) + 1)],
			otherwise,
			[#Jump(arrays.length(when_zero))],
			when_zero,
		])
	}
	& (#Print(value, rest)) {
		arrays.concat([compile(value, scope, free), [#Output()], compile(rest, scope, free)])
	}
}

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

// Runs until no instruction is left. The result is the value on top of the stack.
run = (code : Array(Instruction), m : #Machine) <- (console : #Console, fail : #Fail(#DivisionByZero)) -> Int {
	arrays.get(code, m.next)
	|> (#None()) { options.get(lists.head(m.stack)) }
	& (#Some(instruction)) { run(code, step(instruction, #Machine(..m, next = m.next + 1))) }
}

// Compiles and runs a program. 'catch' receives the failures of both steps, so the compiler checks that each of
// them is handled.
execute = (program : Expression) -> () {
	console = #Console(write = (value) { print("output " <> show(value)) })
	catch(() {
		code = compile(program, maps.empty(), 0)
		run(code, #Machine(next = 0, stack = #Nil(), slots = maps.empty())) <- (console)
	})
	|> (#Ok(value)) { print("result " <> show(value)) }
	& (#Error(#UnknownName(name))) { print("error: unknown name " <> name) }
	& (#Error(#DivisionByZero())) { print("error: division by zero") }
}

print_listing = (program : Expression) -> () {
	code = results.get(catch(() { compile(program, maps.empty(), 0) }))
	arrays.each_indexed(code, (address, instruction) {
		print(strings.pad_start(show(address), 2, " ") <> "  " <> show(instruction))
	})
}

// The sum of the numbers from 1 to n, unrolled into a deep tree.
sum_to = (n : Int) -> Expression {
	@if(n == 0, #Number(0), #Binary(#Add(), #Number(n), sum_to(n - 1)))
}

main = () {
	// let x = 6; let y = x * 7; print y; print (if y - 42 == 0 then 1 else 2); y / x
	program = #Let("x", #Number(6),
		#Let("y", #Binary(#Multiply(), #Name("x"), #Number(7)),
			#Print(#Name("y"),
				#Print(#IfZero(#Binary(#Subtract(), #Name("y"), #Number(42)), #Number(1), #Number(2)),
					#Binary(#Divide(), #Name("y"), #Name("x"))))))

	print_listing(program)
	execute(program)
	execute(#Binary(#Divide(), #Number(1), #Number(0)))
	execute(#Name("z"))
	execute(sum_to(2000))
}
