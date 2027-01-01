// SPDX-License-Identifier: GPL-3.0-or-later

// Infer data arguments before callbacks [4.10]. A callback can in turn determine
// the input of a later callback. The program still evaluates arguments in source order.

(
	(#Arguments, fits, overlaps, receive, replace, variance) = compiler/algebra,
	(#Bindings) = compiler/bindings,
	compiler/check/messages,
	compiler/check/records,
	compiler/check/specialize,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(arrow, atom, base, field, key, keys, named) = compiler/types,
	(destinations) = compiler/types/placements,
	(#Context, #Typing, Infer, inner, known, none) = compiler/typing,
)

(
	check,
)

// A field that holds an initial literal can later hold another value of its base type.
// A union of literals, such as "red" | "green", retains that restriction.
state_input = (t : #Node) -> #Node {
	t.form
	|> ("literal") { field(base(t), t.label, t.rest) }
	 & ("except") { field(part(t, 0), t.label, t.rest) }
	 & ("keys") { #Node(..t, parts = arrays.map(t.parts, state_input)) }
	 & (_) { t }
}

specified = (pat : #Node) -> Bool {
	@if(pat.form == "keys", arrays.all(pat.parts, (item) { item.rest == "others" || specified(item) }), {
		options.is_some(pat.annotation) || pat.form == "literal"
	})
}

// A trial uses fresh binding sites. If it fails, inference can still try a wider state.
trial = (infer : Infer, c : #Context, item : #Node, input : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing) -> #Node {
	next = #Context(..inner(c), estimating = #True())
	catch(() { infer(next, specialize.copy(item), arrow(input, named("?"))) })
	|> (#Ok(t)) { t }
	 & (#Error(_)) { none }
}

step = (infer : Infer, c : #Context, item : #Node, param : #Node, sub : #Arguments, explicit : Array[#Node]) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	state = arrays.map_indexed(sub.parameters, (i, name) {
		written = arrays.get(explicit, i) |> (#Some(t)) { known(t) } & (#None()) { #False() }
		known(arrays.at(sub.actual.get(), i)) && not(written) && variance(param, name) == 3
	})
	start = replace(sub, part(param, 0))
	@if(not(arrays.contains(state, #True())), start, {
		half = arrays.length(sub.parameters) + 2
		again = (round : Int, input : #Node) -> #Node {
			@if(round >= 2 * half, fail("4.11", item.token.at, "The state keeps growing. Write the parameter type."), ())
			result = trial(infer, c, item, input)
			@if(known(result), receive(sub, part(param, 1), part(result, 1)), ())
			@if(not(known(result)) || round >= half, {
				sub.actual.put(arrays.map_indexed(sub.actual.get(), (i, t) { @if(arrays.at(state, i), state_input(t), t) }))
			}, ())
			next = replace(sub, part(param, 0))
			@if(fits(next, input), next, again(round + 1, next))
		}
		again(0, start)
	})
}

undetermined = (c : #Context, input : #Node, source : #Node, args : #Node, pat : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> Never {
	dest = destinations(input, args)
	arrays.each_indexed(args.parts, (j, given) {
		n = arrays.at(dest, j)
		@if(n >= 0 && not(atom(given, "?")), {
			formal = part(input, n)
			@if(overlaps(formal, given), (), messages.argument(c.file, part(source, j), j + 1, formal, formal, given))
		}, ())
	})
	fail("4.9", pat.token.at, "Cannot determine the type of '" <> pat.name <> "'.")
}

written = (c : #Context, input : #Node, source : #Node, args : #Node, item : #Node, param : #Node, sub : #Arguments) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> Bool {
	arrays.length(item.parts) == 1 && {
		patterns = part(part(item, 0), 0)
		arrays.each_indexed(patterns.parts, (i, pat) {
			@if(pat.form == "var" && options.is_none(pat.annotation) && not(strings.starts_with(pat.name, "_")) && param.form == "arrow", {
				options.each(key(part(param, 0), i, pat.label), (t) {
					@if(t.form == "named" && t.binding == 0, {
						options.each(arrays.find_index(sub.parameters, (name) { name == t.name }), (index) {
							@if(known(arrays.at(sub.actual.get(), index)), (), undetermined(c, input, source, args, pat))
						})
					}, ())
				})
			}, ())
		})
		not(arrays.is_empty(patterns.parts)) && arrays.all(patterns.parts, specified)
	}
}

parameter = (input : #Node, pos : Int, label : String) <- (_ : #Bindings, _ : #Fail[#Fault]) -> #Node {
	key(input, pos, label)
	|> (#Some(p)) { p }
	 & (#None()) {
		rest = @if(label == "", "positions", "labels")
		arrays.fold(input.parts, none, (before, p) { @if(p.rest == rest || { label != "" && label == p.parameter }, p, before) })
	 }
}

// check infers the actual row of a call, using the function's input as a hint.
check = (infer : Infer, c : #Context, fn : #Node, source : #Node, explicit : Array[#Node]) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	input = @if(fn.form == "arrow", part(fn, 0), none)
	spread = arrays.exists(source.parts, (item) { item.rest != "single" })
	@if(not(known(input)) || arrays.is_empty(fn.parameters) || spread, records.infer_set(infer, c, source, input), {
		sub = algebra.arguments(fn.parameters)
		sub.actual.put(arrays.map_indexed(sub.actual.get(), (i, t) { options.default_value(arrays.get(explicit, i), t) }))
		start = arrays.map(source.parts, (item) { field(named("?"), item.label) })
		round = (callbacks : Bool, before : Array[#Node]) -> Array[#Node] {
			(result, _) = arrays.fold(arrays.indexed(source.parts), (before, 0), ((items : Array[#Node], pos : Int), (i, item)) {
				next = @if(item.label == "", pos + 1, pos)
				@if({ item.form == "function" } != callbacks, (items, next), {
					param = parameter(input, pos, item.label)
					@if(callbacks && param.form == "arrow", {
						sub.actual.put(arrays.map_indexed(sub.actual.get(), (k, t) {
							uses = variance(part(param, 0), arrays.at(sub.parameters, k))
							@if(not(known(t)) && uses == 0, named("Never"), t)
						}))
					}, ())
					expected = replace(sub, param)
					wanted = @if(expected.form == "arrow" && callbacks, {
						@if(written(c, input, source, keys(items), item, param, sub), none, {
							value = @if(param.form == "arrow", step(infer, c, item, param, sub, explicit), part(expected, 0))
							arrow(value, named("?"))
						})
					}, expected)
					t = infer(c, item, wanted)
					@if(known(param), receive(sub, param, t), ())
					(arrays.set(items, i, field(t, item.label)), next)
				})
			})
			result
		}
		keys(round(#True(), round(#False(), start)))
	})
}
