// SPDX-License-Identifier: GPL-3.0-or-later

// Decide which functions return a number or a Boolean itself. The type of a function allows it, but a tail call passes the
// result of another function on as it is. If that one returns a counted value, so does this one.

(
	(#Function, #Jump, #Results, Kind, visit) = compiler/emit/code,
	(table) = compiler/tables,
)

(
	results,
)

// results starts with all functions whose types allow it, and follows the tail calls back from those that cannot.
results = (functions : Array[#Function]) -> #Results {
	kinds = table[String, Kind]()
	arrays.each(functions, (f) { @if(f.result == "value", (), kinds.put(f.id, f.result)) })
	callers = table[String, List[String]]()
	lose = (id : String) -> () {
		@if(kinds.has(id), {
			kinds.remove(id)
			options.each(callers.find(id), (items) { arrays.each(lists.to_array(items), lose) })
		}, ())
	}
	arrays.each(functions, (f) {
		@if(f.result == "value", (), visit(f.steps, (s) {
			s
			|> (#Jump(id = id, never = #False(), ..)) {
				callers.put(id, #Cons(f.id, options.default_value(callers.find(id), #Nil())))
				@if(kinds.find(id) == #Some(f.result), (), lose(f.id))
			}
			 & (_) { () }
		}))
	})
	#Results(kind = (id) { options.default_value(kinds.find(id), "value") })
}
