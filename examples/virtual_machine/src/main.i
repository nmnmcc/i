// SPDX-License-Identifier: GPL-3.0-or-later

// Compiles and executes a few programs.

(
	virtual_machine/compiler,
	(
		#Add,
		#Binary,
		#Divide,
		#IfZero,
		#Let,
		#Multiply,
		#Name,
		#Number,
		#Print,
		#Subtract,
		Expression,
	) = virtual_machine/language,
	virtual_machine/machine,
)

// execute compiles and runs a program, and prints its result or what is wrong. 'catch' receives the failures of both
// steps, so the compiler checks that each of them is handled.
execute = (program : Expression) -> () {
	catch(() { machine.run(compiler.compile(program)) })
	|> (#Ok(value)) { print("result " <> show(value)) }
	 & (#Error(compiler.#UnknownName(name))) { print("error: unknown name " <> name) }
	 & (#Error(machine.#DivisionByZero())) { print("error: division by zero") }
}

print_listing = (program : Expression) -> () {
	code = or_panic(() { compiler.compile(program) })

	arrays.each_indexed(code, (address, instruction) {
		print(strings.pad_start(show(address), 2, " ") <> "  " <> show(instruction))
	})
}

// sum_to returns the sum of the numbers from 1 to 'n' as a tree, which is as deep as 'n'.
sum_to = (n : Int) -> Expression {
	@if(n == 0, #Number(0), #Binary(operator = #Add(), first = #Number(n), second = sum_to(n - 1)))
}

main = () {
	// let x = 6; let y = x * 7; print y; print (if y - 42 == 0 then 1 else 2); y / x
	program = #Let(
		name  = "x",
		value = #Number(6),
		body = #Let(
			name  = "y",
			value = #Binary(operator = #Multiply(), first = #Name("x"), second = #Number(7)),
			body = #Print(
				value = #Name("y"),
				rest = #Print(
					value = #IfZero(
						condition = #Binary(operator = #Subtract(), first = #Name("y"), second = #Number(42)),
						zero      = #Number(1),
						other     = #Number(2),
					),
					rest = #Binary(operator = #Divide(), first = #Name("y"), second = #Name("x")),
				),
			),
		),
	)

	print_listing(program)
	execute(program)
	execute(#Binary(operator = #Divide(), first = #Number(1), second = #Number(0)))
	execute(#Name("z"))

	execute(sum_to(2000))
}
