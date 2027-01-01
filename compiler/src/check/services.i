// SPDX-License-Identifier: GPL-3.0-or-later

// Service rows [4.6]. A parameter for the remaining needs of a callback excludes
// each service handled by that callback. Carry those exclusions to other occurrences
// of the parameter, reversing the direction at function inputs.

(
	(#Arguments, fits) = compiler/algebra,
	(#Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/parameters,
	(#Node, part) = compiler/syntax,
	(constructor, describe, expand, structure, unknown) = compiler/types,
	(#Context, #Typing, Infer, add, inner, none) = compiler/typing,
)

(
	accepts,
	exclusions,
	provide,
)

Path = List[(Int, Int)]

excluded = (input : #Node, name : String, sign : Int, path : Path) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Array[Int] {
	ref = input.form == "named" && input.binding != 0
	@if(ref && { not(parameters.need(input, name)) || lists.contains(path, (input.binding, sign)) }, arrays.of(), {
		t = @if(ref, structure(input), input)
		seen = @if(ref, #Cons((input.binding, sign), path), path)
		@if(t.form == "arrow", {
			@if(arrays.contains(t.parameters, name), arrays.of(), {
				direction = @if(sign == 0, 1, sign)
				spread = (item : #Node) { item.rest == "positions" && item.name == name }
				nested = arrays.flat_map(t.needs, (item) { @if(spread(item), arrays.of(), excluded(item, name, -direction, seen)) })
				direct = @if(direction > 0 && arrays.exists(t.needs, spread), {
					arrays.choose(t.needs, (service) { @if(service.binding != 0, #Some(service.binding), #None()) })
				}, arrays.of())
				arrays.concat(arrays.of(nested, direct, excluded(part(t, 0), name, -direction, seen), excluded(part(t, 1), name, direction, seen)))
			})
		}, {
			child = (item : #Node) { excluded(item, name, sign, seen) }
			arrays.append(arrays.flat_map(t.parts, child), arrays.flat_map(t.arguments, child))
		})
	})
}

absent = (c : #Context, name : String, service : Int) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Bool {
	lists.exists(c.inputs, (input) { arrays.contains(excluded(input, name, 0, #Nil()), service) })
}

// exclusions checks each inferred or explicit row against the exclusions on its parameter.
exclusions = (c : #Context, site : #Node, input : #Node, sub : #Arguments) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	arrays.each_indexed(sub.actual.get(), (i, given) {
		@if(given.form == "keys" && not(arrays.is_empty(given.parts)), {
			name = arrays.at(sub.parameters, i)
			arrays.each(excluded(input, name, 0, #Nil()), (service) {
				arrays.each(given.parts, (arg) {
					@if(arg.binding == service || { arg.rest == "positions" && not(absent(c, arg.name, service)) }, {
						fail("4.6", site.token.at, "'" <> name <> "' must exclude " <> binding(service).target.name <> ".")
					}, ())
				})
			})
		}, ())
	})
}

// accepts tests a requirement against a row, including an open tail.
accepts = (needs : Array[#Node], required : #Node) -> Bool {
	arrays.exists(needs, (item) { item.rest != "single" || item.binding == required.binding })
}

resolve = (c : #Context, x : #Node, values : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Array[#Node] {
	t = expand(values)
	@if(t.form == "keys" || { c.estimating && unknown(t) }, (), fail("4.14", x.token.at, "Expected a positional set of services."))
	arrays.fold(t.parts, arrays.of[#Node](), (before, field) {
		item = expand(field)
		@if(field.label != "" || field.rest != "single" || not({ c.estimating && unknown(item) } || constructor(item)), {
			fail("4.14", x.token.at, "Expected a fixed positional set of constructed services.")
		}, ())
		@if(item.binding != 0 && arrays.exists(before, (prev) { prev.binding == item.binding }), {
			fail("4.14", x.token.at, "Repeated service '" <> item.name <> "'.")
		}, ())
		arrays.append(before, arrays.of(item))
	})
}

// provide checks a fixed set of constructed services [4.14]. An alias denotes the
// same service. Only unmet needs pass to the enclosing context.
provide = (infer : Infer, c : #Context, x : #Node, expected : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Node {
	items = resolve(c, x, infer(c, part(x, 1), none))
	body = inner(c)
	t = infer(body, part(x, 0), expected)
	needs = body.needs.get()
	arrays.each(items, (given) {
		@if(given.binding != 0, {
			(found, open) = arrays.fold(needs, (#False(), #False()), ((found : Bool, open : Bool), wanted) {
				match = given.binding == wanted.binding
				@if(match && not(fits(structure(given), structure(wanted))), {
					fail("4.14", x.token.at, "The provided " <> describe(given) <> " does not satisfy " <> describe(wanted) <> ".")
				}, ())
				(found || match, open || { wanted.rest == "positions" && not(absent(c, wanted.name, given.binding)) })
			})
			@if(open && { not(found) || not(arrays.is_empty(given.arguments)) }, {
				fail("4.14", x.token.at, "The remaining needs may include another " <> given.name <> ".")
			}, ())
		}, ())
	})
	arrays.each(needs, (item) { @if(accepts(items, item), (), add(c, item)) })
	t
}
