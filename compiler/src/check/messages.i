// SPDX-License-Identifier: GPL-3.0-or-later

// Diagnostics for calls, bindings and patterns. Report the name visible to the
// caller. Only qualify two types when their written names would be identical.

(
	(#Arguments, empty, fits, overlaps, replace, unite) = compiler/algebra,
	(#Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(atom, describe, expand, key, structure) = compiler/types,
	(destinations) = compiler/types/placements,
)

(
	require,
	argument,
	call,
	pattern,
	unreachable,
)

qualified = (t : #Node, file : Int) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> String {
	from = @if(t.binding == 0, file, binding(t.binding).target.token.at.file)
	@if(t.name == "" || from == file || strings.contains(t.name, "."), describe(t), {
		m = modules.module(from)
		alias = arrays.fold(modules.module(file).tree.imports, paths.name(m.path), (name, item) {
			@if(item.path == m.path, options.default_value(item.alias, name), name)
		})
		@if(alias == "", "", alias <> ".") <> describe(t)
	})
}

hint = (given : #Node, wanted : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> String {
	one = given.form == "keys" && given.binding == 0 && arrays.length(given.parts) == 1
	@if(one && part(given, 0).label == "" && part(given, 0).rest == "single" && expand(wanted).form != "keys", {
		" Parentheses make a set. Group expressions with '{ }'."
	}, "")
}

// require checks a value at the site where a particular type is required.
require = (site : #Node, actual : #Node, expected : #Node, rule : String) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	@if(fits(actual, expected), (), {
		fail(rule, site.token.at, "Expected " <> describe(expected) <> ", found " <> describe(actual) <> "." <> hint(actual, expected))
	})
}

name = (item : #Node) -> String { @if(item.label == "", item.parameter, item.label) }

needs = (site : #Node, label : String, given : #Node, wanted : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> () {
	@if(given.form == "arrow" && wanted.form == "arrow", {
		arrays.each(given.needs, (item) {
			required = expand(item)
			arrays.each(wanted.needs, (other) {
				offered = expand(other)
				@if(required.binding != 0 && required.binding == offered.binding && not(fits(structure(offered), structure(required))), {
					explanation = @if(atom(required, "#Fail") && arrays.length(required.arguments) == 1, {
						t = arrays.at(required.arguments, 0)
						why = @if(t.form == "choice", unite(part(t, 0), part(t, 1)), t)
						"#Fail[" <> describe(why) <> "], but it is called with " <> describe(offered)
							<> ". Handle the other failures in the function with 'catch'."
					}, describe(required) <> ", but it is called with " <> describe(offered) <> ".")
					fail("4.5", site.token.at, label <> " needs " <> explanation)
				}, ())
			})
		})
	}, ())
}

// argument reports the first incompatible argument for a known parameter.
argument = (file : Int, site : #Node, number : Int, formal : #Node, expected : #Node, given : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> Never {
	param = name(formal)
	label = @if(param == "", "Argument " <> show(number), "'" <> param <> "'")
	needs(site, label, expand(given), expand(expected))
	wanted = @if(expected.form == "arrow" && formal.form == "arrow", #Node(..expected, needs = formal.needs), expected)
	need = describe(wanted)
	actual = describe(given)
	(a, b) = @if(need == actual, (qualified(wanted, file), qualified(given, file)), (need, actual))
	suffix = @if(atom(wanted, "Never"), {
		" No value has type Never. If a type argument cannot be inferred, write it explicitly."
	}, hint(given, wanted))
	fail("4.5", site.token.at, label <> " must be " <> a <> ", but it is " <> b <> "." <> suffix)
}

call_hint = (file : Int, input : #Node, source : #Node, args : #Node, sub : #Arguments, mismatch : Int) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> String {
	dest = destinations(input, args)
	(extra, position, text) = arrays.fold(arrays.indexed(args.parts), (#False(), #False(), ""), (
		(extra : Bool, position : Bool, text : String),
		(i, given),
	) {
		x = part(source, i)
		n = arrays.at(dest, i)
		x.rest
		|> (_ ? x.rest != "single") { (extra, position, text) }
		 & (_ ? n < 0 && x.label == "") { (#True(), #True(), text) }
		 & (_ ? n < 0) { (#True(), position, " There is no parameter named '" <> x.label <> "'.") }
		 & (_) {
			@if(n == mismatch, {
				formal = part(input, n)
				wanted = replace(sub, formal)
				@if(fits(given, wanted), (), {
					t = @if(not(arrays.is_empty(formal.arguments)) && not(overlaps(formal, given)), formal, wanted)
					argument(file, x, i + 1, formal, t, given)
				})
			}, ())
			(extra, position, text)
		 }
	})
	missing = arrays.find_index(arrays.indexed(input.parts), ((i, p)) {
		p.rest == "single" && options.is_none(p.fallback) && not(arrays.contains(dest, i))
	})
	missing
	|> (#Some(i)) {
		p = part(input, i)
		label = name(p)
		label
		|> (_ ? position && p.label != "") { " The parameter '" <> label <> "' has a label, so write '" <> label <> " = ...'." }
		 & (_ ? text != "") { text }
		 & ("") { " Argument " <> show(i + 1) <> " is missing." }
		 & (_) { " '" <> label <> "' has no argument." }
	}
	 & (#None()) { @if(extra && text == "", " There are more arguments than parameters.", text) }
}

// call identifies a source argument only when a spread has not changed the number of keys.
call = (file : Int, site : #Node, fn : #Node, args : #Node, sub : #Arguments, mismatch : Int) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> Never {
	text = @if(site.form == "call" && arrays.length(part(site, 1).parts) == arrays.length(args.parts), {
		call_hint(file, part(fn, 0), part(site, 1), args, sub, mismatch)
	}, "")
	fail("4.5", site.token.at, "The argument is " <> describe(args) <> ", but the function is " <> describe(fn) <> "." <> text)
}

// pattern explains a misplaced or missing field of a constructor.
pattern = (pat : #Node, input : #Node, given : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Never {
	name = binding(pat.binding).target.name
	dest = destinations(input, given)
	labels = arrays.choose(given.parts, (item) { @if(item.label == "", #None(), #Some("'" <> item.label <> "'")) })
	arrays.each(pat.parts, (item) {
		@if(item.label != "" && options.is_none(key(given, -1, item.label)), {
			suffix = @if(arrays.is_empty(labels), "", " It has " <> strings.join(labels, ", ") <> ".")
			fail("4.8", item.token.at, "'" <> name <> "' has no member '" <> item.label <> "'." <> suffix)
		}, ())
	})
	arrays.each_indexed(given.parts, (i, item) {
		@if(arrays.at(dest, i) < 0 && item.label != "", {
			label = item.label
			message = @if(arrays.is_empty(pat.parts), {
				"The pattern leaves out '" <> label <> "' of '" <> name <> "'. Write '..' for the remaining members."
			}, "The member '" <> label <> "' of '" <> name <> "' has a label, so write '" <> label <> "' or '" <> label <> " = ...'.")
			fail("4.8", pat.token.at, message)
		}, ())
	})
	fail("4.8", pat.token.at, "These keys do not match '" <> name <> "'.")
}

// unreachable singles out an empty field when it rules out the entire constructor.
unreachable = (pat : #Node, test : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> Never {
	@if(pat.binding != 0 && binding(pat.binding).constructor != 0, {
		target = binding(pat.binding).target
		arrays.each(part(target, 0).parts, (item) {
			@if(item.rest == "single" && item.label != "" && options.is_none(item.fallback) && empty(item), {
				fail(
					"4.7",
					pat.token.at,
					"This branch is unreachable. '" <> target.name <> "' has no values because its '"
						<> item.label <> "' has the empty type " <> describe(item) <> ".",
				)
			}, ())
		})
	}, ())
	fail("4.7", pat.token.at, "This branch is unreachable. No remaining input matches " <> describe(test) <> ".")
}
