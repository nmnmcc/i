// SPDX-License-Identifier: GPL-3.0-or-later

// Print the observations that the two front ends must agree on. Keep file paths out of the comparison.

(
	(#Place) = compiler/core,
	compiler/faults,
	compiler/modules,
	compiler/packages,
	compiler/parser,
	compiler/source,
	(#Node, #SourceFile) = compiler/syntax,
	compiler/tokens,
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

inspect = (mode : String, text : String) -> String {
	mode
	|> ("parse") {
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

graph = (mode : String, path : String) <- (process : #Process) -> String {
	layout = packages.open(path, paths.join(options.or_panic(process.variable("I_TOOLCHAIN")), "pkgs"))
	modules.run(layout, () {
		(_, errors) = faults.run(() {
			faults.attempt(() {
				modules.load(path, mode != "load")
				@if(mode == "runner" && faults.count() == 0, {
					_ = modules.runner()
					()
				}, ())
			}, () { () })
		})
		rows = coroutines.collect((emit : (String) -> ()) {
			project = layout.project |> (#Some(pkg)) { pkg.name } & (#None()) { "-" }
			entry = modules.main() |> (#Some(m)) { m.path } & (#None()) { "-" }
			emit("project " <> project <> " " <> entry)
			arrays.each(modules.tests(), (m) { emit("test " <> m.path) })
			arrays.each(modules.order(), (m) {
				imports = arrays.map(m.tree.imports, (item) { " " <> item.path })
				fields = arrays.of("module", m.path, m.file, flag(m.damaged), show(arrays.length(m.tree.body.parts)), show(arrays.length(m.tree.exports)))
				emit(strings.join(fields, " ") <> strings.concat(imports))
				@if(m.path == "std/$runner", tree(m.tree.body, emit), ())
			})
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
	})
}

main = () <- (process : #Process, files : #Files) {
	args = process.arguments()
	mode = arrays.at(args, 0)
	arrays.each(arrays.skip(args, 1), (path) {
		catch(() {
			@if(mode == "load" || mode == "all" || mode == "runner", graph(mode, path), {
				data = packages.file(() { files.read_bytes(path) })
				inspect(mode, source.decode(0, data))
			})
		})
		|> (#Ok(result)) { print(result) }
		 & (#Error(fault)) {
			print(fault.rule <> " " <> place(options.or_panic(fault.at)) <> " " <> fault.message)
		 }
	})
}
