// SPDX-License-Identifier: GPL-3.0-or-later

// Assemble a complete C11 translation unit and the list of external
// declarations to check against the adjacent C sources.

(
	(#Bindings, binding, globals) = compiler/bindings,
	compiler/checking,
	(#Coverage) = compiler/coverage,
	compiler/emit/closures,
	(#Do, #Function, #Results, Code, give, write) = compiler/emit/code,
	compiler/emit/entries,
	(expression, hit, statement) = compiler/emit/expressions,
	(label, location) = compiler/emit/literals,
	compiler/emit/records,
	compiler/emit/shapes,
	(#Frame, #Generator, add, buffer, create, fields, frame, global) = compiler/emit/storage,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(included, select, statements) = compiler/reachability,
	(#Node, part) = compiler/syntax,
	(#Typing, known) = compiler/typing,
)

(
	#Output(..),
	emit,
)

// An #Output carries the source and, for each referenced external function,
// its module number, link name and C prototype.
#Output = (source = String, externals = Array[(Int, String, String)])

instrument = (c : #Coverage) <- (g : #Generator, _ : #Fail[#Fault]) -> () {
	points = coverage.points(c)
	@if(arrays.is_empty(points), (), {
		items = arrays.map_indexed(points, (i, p) {
			hit = @if(c.reached.has(i + 1), "1", "0")
			"{" <> label(p.file) <> "," <> show(p.line) <> "," <> hit <> "},\n"
		})
		g.declarations.add("static Coverage points[]={" <> strings.concat(items) <> "{0,0,0}};\n")
		g.init.add("i_coverage=points;\n")
	})
}

function = (v : #Node) -> Bool { v.form == "function" || v.form == "foreign" }

// Resolve all immutable addresses before generating any function bodies.
// A function can refer to another global declared later in the same module.
addresses = () <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	p = g.selection
	arrays.each(globals(), (id) {
		@if(p.live.has(id), {
			b = binding(id)
			x = b.target
			@if(b.constructor != 0 && p.sources.has(b.constructor), {
				_ = shapes.shape(id, fields(part(x, 0)))
				()
			}, ())
			address = p.addressed.has(id)
			@if(b.constructor != 0 && address, g.globals.put(id, entries.constructor(x)), {
				options.each(b.value, (v) {
					@if(address && function(v), {
						g.globals.put(id, entries.value(entries.target(v)))
					}, @if(p.constants.has(id), g.globals.put(id, records.constant(v)), ()))
				})
			})
		}, ())
	})
}

definitions = (f : #Frame) <- (g : #Generator, defs : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> () {
	arrays.each(lists.to_array(lists.reverse(g.static_functions.get())), (fn) {
		_ = closures.closure(expression, f, fn, #True())
		()
	})
	p = g.selection
	all = statements()
	arrays.each(arrays.of(#True(), #False()), (functions) {
		arrays.each(all, ((_, s)) {
			@if(not(g.evaluation) && s.form == "macro", fail("7.1", s.token.at, "Unexpanded top-level macro."), ())
			@if(included(p, s) && function(part(s, 1)) == functions, {
				x = part(s, 0)
				v = part(s, 1)
				@if(functions && defs.definitions.has(x.id) && binding(x.id).global != 0, {
					hit(f, s)
					@if(v.form == "foreign", entries.foreign(x, v), {
						_ = closures.closure(expression, f, v, #True())
						()
					})
				}, @if(p.constants.has(x.id), (), statement(f, s)))
			}, ())
		})
	})
}

start = (f : #Frame, evaluation : Option[#Node]) <- (g : #Generator, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> () {
	p = g.selection
	host = binding(p.run).value
		|> (#Some(fn) ? fn.form == "function") {
			t = entries.target(fn)
			@if(known(t.keys) && t.layout.positions == 1 && t.layout.labels == 0, t.id, "")
		}
		 & (_) { "" }
	@if(host == "", p.addressed.put(p.run, ()), ())
	addresses()
	definitions(f)
	arg = evaluation
		|> (#Some(fn)) { give(closures.closure(expression, f, fn, #False())) }
		 & (#None()) { give(global(p.main)) }
	out = (code : Code) { add(f, #Do(code = code)) }
	@if(host != "", out(arrays.of("result=" <> host <> "(i_unit,", arg, ",0,0,0,(Services*)&initial,0);\n")), {
		out(arrays.of("result=i_apply1(", give(global(p.run)), ",", arg, ",(Services*)&initial);\n"))
	})
	@if(g.evaluation, out(arrays.of("result=i_write_expansion(result);\n")), {
		site = location(binding(p.main).target)
		@if(site == "", (), out(arrays.of("if(!result)i_trace(" <> site <> ");\n")))
	})
	out(arrays.of("goto failed;\ninvalid:i_panic(\"Invalid binding.\");\nfailed:i_clear(v," <> show(f.slots.get()) <> ");i_drop_services(s);return result;\n"))
}

unit = (f : #Frame, first : #Function, results : #Results) <- (g : #Generator, _ : #Modules) -> #Output {
	out = buffer()
	out.add("// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception\n")
	out.add("#include \"native.h\"\n#include <string.h>\n#include <math.h>\n")
	count = g.count.get()
	out.add("enum { I_SERVICES=" <> show(maps.size(g.services.read())) <> " };\nstatic I globals[" <> show(@if(count == 0, 1, count)) <> "];\n")
	out.add(g.declarations.text())
	out.add("\n")
	out.add(g.constants.text())
	out.add("\n")
	out.add(g.bodies.text())
	out.add("\nstatic I start(void){\nI v[" <> show(f.slots.get() + 1) <> "]={0},result=0;\nServices *s=NULL;\n")
	out.add(g.init.text())
	out.add("\n")
	out.add(closures.variables(first, first.steps))
	_ = write(first.steps, arrays.of(), f.slots.get(), #False(), "value", results, out.add)
	testing = @if(options.is_some(modules.find("std/$runner")), "true", "false")
	alone = @if(g.evaluation, "i_alone=true;", "")
	out.add("\n}\nint main(int argc,char **argv){i_testing=" <> testing <> ";" <> alone <> "return i_run(argc,argv,start,globals," <> show(count) <> ");}\n")
	#Output(source = out.text(), externals = lists.to_array(lists.reverse(g.externals.get())))
}

generate = (evaluation : Option[#Node], points : Option[#Coverage]) <- (g : #Generator, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Output {
	f = frame()
	options.each(points, instrument)
	entries.prepare()
	// The rest of the project need not have been checked yet. Check every
	// definition that this invocation can execute, including the host.
	@if(g.evaluation, {
		arrays.each(statements(), ((m, s)) {
			@if(included(g.selection, s), checking.top(m.id, s), ())
		})
	}, ())
	start(f, evaluation)
	closures.variants(expression, f)
	shapes.finish()
	(first, results) = closures.finish(lists.to_array(lists.reverse(f.steps.get())), f.slots.get())
	unit(f, first, results)
}

// emit writes one program or a single compile-time evaluator.
emit = (evaluation : Option[#Node] = #None(), points : Option[#Coverage] = #None()) <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> #Output {
	selection = select(options.is_none(evaluation) && options.is_none(points), evaluation)
	generate(evaluation, points) <- (create(selection, options.is_some(evaluation)))
}
