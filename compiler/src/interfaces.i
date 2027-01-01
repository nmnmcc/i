// SPDX-License-Identifier: GPL-3.0-or-later

// What is known about a module without checking it again. A module has a key: a digest of its source, of the results of
// its compile-time calls, and of the interfaces of the modules that it refers to. A module that was checked without a
// fault under the same key has no fault now, and its definitions have the same types.
//
// An interface is a digest of what other modules can observe: exports, type definitions and the type of each value.
// A change to the body of a function leaves it alone, unless it changes the inferred type. Then only the module itself
// gets a new key. Names are always resolved, so a key has to cover only what the type checker reads.

(
	(#Bindings, binding, defined, lookup) = compiler/bindings,
	compiler/driver/storage,
	(#Module, #Modules) = compiler/modules,
	(#Node, Form, Rest, part, synthetic) = compiler/syntax,
	(counter, table) = compiler/tables,
	(#Token) = compiler/tokens,
	(#Typing) = compiler/typing,
)

(
	#Store(..),
	sources,
	expression,
	key,
	save,
	load,
)

// A #Store keeps texts between compilations. It may forget any of them.
#Store = (find = (String) -> Option[String], keep = (String, String) -> ())

expanded = (id : Int) <- (defs : #Bindings) -> Array[String] {
	lists.to_array(options.default_value(defs.expanded.find(id), #Nil()))
}

referred = (id : Int) <- (defs : #Bindings) -> Array[Int] {
	sets.to_array(options.default_value(defs.mentions.find(id), sets.empty()))
}

by_path = (ids : Array[Int]) <- (_ : #Modules) -> Array[#Module] {
	arrays.sort_by(arrays.map(ids, modules.module), (m) { m.path })
}

// sources returns a digest of everything that the value of a definition in one of the modules can depend on. It is empty
// while the names of another module than 'active' are not resolved.
sources = (roots : Array[Int], active : Int = -1) <- (defs : #Bindings, _ : #Modules) -> String {
	visit = (seen : #Set[Int], id : Int) -> #Set[Int] {
		@if(sets.contains(seen, id), seen, arrays.fold(referred(id), sets.add(seen, id), visit))
	}
	host = arrays.choose(arrays.of("%", "std/host"), (path) { options.map(modules.find(path), (m) { m.id }) })
	all = by_path(sets.to_array(arrays.fold(arrays.append(roots, host), sets.empty(), visit)))
	complete = arrays.all(all, (m) { m.id == active || defs.units.get(m.id).state == "done" })
	@if(not(complete), "", {
		storage.digest(arrays.flat_map(all, (m) { arrays.of(m.path, m.text, storage.digest(expanded(m.id))) }))
	})
}

dependencies = (m : #Module) <- (_ : #Bindings, _ : #Modules, pass : #Typing) -> Array[String] {
	others = arrays.filter(referred(m.id), (id) { id != m.id })
	arrays.flat_map(by_path(others), (other) {
		// Without an interface, every change to the other module counts. Modules of the standard library can also refer
		// to each other.
		seen = pass.interfaces.find(other.id) |> (#Some(digest)) { digest } & (#None()) { sources(arrays.of(other.id)) }
		arrays.of(other.path, seen)
	})
}

// key identifies what the check of a resolved module depends on. It is empty if that is not known.
key = (m : #Module) <- (_ : #Bindings, _ : #Modules, _ : #Typing) -> String {
	foundation = options.or_panic(modules.find("%"))
	known = arrays.of("check", m.path, m.text, foundation.text, storage.digest(expanded(m.id)))
	others = dependencies(m)
	@if(arrays.contains(others, ""), "", storage.digest(arrays.append(known, others)))
}

// The lines of a record: each name or type occurs once, after the ones that it refers to by number.
#Writer = (names = (String) -> Int, types = (String) -> Int, lines = () -> Array[String])

writer = () -> #Writer {
	numbers = table[String, Int]()
	lines = tables.cell[List[String]](#Nil())
	next = counter()
	number = (line : String) -> Int {
		numbers.find(line)
		|> (#Some(n)) { n }
		 & (#None()) {
			n = next() - 1
			numbers.put(line, n)
			lines.put(#Cons(line, lines.get()))
			n
		 }
	}
	#Writer(names = number, types = number, lines = () { lists.to_array(lists.reverse(lines.get())) })
}

plain = (text : String) <- (_ : #Fail[()]) -> String {
	@if(strings.contains(text, "\t") || strings.contains(text, "\n"), raise(()), text)
}

// A type can only be recorded if its names can be found again. A definition inside a function has no such name.
write = (w : #Writer, t : #Node) <- (defs : #Bindings, _ : #Modules, _ : #Fail[()]) -> Int {
	name = @if(t.binding == 0, "", {
		target = binding(t.binding).target
		file = target.token.at.file
		top = file >= 0 && lookup(defs.units.get(file).scope, target.name) == t.binding
		@if(not(top), raise(()), show(w.names(modules.module(file).path <> "\t" <> plain(target.name))))
	})
	many = (items : Array[#Node]) -> String { strings.join(arrays.map(items, (item) { show(write(w, item)) }), " ") }
	w.types(strings.join(arrays.of(
		t.form,
		t.rest,
		@if(t.row, "row", ""),
		@if(options.is_some(t.fallback), "optional", ""),
		t.token.kind,
		plain(t.token.text),
		plain(t.name),
		plain(t.label),
		plain(t.parameter),
		name,
		strings.join(t.parameters, " "),
		many(t.parts),
		many(t.arguments),
		many(t.needs),
	), "\t"))
}

simple = (x : #Node) -> Bool {
	{ x.form == "input" || options.is_none(x.annotation) } && options.is_none(x.guard) && options.is_none(x.fallback)
		&& x.form != "function" && arrays.all(x.parts, simple)
}

// expression writes an expression without functions, and the modules that it refers to by name.
expression = (x : #Node) <- (_ : #Bindings, _ : #Modules) -> Option[(Array[Int], String)] {
	@if(not(simple(x)), #None(), {
		results.to_option(catch(() {
			w = writer()
			_ = write(w, x)
			lines = w.lines()
			files = arrays.choose(lines, (line) {
				options.flat_map(name_of(line), ((path, _)) { options.map(modules.find(path), (m) { m.id }) })
			})
			(files, strings.join(lines, "\n"))
		}))
	})
}

// A line with one separator is the path of a module and a name.
name_of = (line : String) -> Option[(String, String)] {
	options.flat_map(strings.index_of(line, "\t"), (at) {
		name = strings.skip(line, at + 1)
		@if(strings.contains(name, "\t"), #None(), #Some((strings.take(line, at), name)))
	})
}

values = (m : #Module) <- (defs : #Bindings) -> Array[#Node] {
	all = arrays.map(defined(defs.units.get(m.id).scope), (id) { binding(id).target })
	arrays.filter(all, (x) { x.token.at.file == m.id })
}

// save records the types of a module that has been checked without a fault. A module with a type that cannot be recorded
// has no interface, and is checked each time.
save = (store : #Store, key : String, m : #Module) <- (_ : #Bindings, _ : #Modules, pass : #Typing) -> () {
	catch(() {
		w = writer()
		found = arrays.map(values(m), (x) {
			(x.form, x.name, write(w, @if(x.form == "define", part(x, 0), pass.types.get(x.id))))
		})
		exports = arrays.map(m.tree.exports, (item) { item.name <> @if(item.constructor, "(..)", "") })
		types = arrays.map(found, ((form, name, n)) { form <> "\t" <> name <> "\t" <> show(n) })
		lines = w.lines()
		digest = storage.digest(arrays.concat(arrays.of(exports, arrays.of(""), types, arrays.of(""), lines, dependencies(m))))
		pass.interfaces.put(m.id, digest)
		store.keep(key, strings.join(arrays.concat(arrays.of(arrays.of(digest, show(arrays.length(types))), types, lines)), "\n"))
	}) |> (_) { () }
}

read = (line : String, names : (Int) -> Int, types : (Int) -> #Node) <- (_ : #Bindings) -> #Node {
	fields = strings.split(line, "\t")
	field = (i : Int) { arrays.at(fields, i) }
	words = (i : Int) -> Array[String] { @if(field(i) == "", arrays.of(), strings.split(field(i), " ")) }
	many = (i : Int) -> Array[#Node] { arrays.map(words(i), (word) { types(number(word)) }) }
	form = field(0) |> (f : Form) { f } & (_) { panic("Invalid form in a record.") }
	rest = field(1) |> (r : Rest) { r } & (_) { panic("Invalid key in a record.") }
	kind = field(4) |> (k : tokens.Kind) { k } & (_) { panic("Invalid token in a record.") }
	blank = synthetic(form, field(6))
	#Node(
		..blank,
		rest       = rest,
		row        = field(2) != "",
		fallback   = @if(field(3) == "", #None(), #Some(synthetic("hole", ""))),
		token      = #Token(..blank.token, kind = kind, text = field(5)),
		label      = field(7),
		parameter  = field(8),
		binding    = @if(field(9) == "", 0, names(number(field(9)))),
		parameters = words(10),
		parts      = many(11),
		arguments  = many(12),
		needs      = many(13),
	)
}

number = (text : String) -> Int { options.or_panic(strings.parse_int(text)) }

// load gives the definitions of a module the types from a record.
load = (record : String, m : #Module) <- (defs : #Bindings, _ : #Modules, pass : #Typing) -> () {
	lines = strings.split(record, "\n")
	count = number(arrays.at(lines, 1))
	first = 2 + count
	named = table[Int, Int]()
	types = tables.dense[#Node]()
	arrays.each_indexed(arrays.skip(lines, first), (i, line) {
		name_of(line)
		|> (#None()) { types.put(i, read(line, named.get, types.get)) }
		 & (#Some((path, name))) {
			other = options.or_panic(modules.find(path))
			named.put(i, lookup(defs.units.get(other.id).scope, name))
		 }
	})
	scope = defs.units.get(m.id).scope
	arrays.each(arrays.take(arrays.skip(lines, 2), count), (line) {
		fields = strings.split(line, "\t")
		@if(arrays.at(fields, 0) == "define", (), {
			pass.types.put(lookup(scope, arrays.at(fields, 1)), types.get(number(arrays.at(fields, 2))))
		})
	})
	pass.interfaces.put(m.id, arrays.at(lines, 0))
}
