// SPDX-License-Identifier: GPL-3.0-or-later

// A small Scheme interpreter. It runs each program in 'programs' and prints the value of each form that has one.

(
	lisp/evaluator,
	lisp/machine,
	lisp/printer,
	lisp/programs,
	lisp/reader,
	(#Void, Error, Value) = lisp/values,
)

main = () {
	arrays.each(programs.all, ((title, lines)) { interpret(title, strings.join(lines, "\n")) })
}

// Runs one program on a new machine.
interpret = (title : String, source : String) {
	print("== " <> title)
	_ = states.run(machine.empty, () {
		evaluator.install()
		catch(() { reader.read(source) })
		|> (#Ok(forms)) { lists.each(forms, run_form) }
		 & (#Error(error)) { report(error) }
	})
	()
}

// An error ends one top-level form, not the program.
run_form = (form : Value) {
	catch(() { evaluator.top_level(form) })
	|> (#Ok(#Void())) { () }
	 & (#Ok(value)) { print("=> " <> printer.write(value)) }
	 & (#Error(error)) { report(error) }
}

report = (error : Error) { print("error: " <> printer.describe(error)) }
