// SPDX-License-Identifier: GPL-3.0-or-later

// Read the preorder stream from runtime/expand.c. Each syntax node has
// three integers, two quoted strings and its children. The spelling of
// a string literal survives the trip, even with unpaired UTF-16 units.

(
	(#Place) = compiler/core,
	compiler/expansion/positions,
	(#Fault, fail) = compiler/faults,
	compiler/literals,
	(#Tree) = compiler/quotation,
	(#Node, part) = compiler/syntax,
	compiler/tables,
	(#Token) = compiler/tokens,
)

(
	read,
	arguments,
	inputs,
)

header = (text : String, at : #Place) <- (_ : #Fail[#Fault]) -> (Int, Int, Int) {
	bad = () { fail("7.1", at, "Invalid field in a syntax tree.") }
	fields = strings.split(text, " ")
	@if(arrays.length(fields) != 3, bad(), ())
	value = (i : Int) {
		strings.parse_int(arrays.at(fields, i))
		|> (#Some(n) ? n >= -1 && n <= 2147483647) { n }
		 & (_) { bad() }
	}
	line = value(0)
	column = value(1)
	count = value(2)
	@if(column < 0 || count < 0, fail("7.1", at, "Invalid syntax value."), (line, column, count))
}

contents = (s : String, at : #Place) <- (_ : #Fail[#Fault]) -> String {
	@if(strings.length(s) < 2 || not(strings.starts_with(s, "\"")) || not(strings.ends_with(s, "\"")), {
		fail("7.1", at, "Invalid string in a syntax tree.")
	}, ())
	@if(strings.contains(s, "\\"), {
		literals.unescape(s, at)
	}, strings.slice(s, 1, strings.length(s) - 2))
}

error = (text : String, at : #Place) <- (_ : #Fail[#Fault]) -> Never {
	@if(strings.starts_with(text, "I") && strings.slice(text, 5, 2) == ": ", {
		pair = (i : Int) { strings.parse_int(strings.slice(text, i, 2)) }
		(pair(1), pair(3))
		|> ((#Some(section), #Some(n))) { fail(show(section) <> "." <> show(n), at, strings.skip(text, 7)) }
		 & (_) { fail("7.1", at, text) }
	}, fail("7.1", at, text))
}

decode = (data : String, call : Option[#Node]) <- (_ : #Fail[#Fault]) -> Array[#Tree] {
	start = call |> (#Some(x)) { x.token.at } & (#None()) { #Place(file = -2, line = 0, column = 0) }
	lines = strings.split(data, "\n")
	last = arrays.length(lines) - 1
	cursor = tables.cell[Int](0)
	next = () {
		index = cursor.update((i) { i + 1 }) - 1
		@if(index < last, arrays.at(lines, index), "")
	}
	locate = options.map(call, positions.locator)
	tree = (parent : #Place, depth : Int) -> #Tree {
		@if(depth > 1024, fail("7.1", parent, "Syntax nested too deeply."), ())
		(line, column, count) = header(next(), parent)
		at = locate |> (#Some(resolve)) { resolve(parent, line, column) } & (#None()) { parent }
		kind = contents(next(), at)
		literal = #Token(kind = "string", text = next(), at = at, close = 0)
		text = contents(literal.text, at)
		@if(kind == "Error" && options.is_some(call), error(text, at), ())
		@if(count > { last - cursor.get() } / 3, fail("7.1", at, "Invalid field in a syntax tree."), ())
		children = arrays.init(count, (_) { tree(at, depth + 1) })
		#Tree(kind = kind, text = text, children = children, at = #Some(at), literal = #Some(literal), insert = #None())
	}
	result = coroutines.collect((emit : (#Tree) -> ()) {
		more = () -> () {
			emit(tree(start, 0))
			@if(options.is_none(call) && cursor.get() < last, more(), ())
		}
		more()
	})
	end = cursor.get()
	complete = end == last && arrays.at(lines, end) == ""
	coverage = end + 1 == last && arrays.at(lines, end) == "" && strings.starts_with(arrays.at(lines, last), "// ")
	@if(complete || coverage, result, fail("7.1", start, "Unexpected text after a syntax tree."))
}

// read takes the stream after the "syntax" line. A coverage report can
// follow the last node.
read = (data : String, call : #Node) <- (_ : #Fail[#Fault]) -> #Tree {
	arrays.at(decode(data, #Some(call)), 0)
}

// arguments reads the closed syntax arguments of one invocation. The
// evaluator may receive an Error node as data and choose how to use it.
arguments = (data : String) <- (_ : #Fail[#Fault]) -> Array[#Tree] { decode(data, #None()) }

write = (value : #Node, emit : (String) -> ()) -> () {
	args = part(value, 1)
	children = part(part(args, 2), 1)
	emit("-1 0 " <> show(arrays.length(children.parts)) <> "\n" <> part(args, 0).name <> "\n" <> part(args, 1).name <> "\n")
	arrays.each(children.parts, (child) { write(child, emit) })
}

// inputs replaces closed syntax arguments with reads from a file. Different
// inputs can reuse the same evaluator. Insertions still run as i expressions.
inputs = (args : #Node, syntax : Int) -> (#Node, String) {
	lines = tables.cell[List[String]](#Nil())
	values = arrays.map(args.parts, (x) {
		closed = x.form == "frozen" && arrays.is_empty(x.needs) && { options.or_panic(x.annotation).binding == syntax }
		@if(closed, {
			write(part(x, 0), (s) { lines.put(#Cons(s, lines.get())) })
			#Node(..x, form = "input", parts = arrays.of())
		}, x)
	})
	(#Node(..args, parts = values), strings.concat(lists.to_array(lists.reverse(lines.get()))))
}
