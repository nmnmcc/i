// SPDX-License-Identifier: GPL-3.0-or-later

// Compiles and executes a few programs.

(
	(#Number, #Name, #Binary, #Let, #IfZero, #Print, Expression,
		#Add, #Subtract, #Multiply, #Divide) = virtual_machine/language,
	(#Console, #DivisionByZero, run) = virtual_machine/machine,
	(#UnknownName, compile) = virtual_machine/compiler,
)

// Compiles and runs a program. 'catch' receives the failures of both steps, so the compiler checks that each of
// them is handled.
execute = (program : Expression) -> () {
	console = #Console(write = (value) { print("output " <> show(value)) })
	catch(() { run(compile(program)) <- (console) })
	|> (#Ok(value)) { print("result " <> show(value)) }
	& (#Error(#UnknownName(name))) { print("error: unknown name " <> name) }
	& (#Error(#DivisionByZero())) { print("error: division by zero") }
}

print_listing = (program : Expression) -> () {
	code = results.get(catch(() { compile(program) }))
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
