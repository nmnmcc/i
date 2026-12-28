// SPDX-License-Identifier: GPL-3.0-or-later

// A small Scheme interpreter. It runs each program of the directory 'programs' and prints the value of each form that
// has one.

(
	lisp/evaluator,
	lisp/machines,
	lisp/printer,
	(#Program) = lisp/programs,
	lisp/reader,
	(#Void, ReadError, SchemeError, Value) = lisp/values,
)

main = () {
	arrays.each(programs.sources, interpret)
}

// interpret runs one program on a new machine.
interpret = (#Program(name, source)) {
	print("== " <> name)
	machines.live(() {
		evaluator.install()
		catch(() { reader.read(source) })
		|> (#Ok(forms)) { lists.each(forms, run_form) }
		 & (#Error(error : ReadError)) { report(error) }
	})
}

// run_form runs one top-level form, so that an error ends only the form.
run_form = (form : Value) {
	catch(() { evaluator.run(form) })
	|> (#Ok(#Void())) { () }
	 & (#Ok(value)) { print("=> " <> printer.write(value)) }
	 & (#Error(error : SchemeError)) { report(error) }
}

report = (error : SchemeError) { print("error: " <> printer.describe(error)) }
