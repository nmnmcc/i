// SPDX-License-Identifier: GPL-3.0-or-later

// Run the finite models in tests/relations.py through the compiler written in i.
// Each group starts with a module of mutually visible type definitions.

(
	compiler/algebra,
	(#Bindings) = compiler/bindings,
	(#Fault) = compiler/faults,
	(Evaluate) = compiler/invocations,
	compiler/modules,
	compiler/packages,
	compiler/resolution,
	(#Node) = compiler/syntax,
	(combine, describe, named) = compiler/types,
	compiler/types/normalize,
	std/system/commands,
)

(
	run,
)

unexpected : Evaluate = ((_, t, _)) { panic("Unexpected call to " <> t.name) }

same = (a : #Node, b : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	@if(algebra.subset(a, b) && algebra.subset(b, a), (), {
		panic("Different values in " <> describe(a) <> " and " <> describe(b))
	})
}

question = (m : modules.#Module, line : String) {
	fields = strings.split(line, "\t")
	code = arrays.at(fields, 0)
	a = resolution.annotation(m, arrays.at(fields, 1), unexpected)
	b = resolution.annotation(m, arrays.at(fields, 2), unexpected)
	data = named("Data")
	ask = [N](i : Int, test : () <- (..N) -> Bool) {
		expected = strings.at(code, i)
		@if(expected == "." || test() == { expected == "1" }, (), panic("Wrong answer at " <> show(i) <> " in " <> line))
	}
	ask(0, () { algebra.empty(a) })
	ask(1, () { algebra.fits(a, b) })
	ask(2, () { algebra.overlaps(a, b) })
	ask(3, () { algebra.fits(a, data) })
	ask(4, () { algebra.overlaps(a, data) })
	ask(5, () { algebra.fits(a, combine("choice", data, b)) })
	@if(strings.ends_with(code, "+"), {
		same(combine("choice", a, b), algebra.unite(a, b))
		same(combine("both", a, b), normalize.intersect(a, b))
		same(combine("except", a, b), normalize.without(a, b))
		same(combine("both", a, data), normalize.intersect(a, data))
		same(combine("except", a, data), normalize.without(a, data))
	}, ())
}

group = (source : String) {
	lines = strings.lines(source)
	input = arrays.of[(String, files.Contents)](
		("compiler/foundation.i", ""),
		("pkgs/std/src/host.i", ""),
		("pkgs/std/src/prelude.i", ""),
		("types.i", arrays.at(lines, 0)),
	)
	command = (_ : commands.#Command, _ : String) -> commands.#Finished { panic("A file needs no external commands.") }
	_ = files.memory(input, () {
		layout = commands.fixed(command, () { packages.open("types.i", "pkgs") })
		modules.run(layout, () {
			(_, errors) = faults.run(() {
				modules.load("types.i", #False())
				check = () <- (_ : #Bindings) {
					resolution.resolve(unexpected)
					m = options.or_panic(modules.main())
					arrays.each(arrays.skip(lines, 1), (line) { @if(line == "", (), question(m, line)) })
				}
				check() <- (bindings.create())
			})
			@if(arrays.is_empty(errors), (), panic(show(errors)))
		})
	})
	()
}

// run reads the same questions as the C implementation.
run = () <- (console : #Console) {
	input = strings.skip(console.read_all(), 1)
	arrays.each(strings.split(input, "\n@"), (text) {
		catch(() { group(text) })
		|> (#Ok(_)) { () }
		 & (#Error(error)) { panic(show(error)) }
	})
}
