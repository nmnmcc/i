// SPDX-License-Identifier: GPL-3.0-or-later

// Recursive descent for the common grammar of expressions, patterns, and types [3, 4].
// Entering a nested expression costs one level. Runs of infix and postfix operators use
// tail calls, so their length does not determine the depth.

(
	(#Fault, fail) = compiler/faults,
	compiler/parser/header,
	(
		#Reader,
		comma,
		constant,
		enter,
		expect,
		is,
		literal,
		name,
		next,
		peek,
		position,
		qualified,
		read,
		separators,
		starts_function,
		take,
		token,
		type_name,
	) = compiler/parser/input,
	(#Node, #SourceFile, #Spelling, Rest, binary, node, part, unary) = compiler/syntax,
	(substitute) = compiler/syntax/changes,
	(#Token, scan) = compiler/tokens,
)

(
	parse,
	parse_tokens,
	statements,
)

// parse reads a module.
parse = (file : Int, source : String) <- (_ : #Fail[#Fault]) -> #SourceFile {
	parse_tokens(scan(file, source))
}

// parse_tokens reads a module from a complete token stream, including the end token.
parse_tokens = (items : Array[#Token]) <- (_ : #Fail[#Fault]) -> #SourceFile {
	read(items, () {
		imports = header.imports()
		exports = header.exports()
		#SourceFile(imports = imports, exports = exports, body = block(0, "file"))
	})
}

// statements reads the input of '#Compiler.parse' [7.2]. Such input can end in a binding
// and have expressions at the top level.
statements = (file : Int, source : String) <- (_ : #Fail[#Fault]) -> #Node {
	read(scan(file, source), () { block(0, "statements") })
}

parameters = () <- (_ : #Reader, _ : #Fail[#Fault]) -> Array[#Token] {
	more = (items : List[#Token]) -> List[#Token] {
		t = type_name()
		@if(strings.starts_with(t.text, "#") || lists.exists(items, (earlier) { earlier.text == t.text }), fail("4.2", t.at, "Invalid or repeated type parameter."), ())
		all = #Cons(t, items)
		@if(take(",") && not(is("]")), more(all), all)
	}
	@if(take("["), {
		all = more(#Nil())
		expect("]")
		lists.to_array(lists.reverse(all))
	}, arrays.of())
}

generic = (body : #Node, params : Array[#Token]) -> #Node {
	@if(arrays.is_empty(params), body, #Node(..body, parameters = arrays.map(params, (t) { t.text }), spelling = #Spelling(..body.spelling, variables = params)))
}

arguments = (depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> Array[#Node] {
	expect("[")
	comma("]", () { @if(is("_"), node("hole", next()), type(depth)) }, required = #True())
}

apply = (body : #Node, start : #Token, args : Array[#Node]) <- (_ : #Fail[#Fault]) -> #Node {
	body.parameters
	|> (params ? arrays.is_empty(params)) { #Node(..body, arguments = args) }
	 & (params ? arrays.length(params) != arrays.length(args)) { fail("4.2", start.at, "Incorrect number of type arguments.") }
	 & (_ ? arrays.exists(args, (arg) { arg.form == "hole" })) { fail("4.2", start.at, "Expected a written type argument.") }
	 & (params) {
		value = substitute(body, params, args)
		#Node(..value, parameters = arrays.of(), spelling = #Spelling(..value.spelling, variables = arrays.of(), applied = #Some(body)))
	 }
}

type = (depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node { type_with(depth, 0, #False()) }

arrow = (depth : Int, start : #Token) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	input = keys(depth, "type", #False())
	needs = @if(take("<-"), {
		expect("(")
		comma(")", () {
			more = take("..")
			need = type(depth)
			@if(more, #Node(..need, rest = "positions"), need)
		})
	}, arrays.of())
	expect("->")
	output = type_with(depth, 0, #True())
	#Node(..binary("arrow", start, input, output), needs = needs)
}

type_with = (outer : Int, minimum : Int, result : Bool) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	depth = enter(outer)
	params = parameters()
	start = peek()
	function = starts_function(position(), #True())
	body = start.text
		|> (_ ? function) { arrow(depth, start) }
		 & ("(") { keys(depth, "type", #False()) }
		 & ("{") {
			expect("{")
			value = type(depth)
			expect("}")
			value
		 }
		 & (_ ? literal()) { constant() }
		 & ("~") {
			expect("~")
			unary("insert", start, postfix(depth))
		 }
		 & (_) {
			t = type_name()
			node("named", t, t.text)
		 }
	first = @if(is("["), apply(body, start, arguments(depth)), body)
	more = (left : #Node) -> #Node {
		op = peek()
		prec = op.text |> ("|") { 1 } & (_ : "&" | "-") { 2 } & (_) { 0 }
		@if(prec <= minimum || { result && op.text == "&" }, left, {
			@if(op.text == "&" && function && not(starts_function(position() + 1, #True())), fail("3.5", op.at, "Expected another function type after '&'."), ())
			_ = next()
			right = type_with(depth, prec, result)
			form = op.text |> ("|") { "choice" } & ("-") { "except" } & (_) { "both" }
			more(binary(form, op, left, right))
		})
	}
	value = more(first)
	generic(value, params)
}

pattern = (depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	peek()
	|> (_ ? is("(")) { keys(depth, "pattern", #False()) }
	 & (_ ? literal()) { constant() }
	 & (t ? t.kind == "type" || qualified()) {
		tag = type_name()
		#Node(..keys(depth, "pattern", #False()), name = tag.text, token = tag)
	 }
	 & (t ? take("~")) { unary("insert", t, postfix(depth)) }
	 & (_) {
		t = name(ignore = #True())
		annotation = @if(take(":"), #Some(type(depth)), #None())
		#Node(..node("var", t, t.text), annotation = annotation)
	 }
}

Mode = "expression" | "pattern" | "type"

// In a pattern, only labels can follow a rest of positions. A rest of labels must be last.
// The same prefix in an expression is a spread and has neither restriction.
#Keys = (items = List[#Node], labels = List[String], positions = Bool, others = Bool)

rest_kind = (mode : Mode) <- (_ : #Reader) -> Rest {
	mode
	|> ("expression") { "positions" }
	 & (_ ? take("=")) { "labels" }
	 & (_ ? is(",") || is(")") || is("?")) { "others" }
	 & (_) { "positions" }
}

key = (depth : Int, mode : Mode, before : #Keys) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Keys {
	start = peek()
	rest = @if(take(".."), rest_kind(mode), "single")
	named = rest == "single" && start.kind == "name"
	label = named && peek(1).text == "="
	parameter = named && mode == "type" && peek(1).text == ":"
	@if(label || parameter, {
		_ = next()
		_ = next()
		@if(label && lists.contains(before.labels, start.text), fail("3.8", start.at, "Repeated label '" <> start.text <> "'."), ())
	}, ())
	spread = rest != "single" && mode != "expression"
	@if(spread, {
		@if(mode == "pattern" && { before.others || { before.positions && rest != "labels" } }, fail("3.8", start.at, "Repeated rest pattern."), ())
	}, {
		@if(before.others || { mode == "pattern" && before.positions && not(label) }, fail("3.8", start.at, "Misplaced item after '..'."), ())
	})
	value = mode
		|> (_ ? rest == "others") { node("var", start, "_") }
		 & ("type") { type(depth) }
		 & ("pattern") { pattern(depth) }
		 & ("expression") { expression(depth, 0) }
	fallback = @if(mode != "expression" && take("="), {
		@if(mode == "pattern", #Some(expression(depth, 0)), {
			expect("_")
			#Some(node("var", start, "_"))
		})
	}, value.fallback)
	spelling = @if(label || parameter, #Spelling(..value.spelling, key = #Some(start.at)), value.spelling)
	item = #Node(..value, spelling = spelling, label = @if(label, start.text, ""), parameter = @if(parameter, start.text, ""), rest = rest, fallback = fallback)
	#Keys(
		items     = #Cons(item, before.items),
		labels    = @if(label, #Cons(start.text, before.labels), before.labels),
		positions = before.positions || spread,
		others    = @if(spread, rest != "positions", before.others),
	)
}

keys = (outer : Int, mode : Mode, branch : Bool) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	depth = enter(outer)
	start = peek()
	expect("(")
	more = (before : #Keys) -> List[#Node] {
		@if(is(")") || { branch && is("?") }, before.items, {
			after = key(depth, mode, before)
			@if(take(","), more(after), after.items)
		})
	}
	items = more(#Keys(items = #Nil(), labels = #Nil(), positions = #False(), others = #False()))
	guard = @if(branch && take("?"), #Some(expression(depth, 0)), #None())
	expect(")")
	#Node(..node("keys", start, parts = lists.to_array(lists.reverse(items))), guard = guard)
}

service = (depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	t = name(ignore = #True())
	expect(":")
	#Node(..node("var", t, t.text), annotation = #Some(type(depth)))
}

function = (depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	start = peek()
	params = parameters()
	branches = (before : List[#Node]) -> List[#Node] {
		t = peek()
		input = keys(depth, "pattern", #True())
		needs = @if(take("<-"), {
			expect("(")
			comma(")", () { service(depth) })
		}, arrays.of())
		result = @if(take("->"), #Some(type_with(depth, 0, #True())), #None())
		body = block(depth, "block")
		branch = #Node(..binary("branch", t, input, body), needs = needs, annotation = result)
		all = #Cons(branch, before)
		@if(take("&"), branches(all), lists.reverse(all))
	}
	generic(node("function", start, parts = lists.to_array(branches(#Nil()))), params)
}

macro = (t : #Token, depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	first = name().text
	full = @if(take("."), first <> "." <> name().text, first)
	types = @if(is("["), arguments(depth), arrays.of())
	args = keys(depth, "expression", #False())
	#Node(..unary("macro", t, args), name = full, arguments = types)
}

primary = (depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	t = peek()
	t.text
	|> (_ ? literal()) { constant() }
	 & (_ ? is("[") || starts_function(position(), #False())) { function(depth) }
	 & ("(") { keys(depth, "expression", #False()) }
	 & ("{") { block(depth, "block") }
	 & ("@") { macro(next(), depth) }
	 & ("`") {
		_ = next()
		unary("quote", t, primary(enter(depth)))
	 }
	 & ("~") {
		_ = next()
		unary("insert", t, postfix(depth))
	 }
	 & (_) {
		value = name(type = #True(), ignore = #True())
		node("var", value, value.text)
	 }
}

postfix = (outer : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	depth = enter(outer)
	more = (left : #Node) -> #Node {
		t = peek()
		t.text
		|> (".") {
			_ = next()
			key = next()
			key.kind
			|> (_ : "name" | "type" | "int") { more(unary("get", key, left)) }
			 & (_) { fail("3.5", key.at, "Expected a key.") }
		}
		 & (_ ? t.at.line != peek(-1).at.line) { left }
		 & ("(") { more(binary("call", t, left, keys(depth, "expression", #False()))) }
		 & ("[") { more(#Node(..left, arguments = arrays.append(left.arguments, arguments(depth)))) }
		 & (_) { left }
	}
	more(primary(depth))
}

precedence : (String) -> Int =
	  ("<-") { 1 }
	& ("|>") { 2 }
	& ("||") { 3 }
	& ("&&") { 4 }
	& (_ : "==" | "!=" | "<" | ">" | "<=" | ">=") { 5 }
	& ("<>") { 6 }
	& (_ : "+" | "-") { 7 }
	& (_ : "*" | "/" | "%") { 8 }
	& (_) { 0 }

// A pipe supplies the first argument of a call, preserving the positions of written arguments [3.9].
pipe = (op : #Token, value : #Node, right : #Node) -> #Node {
	call = @if(right.form == "call", right, binary("call", op, right, node("keys", op)))
	args = part(call, 1)
	all = #Node(..args, parts = arrays.append(arrays.of(value), args.parts))
	#Node(..call, parts = arrays.of(part(call, 0), all))
}

expression = (outer : Int, minimum : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	depth = enter(outer)
	negative = is("-") && peek(1).kind != "int" && peek(1).kind != "float"
	first = @if(negative, {
		op = next()
		#Node(..unary("op", op, expression(depth, 8)), name = "negate")
	}, postfix(depth))
	more = (left : #Node, compared : Bool) -> #Node {
		prec = precedence(peek().text)
		@if(prec <= minimum, left, {
			op = next()
			@if(prec == 5 && compared, fail("3.5", op.at, "Comparisons do not chain."), ())
			right = @if(prec <= 2, postfix(depth), expression(depth, prec))
			value = prec
				|> (1) { binary("provide", op, left, right) }
				 & (2) { pipe(op, left, right) }
				 & (_) { binary("op", op, left, right) }
			more(value, compared || prec == 5)
		})
	}
	more(first, #False())
}

binding = (t : #Token) <- (_ : #Reader) -> Bool {
	start = position()
	index = t.text
		|> ("~") { start + 2 }
		 & (_ ? qualified()) { start + 3 }
		 & (_ ? t.kind == "type") { start + 1 }
		 & (_) { start }
	open = token(index)
	after = open.text
		|> ("(") { open.close + 1 }
		 & (_ ? index == start) { index + @if(is("-"), 2, 1) }
		 & (_) { index }
	token(after).text == "=" || peek(1).text == ":"
}

statement = (depth : Int) <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	t = peek()
	t.kind
	|> ("type" ? peek(1).text == "=") {
		_ = next()
		expect("=")
		unary("define", t, type(depth))
	}
	 & (_ ? binding(t)) {
		target = pattern(depth)
		expect("=")
		binary("bind", t, target, expression(depth, 0))
	 }
	 & (_) { expression(depth, 0) }
}

block = (depth : Int, mode : "block" | "file" | "statements") <- (_ : #Reader, _ : #Fail[#Fault]) -> #Node {
	start = peek()
	closing = @if(mode == "block", "}", "")
	@if(mode == "block", expect("{"), ())
	more = (before : List[#Node]) -> List[#Node] {
		separators()
		@if(is(closing), before, {
			s = statement(depth)
			@if(mode == "file" && s.form != "bind" && s.form != "define" && s.form != "macro", fail("3.12", s.token.at, "Expected a top-level definition."), ())
			items = #Cons(s, before)
			@if(take(";"), more(items), items)
		})
	}
	items = more(#Nil())
	@if(mode == "block", {
		expect("}")
		items
		|> (#Cons(s, _) ? s.form != "bind" && s.form != "define") { () }
		 & (_) { fail("3.12", start.at, "A block must end with an expression.") }
	}, {
		@if(is(""), (), fail("3.4", peek().at, "Expected a statement separator."))
	})
	node("block", start, parts = lists.to_array(lists.reverse(items)))
}
