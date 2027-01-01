// SPDX-License-Identifier: GPL-3.0-or-later

// Print the observations that the two compilers must agree on.

(
	compiler/analysis,
	(#Bindings) = compiler/bindings,
	compiler/checking,
	(#Place) = compiler/core,
	compiler/core/write,
	compiler/coverage,
	compiler/driver/cache,
	(#Toolchain) = compiler/driver/toolchain,
	compiler/emission,
	compiler/expansion,
	compiler/faults,
	compiler/modules,
	compiler/packages,
	compiler/parser,
	compiler/quotation,
	compiler/resolution,
	compiler/source,
	(#Node, #SourceFile) = compiler/syntax,
	compiler/tokens,
	compiler/types,
	compiler/typing,
	compiler/validation,
	frontend/relations,
)

place = (at : #Place) -> String { show(at.line) <> " " <> show(at.column) }

row = (token : tokens.#Token) -> String {
	token.kind <> " " <> place(token.at) <> " " <> show(token.close) <> " " <> token.text
}

flag = (value : Bool) -> String { @if(value, "1", "0") }

tree = (x : #Node, emit : (String) -> ()) -> () {
	@if(x.form == "hole", emit("hole"), {
		t = x.token
		flags = flag(options.is_some(x.annotation)) <> flag(options.is_some(x.guard)) <> flag(options.is_some(x.fallback))
		fields = arrays.of(
			x.form,
			t.kind,
			place(t.at),
			t.text,
			x.name,
			x.label,
			x.parameter,
			x.rest,
			show(arrays.length(x.parts)),
			show(arrays.length(x.needs)),
			show(arrays.length(x.arguments)),
			flags,
		)
		emit(strings.join(arrays.append(fields, x.parameters), " "))
		child = (item : #Node) { tree(item, emit) }
		arrays.each(x.parts, child)
		arrays.each(x.needs, child)
		arrays.each(x.arguments, child)
		arrays.each(arrays.choose(arrays.of(x.annotation, x.guard, x.fallback), (value) { value }), child)
	})
}

module = (file : #SourceFile, emit : (String) -> ()) -> () {
	arrays.each(file.imports, (item) {
		start = "import " <> place(item.at) <> " " <> place(item.path_at) <> " " <> item.path <> " " <> options.default_value(item.alias, "")
		names = arrays.map(item.names, ((at, name)) { " " <> place(at) <> " " <> name })
		emit(start <> strings.concat(names))
	})
	arrays.each(file.exports, (item) { emit("export " <> place(item.at) <> " " <> item.name <> " " <> flag(item.constructor)) })
	tree(file.body, emit)
}

quoted = (item : quotation.#Tree, emit : (String) -> ()) -> () {
	at = item.at |> (#Some(position)) { place(position) } & (#None()) { "0 0" }
	value = @if(item.kind == "String", strings.concat(arrays.map(strings.codes(item.text), (unit) { show(unit) <> "," })), item.text)
	emit(strings.join(arrays.of(item.kind, at, show(arrays.length(item.children)), flag(options.is_some(item.insert)), value), " "))
	arrays.each(item.children, (child) { quoted(child, emit) })
}

inspect = (mode : String, text : String) -> String {
	mode
	|> (_ : "quote" | "syntax") {
		body = @if(mode == "quote", parser.parse(0, text).body, parser.statements(0, text))
		value = quotation.statements(body)
		strings.join(coroutines.collect((emit : (String) -> ()) { quoted(value, emit) }), "\n")
	}
	 & ("parse") {
		file = parser.parse(0, text)
		strings.join(coroutines.collect((emit : (String) -> ()) { module(file, emit) }), "\n")
	 }
	 & ("statements") {
		body = parser.statements(0, text)
		strings.join(coroutines.collect((emit : (String) -> ()) { tree(body, emit) }), "\n")
	 }
	 & ("count") { show(arrays.length(tokens.scan(0, text))) }
	 & (_) {
		items = mode
			|> ("layout") { tokens.written(0, text) }
			 & ("partial") { tokens.partial(0, text) }
			 & (_) { tokens.scan(0, text) }
		strings.join(arrays.map(items, row), "\n")
	 }
}

references = (x : #Node, emit : (String) -> ()) <- (defs : #Bindings, _ : modules.#Modules) -> () {
	id = @if(x.binding == 0 && defs.definitions.has(x.id), x.id, x.binding)
	@if(id == 0, (), {
		b = bindings.binding(id)
		t = b.target
		m = modules.module(t.token.at.file)
		emit(strings.join(arrays.of(
			@if(x.binding == 0, "define", "use"),
			place(x.token.at),
			x.name,
			m.path,
			place(t.token.at),
			t.name,
			show(b.global),
			show(b.constructor),
		), " "))
	})
	@if(x.row, emit("row " <> place(x.token.at)), ())
	child = (item : #Node) { references(item, emit) }
	@if(x.form == "frozen", (), arrays.each(x.parts, child))
	arrays.each(x.needs, child)
	arrays.each(x.arguments, child)
	options.each(x.annotation, child)
	options.each(x.guard, child)
	options.each(x.fallback, child)
}

decisions = (x : #Node, emit : (String) -> ()) <- (pass : typing.#Typing, _ : #Bindings, _ : #Fail[faults.#Fault]) -> () {
	@if(x.point != 0, emit("point " <> show(x.point) <> " " <> place(x.token.at)), ())
	t = typing.inferred(x)
	numeric = pass.numeric.find(x.id) |> (#Some(kind)) { kind } & (#None()) { "symbol" }
	certain = pass.exhaustive.has(x.id)
	@if(typing.known(t) || numeric != "symbol" || certain, {
		name = @if(typing.known(t), types.describe(t), "-")
		emit("checked " <> place(x.token.at) <> " " <> numeric <> " " <> flag(certain) <> " " <> name)
	}, ())
	child = (item : #Node) { decisions(item, emit) }
	@if(x.form == "frozen", (), arrays.each(typing.specialized(x).parts, child))
	arrays.each(x.needs, child)
	options.each(x.guard, child)
	options.each(x.fallback, child)
}

graph = (mode : String, path : String) <- (process : #Process, defs : #Bindings, _ : typing.#Typing) -> String {
	root = options.or_panic(process.variable("I_TOOLCHAIN"))
	tc = #Toolchain(..toolchain.find(), root = root, binary = paths.join(root, "bin/i"))
	layout = packages.open(path, paths.join(root, "pkgs"))
	modules.run(layout, () {
		generate = mode == "emit" || mode == "coverage"
		points = @if(mode == "details" || mode == "coverage", #Some(coverage.create()), #None())
		evaluate = expansion.evaluator(tc, points) <- (cache.create(tc))
		(_, errors) = faults.run(() {
			faults.attempt(() {
				@if(mode == "types" || mode == "details" || mode == "core" || generate, {
					analysis.analyze(path, #False(), #False(), evaluate, points)
				}, modules.load(path, mode == "all" || mode == "runner"))
				@if(mode == "resolve", {
					resolution.resolve(evaluate)
					arrays.each(modules.order(), (m) {
						u = defs.units.get(m.id)
						@if(u.state == "done", validation.unit(m.id, u), ())
					})
				}, ())
				@if(mode == "runner" && faults.count() == 0, {
					_ = modules.runner()
					()
				}, ())
			}, () { () })
		})
		@if(generate && arrays.is_empty(errors), {
			code = emission.emit(points = points).source
			strings.take(code, strings.length(code) - 1)
		}, @if(mode == "core" && arrays.is_empty(errors), write.program(), {
			rows = coroutines.collect((emit : (String) -> ()) {
				project = layout.project |> (#Some(pkg)) { pkg.name } & (#None()) { "-" }
				entry = modules.main() |> (#Some(m)) { m.path } & (#None()) { "-" }
				emit("project " <> project <> " " <> entry)
				options.each(points, (c) {
					arrays.each(coverage.points(c), (p) { emit("line " <> p.file <> " " <> show(p.line)) })
				})
				arrays.each(modules.tests(), (m) { emit("test " <> m.path) })
				arrays.each(modules.order(), (m) {
					imports = arrays.map(m.tree.imports, (item) { " " <> item.path })
					body = @if(mode == "resolve" || mode == "types" || mode == "details", {
						defs.units.find(m.id) |> (#Some(u)) { u.body } & (#None()) { m.tree.body }
					}, m.tree.body)
					fields = arrays.of("module", m.path, m.file, flag(m.damaged), show(arrays.length(body.parts)), show(arrays.length(m.tree.exports)))
					emit(strings.join(fields, " ") <> strings.concat(imports))
					@if(m.path == "std/$runner", tree(m.tree.body, emit), ())
					@if(mode == "details" && arrays.is_empty(errors), decisions(body, emit), ())
					@if(mode == "resolve" && arrays.is_empty(errors), {
						unit = defs.units.get(m.id)
						arrays.each(unit.libraries, (name) { emit("library " <> name) })
						references(unit.body, emit)
					}, ())
				})
				@if({ mode == "types" || mode == "details" } && arrays.is_empty(errors), arrays.each(checking.types_of(), emit), ())
				ordered = arrays.sort_by(errors, (fault) {
					at = options.or_panic(fault.at)
					(modules.module(at.file).file, at.line, at.column)
				})
				arrays.each(ordered, (fault) {
					at = options.or_panic(fault.at)
					emit("error " <> modules.module(at.file).file <> " " <> fault.rule <> " " <> place(at) <> " " <> fault.message)
				})
			})
			strings.join(rows, "\n")
		}))
	})
}

main = () <- (process : #Process, files : #Files) {
	args = process.arguments()
	mode = arrays.at(args, 0)
	@if(mode == "relations", relations.run(), ())
	arrays.each(arrays.skip(args, 1), (path) {
		catch(() {
			mode
			|> (_ : "load" | "all" | "runner" | "resolve" | "types" | "details" | "core" | "emit" | "coverage") {
				scopes.run(() { graph(mode, path) <- (bindings.create(), typing.create()) })
			}
			 & (_) {
				data = packages.file(() { files.read_bytes(path) })
				inspect(mode, source.decode(0, data))
			 }
		})
		|> (#Ok(result)) { print(result) }
		 & (#Error(fault)) {
			print(fault.rule <> " " <> place(options.or_panic(fault.at)) <> " " <> fault.message)
		 }
	})
}
