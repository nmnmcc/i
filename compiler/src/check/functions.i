// SPDX-License-Identifier: GPL-3.0-or-later

// Check function inputs, guards, outputs and needs [4.5, 4.7, 4.9]. Branches
// share the expected result, but each branch has its own remaining input.

(
	(empty, fits, overlaps, unite) = compiler/algebra,
	(#Bindings, binding) = compiler/bindings,
	compiler/check/calls,
	(require, unreachable) = compiler/check/messages,
	compiler/check/patterns,
	compiler/check/services,
	compiler/check/specialize,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/parameters,
	(#Node, part) = compiler/syntax,
	(cell) = compiler/tables,
	(arrow, atom, combine, constructor, describe, expand, key, keys, named, unknown) = compiler/types,
	(without) = compiler/types/normalize,
	(#Context, #Typing, Infer, add, foundation, inner, known, none, position_names, save, unused) = compiler/typing,
)

(
	check,
	result,
)

contains_unknown = (t : #Node) -> Bool {
	not(known(t)) || atom(t, "?") || arrays.exists(t.parts, contains_unknown)
}

// result unites the output types and collects the needs of an overload.
result = (fn : #Node, c : #Context) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	@if(fn.form == "arrow", {
		arrays.each(fn.needs, (item) { add(c, item) })
		part(fn, 1)
	}, unite(result(part(fn, 0), c), result(part(fn, 1), c)))
}

signatures = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Array[#Node] {
	t = expand(type)
	t.form
	|> ("both") {
		a = signatures(part(t, 0))
		b = signatures(part(t, 1))
		@if(arrays.is_empty(a) || arrays.is_empty(b), arrays.of(), arrays.append(a, b))
	}
	 & ("arrow") { arrays.of(t) }
	 & (_) { arrays.of() }
}

missing = (x : #Node, t : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Never { fail("4.7", x.token.at, "No branch handles " <> describe(t) <> ".") }

// Every promised input must be covered. Every source branch must be reached by
// at least one such input. Keep the checked copies in execution order.
overload = (infer : Infer, c : #Context, x : #Node, types : Array[#Node]) <- (_ : #Bindings, _ : #Modules, pass : #Typing, _ : #Fail[#Fault]) -> () {
	@if(c.estimating || pass.branches.has(x.id), (), {
		reached = cell(sets.empty[Int]())
		lowered = arrays.flat_map(arrays.indexed(types), ((i, t)) {
			input = part(t, 0)
			(rest, before) = arrays.fold(x.parts, (input, #Nil()), ((remaining : #Node, prior : List[#Node]), branch) {
				pat = part(branch, 0)
				test = patterns.matches(pat, input)
				@if(not(overlaps(remaining, test)), (remaining, prior), {
					reached.put(sets.add(reached.get(), branch.id))
					copy = specialize.copy(branch)
					next = @if(options.is_none(pat.guard), without(remaining, test), remaining)
					(next, #Cons(copy, prior))
				})
			})
			@if(empty(rest), (), missing(x, rest))
			items = lists.to_array(lists.reverse(before))
			@if(arrays.is_empty(items), (), {
				one = #Node(..x, parts = items)
				actual = check(infer, c, one, t, #False())
				require(x, actual, t, "4.12")
				@if(i + 1 < arrays.length(types), {
					arrays.each(items, (item) {
						pat = part(item, 0)
						accepted = patterns.matches(pat, input)
						distinct = arrays.exists(arrays.skip(types, i + 1), (later) {
							other = part(later, 0)
							overlaps(accepted, other) && not(fits(other, input))
						})
						@if(distinct, {
							_ = save(pat, input)
							()
						}, ())
					})
				}, ())
			})
			items
		})
		arrays.each(x.parts, (branch) {
			@if(sets.contains(reached.get(), branch.id), (), {
				fail("4.7", part(branch, 0).token.at, "No input of the written type reaches this branch.")
			})
		})
		pass.branches.put(x.id, lowered)
	})
}

#Expected = (written = #Node, input = #Node, result = #Node)
#Remaining = (one = #Node, rows = #Node)

start = (x : #Node, input : #Node) -> #Remaining {
	one = known(input) && arrays.length(input.parts) == 1 && part(input, 0).rest == "single"
	first = @if(one, part(input, 0), none)
	remaining = @if(unknown(first) && arrays.length(x.parts) == 1, none, first)
	rows = @if(not(one) && arrays.all(input.parts, (item) { item.rest == "single" && options.is_none(item.fallback) }), input, none)
	#Remaining(one = remaining, rows = rows)
}

available = (rest : #Remaining, input : #Node) -> #Node {
	@if(known(rest.one) && not(atom(rest.one, "Never")), keys(arrays.of(rest.one)), @if(known(rest.rows), rest.rows, input))
}

// For several parameters, remove a whole product. Subtracting the components
// independently would lose the relation between the keys.
narrow = (c : #Context, pat : #Node, input : #Node, rest : #Remaining) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Remaining {
	remove = (site : #Node, t : #Node) -> #Node {
		test = patterns.matches(site, t)
		@if(site.id != pat.id && atom(t, "Any"), {
			options.each(site.annotation, (annotation) {
				@if(annotation.form == "arrow", fail("4.8", site.token.at, "Cannot test a function signature at run time."), ())
				@if(unknown(annotation), fail("4.8", site.token.at, "Cannot test a type parameter at run time."), ())
			})
		}, ())
		@if(not(c.estimating) && not(overlaps(t, test)) && not(empty(input)), unreachable(site, test), ())
		@if(options.is_none(pat.guard), without(t, test), t)
	}
	rest
	|> (_ ? known(rest.rows)) { #Remaining(..rest, rows = remove(pat, rest.rows)) }
	 & (_ ? known(rest.one) && arrays.length(pat.parts) == 1) { #Remaining(..rest, one = remove(part(pat, 0), rest.one)) }
	 & (_) { rest }
}

services_of = (c : #Context, branch : #Node, signature : Bool) <- (_ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	arrays.each(branch.needs, (service) {
		t = expand(options.or_panic(service.annotation))
		_ = save(service, t)
		@if(not(constructor(t)), fail("4.6", service.token.at, "A service must have a constructed type."), ())
		add(c, t)
		@if(signature, (), unused(service))
	})
}

positions = (input : #Node, pat : #Node, args : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	arrays.each_indexed(input.parts, (i, item) {
		actual = key(args, i, item.label)
		missing = actual |> (#Some(p)) { p.parameter != item.parameter } & (#None()) { #True() }
		@if(item.parameter != "" && missing, {
			fail("4.16", pat.token.at, "The function has no position named '" <> item.parameter <> "'.")
		}, ())
		options.each(actual, (p) {
			@if(options.is_some(item.fallback) && options.is_none(p.fallback), {
				fail("4.16", pat.token.at, "A required parameter cannot be optional in its type.")
			}, ())
		})
	})
}

body = (infer : Infer, c : #Context, x : #Node, branch : #Node, args : #Node, expected : #Expected, want : #Node, implicit : Bool) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	pat = part(branch, 0)
	checked = known(expected.result) && not(atom(expected.result, "?"))
	@if(checked && x.binding != 0, positions(expected.input, pat, args), ())
	@if(implicit && x.binding != 0 && contains_unknown(args), {
		fail("4.9", pat.token.at, "Cannot determine the parameter types of '" <> binding(x.binding).target.name <> "'.")
	}, ())
	options.each(pat.guard, (guard) {
		bool = foundation("Bool")
		require(guard, infer(c, guard, bool), bool, "4.7")
	})
	value = part(branch, 1)
	actual = infer(c, value, want)
	result = @if(known(want) && not(atom(want, "?")), {
		require(value, actual, want, "4.12")
		want
	}, actual)
	unused(pat)
	@if(checked, {
		arrays.each(c.needs.get(), (item) {
			@if(services.accepts(expected.written.needs, item), (), {
				fail("4.12", branch.token.at, "The function type omits the need for " <> describe(item) <> ".")
			})
		})
	}, ())
	result
}

join = (c : #Context, x : #Node, pat : #Node, before : #Node, args : #Node, out : #Node, inferred : Bool) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	output = @if(known(before) && inferred, {
		earlier = calls.branches(c, before, args)
		@if(
			before.form == "arrow" && overlaps(part(before, 0), args) && not(patterns.testable(part(before, 0)))
				&& not(patterns.distinguishes(args, part(before, 0))),
			{
				fail("4.8", pat.token.at, "Cannot distinguish these function inputs at run time.")
			},
			(),
		)
		@if(known(earlier), unite(earlier, out), out)
	}, out)
	merge = before.form == "arrow" && fits(part(before, 0), args) && not(contains_unknown(args))
	value = @if(merge, {
		t = unite(part(before, 1), out)
		arrays.each(before.needs, (service) { add(c, service) })
		t
	}, output)
	fn = #Node(..arrow(args, value, c.needs.get()), parameters = x.parameters)
	@if(not(known(before)) || merge, fn, combine("both", before, fn))
}

adjust = (x : #Node, fn : #Node, input : #Node) -> #Node {
	@if(arrays.length(x.parts) == 1 && fn.form == "arrow" && arrays.length(input.parts) == arrays.length(part(fn, 0).parts), {
		pat = part(part(x, 0), 0)
		items = arrays.map_indexed(input.parts, (i, item) {
			given = part(part(fn, 0), i)
			written = arrays.get(pat.parts, i) |> (#Some(p)) { options.is_some(p.annotation) } & (#None()) { #False() }
			@if(not(unknown(given) || atom(given, "Never")) && { written || unknown(item) }, given, item)
		})
		#Node(..input, parts = items)
	}, input)
}

complete = (c : #Context, x : #Node, fn : #Node, expected : #Node, rest : #Remaining) <- (_ : #Bindings, pass : #Typing, _ : #Fail[#Fault]) -> #Node {
	input = adjust(x, fn, expected)
	@if(known(rest.rows) && not(empty(rest.rows)), missing(x, rest.rows), ())
	t = rest.one
	@if(known(t) && not(atom(t, "Never") || unknown(t) || empty(t)), {
		pat = part(part(x, 0), 0)
		single = arrays.length(x.parts) == 1 && x.binding == 0 && arrays.length(pat.parts) == 1
		@if(single && options.is_some(part(pat, 0).annotation) && not(overlaps(part(input, 0), t)), {
			fail("4.5", x.token.at, "The parameter cannot take " <> describe(t) <> ".")
		}, missing(x, t))
	}, ())
	// Falling through every preceding branch can leave only the last pattern.
	// Keep the proof so that generated code can omit a recursive test.
	last = part(options.or_panic(arrays.last(x.parts)), 0)
	certain = not(c.estimating) && options.is_none(last.guard) && { known(rest.rows) || { known(t) && not(unknown(t)) } }
	@if(certain, pass.exhaustive.put(last.id, ()), pass.exhaustive.remove(last.id))
	all = inner(c)
	out = result(fn, all)
	#Node(..arrow(input, out, all.needs.get()), parameters = x.parameters)
}

// check infers the signature alone for a forward reference. The full check
// verifies the body of every reachable branch against the written type.
check = (infer : Infer, c : #Context, x : #Node, expected : #Node, signature : Bool) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	written = @if(arrays.is_empty(x.parameters), expand(expected), none)
	types = @if(written.form == "both", signatures(written), arrays.of())
	@if(not(arrays.is_empty(types)), {
		@if(not(signature), overload(infer, c, x, types), ())
		expected
	}, {
		names = position_names(x)
		input = @if(written.form == "arrow", part(written, 0), none)
		result = @if(known(input), part(written, 1), none)
		promise = #Expected(written = written, input = input, result = result)
		(fn, remaining) = arrays.fold(x.parts, (none, start(x, input)), ((before : #Node, rest : #Remaining), branch) {
			pat = part(branch, 0)
			local = inner(c)
			services_of(local, branch, signature)
			args = patterns.check(infer, local, pat, available(rest, input), names, signature)
			scope = #Context(..local, inputs = #Cons(args, local.inputs))
			rows = @if(not(signature) && known(rest.rows), narrow(c, pat, input, rest), rest)
			parameters.kinds(args, x.parameters, branch.token.at)
			next = @if(not(signature) && known(rest.one), narrow(c, pat, input, rows), rows)
			want = options.default_value(branch.annotation, result)
			out = @if(signature, @if(known(want), want, named("Never")), {
				body(infer, scope, x, branch, args, promise, want, not(known(expected)))
			})
			@if(options.is_some(pat.guard) && not(signature) && arrays.length(x.parts) == 1 && not(known(input)), {
				fail("4.7", pat.token.at, "The guard can leave an input unhandled.")
			}, ())
			(join(scope, x, pat, before, args, out, not(known(input) || signature)), next)
		})
		@if(known(input) && not(signature), complete(c, x, fn, input, remaining), #Node(..fn, parameters = x.parameters))
	})
}
