// SPDX-License-Identifier: GPL-3.0-or-later

// Number source statements before expanding macros or deciding which definitions
// to emit. A copied branch keeps its original number. An uncalled function still
// contributes to the denominator of a coverage report.

(
	(#Place) = compiler/core,
	(#Module, #Modules) = compiler/modules,
	(#Node, #SourceFile, part) = compiler/syntax,
	(#Table, cell, counter, table) = compiler/tables,
)

(
	#Point(..),
	#Coverage(..),
	create,
	collect,
	points,
)

// A #Point is a statement in a module of the project.
#Point = (file = String, line = Int)

// A #Coverage records the statements and those reached by a compile-time call.
#Coverage = (next = () -> Int, statements = #State[List[#Point]], reached = #Table[Int, ()])

// create starts a survey with no statements.
create = () -> #Coverage { #Coverage(next = counter(), statements = cell(#Nil()), reached = table()) }

// points returns the statements in the order in which they were numbered.
points = (c : #Coverage) -> Array[#Point] { lists.to_array(lists.reverse(c.statements.get())) }

start = (x : #Node) -> #Place {
	at = x.token.at
	x.form
	|> (_ : "op" | "call" | "get" | "provide") {
		from = start(part(x, 0))
		first = @if(from.line < at.line || { from.line == at.line && from.column < at.column }, from, at)
		@if(x.form == "call" && not(arrays.is_empty(part(x, 1).parts)), {
			arg = part(part(x, 1), 0).token.at
			@if(arg.line < first.line, arg, first)
		}, first)
	}
	 & (_) { at }
}

survey = (c : #Coverage, file : String, x : #Node, note : Bool) -> #Node {
	@if(x.form == "define" || x.form == "foreign", x, {
		fn = x.form == "bind" && { part(x, 1).form == "function" || part(x, 1).form == "foreign" }
		point = @if(note && x.form != "block" && not(fn), {
			c.statements.put(#Cons(#Point(file = file, line = start(x).line), c.statements.get()))
			c.next()
		}, 0)
		n = #Node(..x, point = point)
		@if(x.form == "quote", n, {
			child = (item : #Node) { survey(c, file, item, #False()) }
			@if(x.form == "macro" && x.name == "if" && arrays.length(part(x, 0).parts) == 3, {
				args = part(x, 0)
				items = arrays.map_indexed(args.parts, (i, item) { survey(c, file, item, i > 0) })
				#Node(..n, parts = arrays.of(#Node(..args, parts = items)))
			}, {
				branch = x.form == "branch" || { x.form == "op" && { x.name == "&&" || x.name == "||" } }
				items = arrays.map_indexed(x.parts, (i, item) { survey(c, file, item, x.form == "block" || { branch && i == 1 }) })
				#Node(..n, parts = items, guard = options.map(x.guard, child), fallback = options.map(x.fallback, child))
			})
		})
	})
}

// collect includes only the project's own modules, excluding tests.
collect = (c : #Coverage) <- (_ : #Modules) -> () {
	options.each(modules.layout().project, (project) {
		arrays.each(modules.order(), (m) {
			@if(strings.starts_with(m.path, project.name <> "/") && not(strings.ends_with(m.path, "_test")), {
				file = "src" <> strings.skip(m.path, strings.length(project.name)) <> ".i"
				body = survey(c, file, m.tree.body, #False())
				modules.replace(#Module(..m, tree = #SourceFile(..m.tree, body = body)))
			}, ())
		})
	})
}
