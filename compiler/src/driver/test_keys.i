// SPDX-License-Identifier: GPL-3.0-or-later

// A cached test depends on its source, imported modules and compile-time
// reads. Keep the analysis specific to the generated test runner [5.7].

(
	(#Bindings, #Unit, binding) = compiler/bindings,
	(#Cache) = compiler/driver/cache,
	compiler/driver/storage,
	(#Fault) = compiler/faults,
	(#Module, #Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	compiler/tables,
	(atom, expand) = compiler/types,
	(#Typing, inferred) = compiler/typing,
)

(
	identify,
)

key = (m : #Module, imported : (#Module) <- (#Modules, #Cache, #Foreign) -> String) <- (
	entries : #Cache,
	_       : #Modules,
	_       : #Foreign,
) -> String {
	reads = options.default_value(entries.reads.find(m.id), #Nil())
	parts = coroutines.collect((emit : (String) -> ()) {
		emit(m.path)
		emit(m.text)
		@if(strings.ends_with(m.file, ".i"), {
			contents = storage.contents(paths.with_extension(m.file, ".c"))
			@if(contents == "", (), emit(contents))
		}, ())
		arrays.each(lists.to_array(lists.reverse(reads)), emit)
		arrays.each(m.tree.imports, (item) {
			options.each(modules.find(item.path), (source) { emit(imported(source)) })
		})
	})
	storage.digest(parts)
}

// identify supplies a code key to each generated testing.case call.
// An untracked external effect prevents reuse of that test's result.
identify = (release : Bool) <- (
	defs : #Bindings,
	_    : #Modules,
	_    : #Typing,
	_    : #Cache,
	_    : #Foreign,
	_    : #Process,
	_    : #Fail[#Fault],
) -> () {
	identity = cache.fingerprint()
	@if(identity == "", (), {
		codes = tables.table[Int, String]()
		code = (m : #Module) <- (_ : #Modules, _ : #Cache, _ : #Foreign) -> String {
			codes.find(m.id)
			|> (#Some(value)) { value }
			 & (#None()) {
				value = key(m, code)
				codes.put(m.id, value)
				value
			 }
		}
		required = (path : String) { options.or_panic(modules.find(path)) }
		mode = @if(release, "release", "debug")
		base = storage.digest(arrays.of(
			mode,
			identity,
			code(required("%")),
			code(required("std/prelude")),
			code(required("std/host")),
			code(required("std/testing")),
		))
		update = (x : #Node) -> #Node {
			@if(x.form == "call" && part(x, 0).name == "case", {
				args = part(x, 1)
				test = binding(part(args, 2).binding).target
				t = expand(inferred(test))
				@if(arrays.exists(t.needs, (n) { atom(n, "#Foreign") }), x, {
					value = show(base <> code(modules.module(test.token.at.file)))
					field = #Node(..part(args, 1), name = value)
					changed = #Node(..args, parts = arrays.of(part(args, 0), field, part(args, 2)))
					#Node(..x, parts = arrays.of(part(x, 0), changed))
				})
			}, #Node(..x, parts = arrays.map(x.parts, update)))
		}
		runner = required("std/$runner")
		unit = defs.units.get(runner.id)
		body = update(unit.body)
		defs.units.put(runner.id, #Unit(..unit, body = body))
		main = part(body, 0)
		bindings.update(part(main, 0), #Some(part(main, 1)))
	})
}
