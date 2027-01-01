// SPDX-License-Identifier: GPL-3.0-or-later

// Write the reachable program in the notation of compiler/core. A symbol gets
// its number on first use. Visit the children in evaluation order even when
// their printed order differs, as in a conditional expression.

(
	(#Bindings, binding) = compiler/bindings,
	(#Writer, array, flag, fresh, key, optional, question, site, symbol) = compiler/core/text,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/platform,
	(#Selection, included, select) = compiler/reachability,
	(#Node, part) = compiler/syntax,
	compiler/tables,
	compiler/types,
	(destinations, fixed, layout) = compiler/types/placements,
	(#Typing, inferred, known, none, position_names, specialized) = compiler/typing,
)

(
	program,
)

variable_pattern = (x : #Node, gate : #Node, certain : Bool) <- (_ : #Writer, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> String {
	name = @if(strings.starts_with(x.name, "_"), "", symbol(x.id))
	t = @if(known(gate), gate, options.default_value(x.annotation, none))
	@if(certain || not(known(t)), @if(name == "", "(Ignore)", "(Name " <> name <> ")"), {
		q = question(t)
		test = x.rest
			|> ("positions") { "(IsSet 0 (Array) (Some " <> q <> ") None)" }
			 & ("labels") { "(IsSet 0 (Array) None (Some " <> q <> "))" }
			 & (_) { q }
		"(Is " <> optional(name) <> " " <> test <> ")"
	})
}

pattern = (x : #Node, names : Array[String], gate : #Node, certain : Bool) <- (_ : #Writer, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> String {
	x.form
	|> ("hole") { "(Ignore)" }
	 & ("literal") { "(Equal " <> x.name <> ")" }
	 & ("var") { variable_pattern(x, gate, certain) }
	 & (_) {
		nominal = x.binding != 0
		keys = @if(nominal, part(binding(x.binding).target, 0), x)
		l = layout(keys)
		dest = @if(nominal, destinations(x, keys, names), arrays.of())
		exact = tables.cell(l.rest == 0)
		positions = tables.cell[String]("")
		labels = tables.cell[String]("")
		items = arrays.choose(arrays.indexed(l.indices), ((i, index)) {
			field = part(keys, index)
			n = @if(nominal, arrays.at(dest, index), index)
			item = @if(n < 0, none, part(x, n))
			expected = options.default_value(types.key(inferred(x), i, field.label), none)
			inner = pattern(item, position_names(item), expected, certain)
			field.rest
			|> ("positions") {
				positions.put(inner)
				#None()
			}
			 & ("labels") {
				labels.put(inner)
				#None()
			 }
			 & (_) {
				label = @if(nominal, "", options.default_value(arrays.get(names, i), ""))
				value = options.default_value(options.map(item.fallback, expression), "")
				@if(label == "" && value == "", (), exact.put(#False()))
				name = @if(label == "", "None", optional(show(label)))
				#Some("(Part " <> key(field, i) <> " " <> name <> " " <> inner <> " " <> optional(value) <> ")")
			 }
		})
		id = @if(nominal, binding(x.binding).constructor, 0)
		parts = arrays.of(show(id), array(items), optional(positions.get()), optional(labels.get()), flag(l.rest >= 4), flag(exact.get()))
		"(Keys " <> strings.join(parts, " ") <> ")"
	 }
}

constructor = (x : #Node) <- (_ : #Writer, _ : #Bindings) -> String {
	def = binding(x.binding)
	keys = part(def.target, 0)
	fields = arrays.map_indexed(layout(keys).indices, (i, index) {
		field = part(keys, index)
		name = fresh(@if(field.label == "", "value", field.label))
		k = key(field, i)
		item = @if(field.label == "", "Element", "Field " <> k)
		("(Part " <> k <> " None (Name " <> name <> ") None)", "(" <> item <> " (Variable " <> name <> "))")
	})
	args = array(arrays.map(fields, (pair) { pair.0 }))
	items = array(arrays.map(fields, (pair) { pair.1 }))
	head = "(Function " <> site(x) <> " " <> show(def.target.name) <> " (Array (Branch (Keys 0 " <> args
	head <> " None None False True) None (Array) (Set " <> show(def.constructor) <> " " <> items <> "))))"
}

function = (x : #Node) <- (_ : #Writer, _ : #Bindings, _ : #Modules, pass : #Typing, _ : #Fail[#Fault]) -> String {
	fn = specialized(x)
	names = position_names(fn)
	count = arrays.length(fn.parts)
	branches = arrays.map_indexed(fn.parts, (i, branch) {
		args = part(branch, 0)
		services = arrays.choose(branch.needs, (s) {
			@if(strings.starts_with(s.name, "_"), #None(), {
				t = types.expand(options.or_panic(s.annotation))
				#Some("(" <> symbol(s.id) <> " " <> show(binding(t.binding).constructor) <> ")")
			})
		})
		certain = { count == 1 && options.is_none(args.guard) } || { i == count - 1 && pass.exhaustive.has(args.id) }
		input = pattern(args, names, none, certain)
		guard = options.default_value(options.map(args.guard, expression), "")
		body = expression(part(branch, 1))
		"(Branch " <> input <> " " <> optional(guard) <> " " <> array(services) <> " " <> body <> ")"
	})
	name = @if(x.binding == 0, "lambda", binding(x.binding).target.name)
	"(Function " <> site(x) <> " " <> show(name) <> " " <> array(branches) <> ")"
}

statement = (s : #Node) <- (_ : #Writer, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> Option[String] {
	s.form
	|> ("define") { #None() }
	 & ("bind" ? part(s, 1).form == "foreign") { #None() }
	 & ("bind") {
		target = part(s, 0)
		pat = pattern(target, position_names(target), none, #True())
		#Some("(Bind " <> pat <> " " <> expression(part(s, 1)) <> ")")
	 }
	 & (_) { #Some("(Run " <> expression(s) <> ")") }
}

spread = (type : #Node) <- (_ : #Bindings, _ : #Fail[#Fault]) -> String {
	fixed(type)
	|> (#None()) { "None" }
	 & (#Some(t)) {
		optional(array(arrays.map_indexed(layout(t).indices, (i, index) { key(part(t, index), i) })))
	 }
}

record = (x : #Node, id : Int = 0) <- (_ : #Writer, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> String {
	items = arrays.map(x.parts, (item) {
		value = expression(item)
		item.rest
		|> ("single" ? item.label == "") { "(Element " <> value <> ")" }
		 & ("single") { "(Field " <> show(item.label) <> " " <> value <> ")" }
		 & (_) { "(Spread " <> value <> " " <> spread(inferred(item)) <> ")" }
	})
	"(Set " <> show(id) <> " " <> array(items) <> ")"
}

// Lower short-circuit operations to branches. Only the selected expression runs.
conditional = (x : #Node, args : #Node, yes : #Node, no : #Node) <- (_ : #Writer, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> String {
	place = site(x)
	condition = expression(part(args, 0))
	branch = (id : String, body : #Node) {
		test = "(Keys " <> id <> " (Array) None None False True)"
		pat = "(Keys 0 (Array (Part 0 None " <> test <> " None)) None None False True)"
		value = @if(known(body), expression(body), "(Set " <> id <> " (Array))")
		"(Branch " <> pat <> " None (Array) " <> value <> ")"
	}
	left = branch("1", yes)
	right = branch("2", no)
	fn = "(Function " <> place <> " \"if\" " <> array(arrays.of(left, right)) <> ")"
	"(Call " <> place <> " " <> fn <> " (Set 0 (Array (Element " <> condition <> "))))"
}

variable = (id : Int) <- (_ : #Writer, _ : #Bindings, _ : #Modules) -> String {
	binding(id).value
	|> (#Some(v) ? v.form == "foreign") { "(Primitive " <> show(v.name) <> ")" }
	 & (_) { "(Variable " <> symbol(id) <> ")" }
}

expression = (x : #Node) <- (_ : #Writer, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> String {
	x.form
	|> ("frozen") { expression(part(x, 0)) }
	 & ("literal") { "(Constant " <> x.name <> ")" }
	 & (_ : "var" | "get") {
		@if(x.binding == 0, {
			k = @if(x.token.kind == "int", x.name, show(x.name))
			"(Get " <> expression(part(x, 0)) <> " " <> k <> ")"
		}, @if(binding(x.binding).constructor != 0, constructor(x), variable(x.binding)))
	 }
	 & ("keys") { record(x) }
	 & ("function") { function(x) }
	 & ("block") {
		n = arrays.length(x.parts) - 1
		body = arrays.choose(arrays.take(x.parts, n), statement)
		result = expression(part(x, n))
		@if(arrays.is_empty(body), result, "(Block " <> array(body) <> " " <> result <> ")")
	 }
	 & ("call") {
		fn = part(x, 0)
		args = part(x, 1)
		ctor = @if({ fn.form == "var" || fn.form == "get" } && fn.binding != 0, binding(fn.binding).constructor, 0)
		@if(ctor != 0, record(args, ctor), {
			value = expression(fn)
			"(Call " <> site(x) <> " " <> value <> " " <> record(args) <> ")"
		})
	 }
	 & ("op") {
		x.name
		|> ("&&") { conditional(x, x, part(x, 1), none) }
		 & ("||") { conditional(x, x, none, part(x, 1)) }
		 & (_) { "(Call " <> site(x) <> " (Primitive " <> show(x.name) <> ") " <> record(x) <> ")" }
	 }
	 & ("provide") {
		body = expression(part(x, 0))
		"(Provide " <> body <> " " <> record(part(x, 1)) <> ")"
	 }
	 & ("macro") {
		args = part(x, 0)
		conditional(x, args, part(args, 1), part(args, 2))
	 }
	 & (_) { fail("7.2", x.token.at, "Unexpected syntax in the core program.") }
}

write = (p : #Selection, files : Array[String]) <- (_ : #Writer, _ : #Bindings, _ : #Modules, _ : #Typing, _ : #Fail[#Fault]) -> String {
	lines = arrays.choose(reachability.statements(), ((_, s)) {
		@if(included(p, s), options.map(statement(s), (line) { "\n" <> line }), #None())
	})
	constructors = arrays.choose(bindings.globals(), (id) {
		b = binding(id)
		@if(b.constructor == 0, #None(), {
			source = options.default_value(options.map(p.sources.find(b.constructor), symbol), "")
			#Some("(Constructor " <> show(b.constructor) <> " " <> show(b.target.name) <> " " <> optional(source) <> ")")
		})
	})
	tests = text.tests()
	run = variable(p.run)
	main = variable(p.main)
	call = "(Call " <> site(binding(p.main).target) <> " " <> run <> " (Set 0 (Array (Element " <> main <> "))))"
	header = "(Program " <> array(files) <> " " <> array(constructors) <> " " <> tests
	header <> " (Array" <> strings.concat(lines) <> ") (Provide " <> call <> " (Set 0 (Array (Element (Set 4 (Array)))))))"
}

// program exports the checked program, including file names for source locations.
program = () <- (_ : #Bindings, _ : #Modules, _ : #Typing, _ : #Foreign, _ : #Fail[#Fault]) -> String {
	p = select(#False())
	files = arrays.map(modules.order(), (m) {
		path = @if(m.path == "%" || strings.starts_with(m.path, "std/"), m.path, options.default_value(platform.absolute(m.file), m.file))
		show(path)
	})
	write(p, files) <- (text.create())
}
