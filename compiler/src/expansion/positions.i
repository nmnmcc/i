// SPDX-License-Identifier: GPL-3.0-or-later

// A position in a returned syntax tree is relative to the macro's
// arguments [7.1]. Build the map only if the macro supplies a position.

(
	(#Place) = compiler/core,
	(#Fault) = compiler/faults,
	compiler/literals,
	(#Node, part) = compiler/syntax,
	compiler/tables,
)

(
	locator,
)

Lines = Array[Array[#Place]]

positions = (call : #Node) <- (_ : #Fail[#Fault]) -> Lines {
	coroutines.collect((emit : (Array[#Place]) -> ()) {
		arrays.each(part(call, 0).parts, (arg) {
			t = arg.token
			@if(arg.form == "literal" && t.kind == "string", {
				visit = (index : Int, before : List[#Place]) -> () {
					at = #Place(..t.at, column = t.at.column + index)
					cols = #Cons(at, before)
					@if(index >= strings.length(t.text) - 1, emit(lists.to_array(lists.reverse(cols))), {
						(next, c) = literals.point(t.text, index, at)
						@if(c == 10, {
							emit(lists.to_array(lists.reverse(cols)))
							visit(next, #Nil())
						}, visit(next, @if(c > 65535, #Cons(at, cols), cols)))
					})
				}
				visit(1, #Nil())
			}, emit(arrays.of()))
		})
	})
}

// locator returns the parent's position for a negative line. Zero or an
// out-of-range position refers to the invocation itself.
locator = (call : #Node) -> (#Place, Int, Int) <- (#Fail[#Fault]) -> #Place {
	saved = tables.cell[Option[Lines]](#None())
	(parent : #Place, line : Int, column : Int) {
		line
		|> (_ ? line < 0) { parent }
		 & (_ ? line == 0 || column <= 0) { call.token.at }
		 & (_) {
			lines = saved.get()
				|> (#Some(found)) { found }
				 & (#None()) {
					found = positions(call)
					saved.put(#Some(found))
					found
				 }
			result = options.flat_map(arrays.get(lines, line - 1), (items) { arrays.get(items, column - 1) })
			options.default_value(result, call.token.at)
		 }
	}
}
