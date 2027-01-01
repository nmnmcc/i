// SPDX-License-Identifier: GPL-3.0-or-later

// Context determines which names can be written next. Completions use
// the checked graph when available and source headers for other modules.

(
	compiler/access,
	(#Bindings) = compiler/bindings,
	compiler/modules,
	(known, none) = compiler/typing,
	(#Context, token) = ilsp/context,
	ilsp/imports,
	ilsp/members,
	(offer, value) = ilsp/offers,
	(Object) = ilsp/protocol,
	ilsp/signature,
	(#Span, compare) = ilsp/sources,
	ilsp/symbols,
)

(
	complete,
)

module_paths = (c : #Context, open : Int) -> () {
	f = c.file
	name = arrays.find(f.module.tree.imports, (item) {
		compare(c.cursor, item.at) > 0 && compare(c.cursor, item.path_at) < 0
	})
	name
	|> (#Some(item)) {
		options.each(imports.imported(f, access.alias(item)), ((m, _)) { offers.exports(m, "header") })
	}
	 & (#None()) {
		first = (n : Int) -> Int {
			t = token(f, n)
			@if(n > open && { t.text == "/" || t.kind == "name" }, first(n - 1), n + 1)
		}
		i = first(c.before)
		area = @if(i > c.before, c.word, #Span(..c.word, start = token(f, i).at))
		arrays.each(imports.available(f), (item) { offer(item.path, 9, word = #Some(area)) })
	 }
}

exports = (c : #Context) <- (defs : #Bindings) -> () {
	m = c.file.module
	options.each(defs.units.find(m.id), (unit) {
		arrays.each(maps.keys(unit.scope.names), (name) {
			@if(not(access.exported(m, name)), value(name, symbols.local(m, name), all = #True()), ())
		})
	})
}

// Only the first two groups can be the import and export headers.
header = (c : #Context) -> Bool {
	f = c.file
	next = (i : Int) -> Int { @if(token(f, i).text == ";", next(i + 1), i) }
	group = (i : Int, initial : Bool) -> Bool {
		open = token(f, i)
		@if(open.text != "(" || open.close <= i, #False(), {
			path = initial && arrays.exists(arrays.slice(f.tokens, i, open.close - i), (t) { t.text == "/" })
			@if(c.before >= i && c.before < open.close, {
				@if(path, module_paths(c, i), exports(c))
				#True()
			}, path && group(next(open.close + 1), #False()))
		})
	}
	group(0, #True())
}

automatic = (c : #Context) -> () {
	arrays.each(imports.available(c.file), (item) {
		alias = paths.name(item.path)
		@if(not(c.type) && offers.wanted(alias), {
			options.each(imports.add(c.file, item.path), (edit) { offer(alias, 9, 3, item.path, #Some(edit)) })
		}, ())
		@if(strings.length(c.prefix) < 2 && strings.starts_with(item.path, "std/"), (), {
			options.each(imports.read(item), (m) { offers.exports(m, "name") })
		})
	})
}

names = (c : #Context) <- (defs : #Bindings) -> () {
	f = c.file
	@if(token(f, c.before).text == "@" && token(f, c.before - 1).text == "=", offer("extern", 3), ())
	@if(c.type, (), arrays.each(signature.remaining(c), ((name, item)) { offer(name, 5, 0, detail = symbols.describe(item)) }))
	arrays.each(c.index.uses, (u) {
		local = u.declaration && known(u.target) && u.kind != "namespace" && u.kind != "property"
		@if(local && offers.wanted(u.name) && context.in_scope(c, u.target), value(u.name, u.target), ())
	})
	@if(c.type, {
		atoms = arrays.of("Any", "Array", "Bytes", "Data", "Float", "Handle", "Int", "Never", "String")
		arrays.each(atoms, (name) { offer(name, 7) })
	}, ())
	options.each(modules.find("%"), (m) {
		options.each(defs.units.find(m.id), (unit) {
			arrays.each(maps.keys(unit.scope.names), (name) {
				@if(name != "#Foreign" && name != "#Compiler", value(name, symbols.local(m, name)), ())
			})
		})
	})
	arrays.each(imports.visible(f.module), (item) {
		@if(c.type, (), offer(access.alias(item), 9, 2, item.path))
		arrays.each(item.names, ((_, name)) {
			target = modules.find(item.path) |> (#Some(m)) { symbols.local(m, name) } & (#None()) { none }
			value(name, target, item.path, rank = 2)
		})
	})
	@if(c.prefix == "", (), automatic(c))
}

after_dot = (c : #Context) -> () {
	last = token(c.file, c.before - 1)
	target = context.visible(c, last.text)
	module = last.kind == "name" && { not(known(target)) || target.form == "input" } && token(c.file, c.before - 2).text != "."
	imported = @if(module, imports.imported(c.file, last.text), #None())
	imported
	|> (#Some((m, automatic))) { offers.exports(m, @if(automatic, "module", "qualified")) }
	 & (#None()) {
		arrays.each(members.fields(c), (item) { offer(item.name, 5, detail = item.detail, comment = item.comment) })
	 }
}

// complete supplies the list and the exact text range to replace.
complete = (c : #Context) -> Object {
	offers.collect(c, () {
		@if(c.prose || header(c), (), {
			@if(token(c.file, c.before).text == ".", after_dot(c), names(c))
		})
	})
}
