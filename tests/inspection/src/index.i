// SPDX-License-Identifier: GPL-3.0-or-later

// Match the index against the scanner on all repository sources.
// An expansion may introduce additional names inside a string argument.

(
	(#Place) = compiler/core,
	compiler/driver/diagnostics,
	(#Toolchain) = compiler/driver/toolchain,
	(#Module) = compiler/modules,
	(cell) = compiler/tables,
	(#Token) = compiler/tokens,
	compiler/typing,
	(#Use, compare) = ilsp/sources,
	ilsp/views,
)

(
	run,
)

in_path = (m : #Module, p : #Place) -> Bool {
	arrays.exists(m.tree.imports, (item) {
		n = p.column - item.path_at.column
		p.line == item.path_at.line && n >= 0 && n < strings.length(item.path)
	})
}

check = (m : #Module) -> (Int, Int) {
	f = views.file(m)
	uses = views.index_of(f).uses
	count = arrays.length(uses)
	errors = cell[Int](0)
	report = (p : #Place, detail : String) {
		errors.put(errors.get() + 1)
		print(m.file <> ":" <> show(p.line) <> ":" <> show(p.column) <> ": " <> detail)
	}
	advance = (i : Int, t : #Token, end : #Place) -> Int {
		arrays.get(uses, i)
		|> (#Some(u) ? compare(u.at, t.at) < 0) {
			@if(compare(u.at, end) < 0, (), report(u.at, "extra " <> u.name))
			advance(i + 1, t, end)
		}
		 & (_) { i }
	}
	start = #Place(file = m.id, line = 0, column = 0)
	(rest, _, names) = arrays.fold(f.tokens, (0, start, 0), ((before : Int, previous : #Place, n : Int), t) {
		i = advance(before, t, previous)
		p = t.at
		name = t.kind == "name" || t.kind == "type" || { t.kind == "ignored" && t.text != "_" }
		@if(name, {
			after = arrays.get(uses, i)
				|> (#Some(u : #Use) ? compare(p, u.at) == 0) {
					@if(u.name != t.text, report(p, t.text <> " as " <> u.name), ())
					@if(not(typing.known(u.target)) && strings.starts_with(t.text, "#"), report(p, "unbound " <> t.text), ())
					i + 1
				}
				 & (_) {
					@if(in_path(m, p), (), report(p, "missing " <> t.text))
					i
				 }
			(after, previous, n + 1)
		}, {
			end = @if(t.kind == "string", sources.move(p, strings.length(t.text) - 1), previous)
			(i, end, n)
		})
	})
	@if(rest == count, (), report(sources.end(f), "extra occurrences at the end"))
	(names, errors.get())
}

inspect = (tc : #Toolchain, path : String) -> (Int, Int, Int) {
	v = views.open(tc, path)
	views.run(v, () {
		@if(arrays.is_empty(v.errors), (), diagnostics.report(path, v.errors))
		arrays.fold(arrays.filter(modules.order(), views.owned), (0, 0, arrays.length(v.errors)), ((files, names, errors), m) {
			(count, failed) = check(m)
			(files + 1, names + count, errors + failed)
		})
	})
}

// run checks every source in the given projects.
run = (paths : Array[String]) -> Int {
	tc = toolchain.find()
	(files, names, errors) = arrays.fold(paths, (0, 0, 0), ((files, names, errors), path) {
		(f, n, e) = inspect(tc, path)
		(files + f, names + n, errors + e)
	})
	print("Checked " <> show(names) <> " names in " <> show(files) <> " files, " <> show(errors) <> " errors")
	@if(errors == 0 && files >= 100, 0, 1)
}
