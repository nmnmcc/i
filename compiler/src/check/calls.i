// SPDX-License-Identifier: GPL-3.0-or-later

// Apply a known function type to inferred argument types [4.5]. A union must be
// callable in every case. For an overload, the branches together cover the input.

(
	(#Arguments, domain, fits, instantiate, overlaps, place, replace, solve, unite) = compiler/algebra,
	(#Bindings) = compiler/bindings,
	compiler/check/messages,
	compiler/check/services,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/parameters,
	(#Node, part) = compiler/syntax,
	(atom, describe, expand, field, named) = compiler/types,
	(without) = compiler/types/normalize,
	(accepted) = compiler/types/placements,
	(#Context, add, known, none) = compiler/typing,
)

(
	branches,
	apply,
)

// branches collects the results and needs of the applicable overloads.
branches = (c : #Context, type : #Node, args : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	fn = expand(type)
	fn.form
	|> ("both") { unite(branches(c, part(fn, 0), args), branches(c, part(fn, 1), args)) }
	 & ("arrow" ? overlaps(args, part(fn, 0))) {
		arrays.each(fn.needs, (service) { add(c, service) })
		part(fn, 1)
	 }
	 & (_) { none }
}

needs = (c : #Context, fn : #Node, sub : #Arguments, given : Array[#Node]) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	(direct, rows) = arrays.partition(fn.needs, (service) { service.rest == "single" })
	arrays.each(arrays.append(direct, rows), (service) { add(c, replace(sub, service)) })
	arrays.each(arrays.zip(part(fn, 0).parts, given), ((param, arg)) {
		@if(param.form == "arrow" && arg.form == "arrow", {
			delayed = arrays.exists(param.needs, (item) { item.rest == "positions" && parameters.need(part(fn, 1), item.name) })
			@if(delayed, (), {
				arrays.each(arg.needs, (item) {
					provided = arrays.exists(param.needs, (have) { have.binding == item.binding })
					@if(provided, (), add(c, item))
				})
			})
		}, ())
	})
}

specialize = (arg : #Node, wanted : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	@if(arg.form == "arrow" && wanted.form == "arrow" && not(arrays.is_empty(arg.parameters)), {
		options.default_value(instantiate(arg, part(wanted, 0)), arg)
	}, arg)
}

single = (c : #Context, site : #Node, fn : #Node, args : #Node, explicit : Array[#Node], required : Bool) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> #Node {
	count = arrays.length(explicit)
	expected = arrays.length(fn.parameters)
	@if(count != 0 && count != expected && not(count + 1 == expected && arrays.last(fn.parameters) == #Some("N")), {
		fail("4.10", site.token.at, "Expected " <> show(expected) <> " type arguments, found " <> show(count) <> ".")
	}, ())
	input = part(fn, 0)
	placed = place(input, args)
	sub = solve(fn.parameters, explicit, input.parts, placed.items)
	@if(placed.ok && required, services.exclusions(c, site, input, sub), ())
	(values, ok, mismatch) = arrays.fold(arrays.indexed(input.parts), (placed.items, placed.ok, -1), (
		(before : Array[#Node], ok : Bool, mismatch : Int),
		(i, param),
	) {
		actual = arrays.at(before, i)
		@if(not(known(actual)) || param.rest == "others", (before, ok, mismatch), {
			wanted = replace(sub, param)
			arg = specialize(actual, wanted)
			matches = fits(arg, wanted) || { not(required) && overlaps(arg, wanted) }
			(arrays.set(before, i, arg), ok && matches, @if(ok && not(matches), i, mismatch))
		})
	})
	@if(ok, {
		needs(c, fn, sub, values)
		field(replace(sub, part(fn, 1)))
	}, @if(required, messages.call(c.file, site, fn, args, sub, mismatch), none))
}

variable = (args : #Node) -> Bool {
	arrays.all(args.parts, (item) { item.label == "" && item.rest != "labels" })
		&& arrays.exists(args.parts, (item) { item.rest == "positions" })
}

alternatives = (c : #Context, site : #Node, fn : #Node, args : #Node, explicit : Array[#Node], required : Bool) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> #Node {
	overload = fn.form == "both" && arrays.is_empty(explicit) && arrays.is_empty(fn.parameters)
	@if(overload && required, {
		options.each(accepted(fn, args), (offered) {
			@if(fits(args, offered), (), {
				fail("4.5", site.token.at, "No branch of " <> describe(fn) <> " handles " <> describe(without(args, offered)) <> ".")
			})
		})
	}, ())
	@if(overload && variable(args) && fits(args, domain(fn)), branches(c, fn, args), {
		each = fn.form == "choice" && required
		left = apply(c, site, part(fn, 0), args, explicit, each)
		right = apply(c, site, part(fn, 1), args, explicit, each)
		@if(required && not(known(left) || known(right)), {
			fail("4.5", site.token.at, "No matching branch of " <> describe(fn) <> " for " <> describe(args) <> ".")
		}, unite(left, right))
	})
}

// apply checks the argument of a call. A hole from an optional check means
// that this branch cannot take that argument.
apply = (c : #Context, site : #Node, type : #Node, args : #Node, explicit : Array[#Node], required : Bool) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> #Node {
	@if(args.form == "choice", {
		a = apply(c, site, type, part(args, 0), explicit, required)
		b = apply(c, site, type, part(args, 1), explicit, required)
		unite(a, b)
	}, {
		fn = expand(type)
		fn.form
		|> (_ ? not(known(fn)) || atom(fn, "?")) { named("?") }
		 & (_ ? atom(fn, "Never")) { fn }
		 & (_ : "choice" | "both") { alternatives(c, site, fn, args, explicit, required) }
		 & ("arrow") { single(c, site, fn, args, explicit, required) }
		 & (_) { @if(required, fail("4.5", site.token.at, describe(fn) <> " is not a function."), none) }
	})
}
