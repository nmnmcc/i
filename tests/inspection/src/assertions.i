// SPDX-License-Identifier: GPL-3.0-or-later

// An expected type in cases.txt denotes a set of values. Check that
// each type is a subset of the other in the scope of the example.

(
	(fits) = compiler/algebra,
	compiler/driver/cache,
	compiler/driver/diagnostics,
	compiler/driver/toolchain,
	compiler/expansion,
	compiler/faults,
	(Evaluate) = compiler/invocations,
	(#Module) = compiler/modules,
	compiler/resolution,
	(describe) = compiler/types,
	(inferred, known) = compiler/typing,
	ilsp/symbols,
	ilsp/views,
)

(
	run,
)

check = (m : #Module, name : String, written : String, evaluate : Evaluate) -> Bool {
	actual = inferred(symbols.local(m, name))
	@if(known(actual), (), faults.fail_here("", "No type for " <> name <> "."))
	expected = resolution.annotation(m, written, evaluate)
	@if(fits(actual, expected) && fits(expected, actual), #True(), {
		console.print_error(name <> " has type " <> describe(actual) <> ". Expected " <> written <> ".")
		#False()
	})
}

// run compares each name in the entry module with its expected type.
run = (path : String, pairs : Array[String]) -> Int {
	tc = toolchain.find()
	v = views.open(tc, path)
	views.run(v, () {
		@if(arrays.is_empty(v.errors), {
			m = options.or_panic(modules.main())
			scopes.run(() {
				evaluate = expansion.evaluator(tc, #None()) <- (cache.create(tc))
				(results, errors) = faults.run(() {
					arrays.init(arrays.length(pairs) / 2, (i) {
						faults.attempt(() { check(m, arrays.at(pairs, 2 * i), arrays.at(pairs, 2 * i + 1), evaluate) }, () { #False() })
					})
				})
				arrays.each(errors, (error) { console.print_error(error.message) })
				@if(arrays.is_empty(errors) && arrays.all(results, (ok) { ok }), 0, 1)
			})
		}, {
			diagnostics.report(path, v.errors)
			1
		})
	})
}
