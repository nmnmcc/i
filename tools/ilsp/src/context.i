// SPDX-License-Identifier: GPL-3.0-or-later

// Recover the word, receiver and enclosing call from partial tokens.
// A cursor may be in an incomplete expression with no checked syntax.

(
	(#Bindings) = compiler/bindings,
	(#Place) = compiler/core,
	compiler/inference,
	(#Node, part) = compiler/syntax,
	(#Token) = compiler/tokens,
	(field, keys, named) = compiler/types,
	(inferred, known, none) = compiler/typing,
	(#File, #Index, #Span, compare, line, move, span) = ilsp/sources,
	ilsp/symbols,
)

(
	#Context(..),
	at,
	token,
	in_scope,
	visible,
)

// A #Context includes one argument placeholder for the cursor.
#Context = (
	file      = #File,
	index     = #Index,
	cursor    = #Place,
	word      = #Span,
	prefix    = String,
	prose     = Bool,
	type      = Bool,
	before    = Int,
	callee    = String,
	functions = Array[#Node],
	arguments = #Node,
)

// token treats both boundaries of a file as the end of the input.
token = (f : #File, i : Int) -> #Token {
	arrays.get(f.tokens, i)
	|> (#Some(t)) { t }
	 & (#None()) { #Token(kind = "end", text = "", at = sources.end(f), close = 0) }
}

prose = (s : String) -> Bool {
	read = (i : Int, quoted : Bool) -> Bool {
		@if(i >= strings.length(s), quoted, {
			strings.code_at(s, i)
			|> (47 ? not(quoted) && strings.slice(s, i, 2) == "//") { #True() }
			 & (34) { read(i + 1, not(quoted)) }
			 & (92 ? quoted) { read(i + 2, quoted) }
			 & (_) { read(i + 1, quoted) }
		})
	}
	read(0, #False())
}

identifier = (text : String, i : Int) -> Bool {
	i >= 0 && i < strings.length(text) && strings.contains("_#ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", strings.slice(text, i, 1))
}

word = (s : String, p : #Place) -> (#Span, String) {
	left = (i : Int) -> Int { @if(identifier(s, i - 1), left(i - 1), i) }
	right = (i : Int) -> Int { @if(identifier(s, i), right(i + 1), i) }
	pos = p.column - 1
	start = left(pos)
	(span(move(p, start - pos), right(pos) - start), strings.slice(s, start, pos - start))
}

// in_scope accounts for a function whose declaration follows a use.
in_scope = (c : #Context, target : #Node) <- (defs : #Bindings) -> Bool {
	at = target.token.at
	defs.definitions.find(target.id)
	|> (#Some(b) ? b.owner != 0) {
		fn = options.default_value(b.value, none).form == "function"
		start = maps.get_or(c.index.owners, b.owner, at)
		visible = (i : Int) -> Bool {
			arrays.get(c.file.tokens, i)
			|> (#None()) { #True() }
			 & (#Some(t) ? t.text == "{" && t.close > i && compare(t.at, start) >= 0 && compare(at, token(c.file, t.close).at) <= 0) {
				compare(c.cursor, token(c.file, t.close).at) <= 0
			 }
			 & (_) { visible(i + 1) }
		}
		{ fn || compare(at, c.cursor) <= 0 } && compare(start, c.cursor) <= 0 && visible(0)
	}
	 & (_) { #True() }
}

// visible prefers the nearest declaration in scope.
visible = (c : #Context, name : String) -> #Node {
	find = (i : Int) -> #Node {
		arrays.get(c.index.uses, i)
		|> (#None()) { symbols.local(c.file.module, name) }
		 & (#Some(u) ? u.declaration && u.name == name && u.kind != "property" && known(u.target) && in_scope(c, u.target)) { u.target }
		 & (_) { find(i - 1) }
	}
	find(arrays.length(c.index.uses) - 1)
}

// Skip an explicit type argument list before the call.
callee = (f : #File, open : Int) -> Int {
	left = (i : Int) -> Int { @if(i < 0 || token(f, i).close == open - 1, i - 1, left(i - 1)) }
	i = @if(token(f, open - 1).text == "]", left(open - 2), open - 1)
	kind = token(f, i).kind
	@if(kind == "type" || kind == "name", i, -1)
}

arrows = (type : #Node) -> Array[#Node] {
	fn = symbols.expand(type)
	fn.form
	|> (_ : "both" | "choice") { arrays.flat_map(fn.parts, arrows) }
	 & ("arrow") { arrays.of(fn) }
	 & (_) { arrays.of() }
}

functions = (c : #Context, name : #Token, at : #Place) <- (defs : #Bindings) -> Array[#Node] {
	called = arrays.find(c.index.calls, (x) { x.token.at == at && known(inferred(part(x, 0))) })
	called
	|> (#Some(call)) { arrows(inferred(part(call, 0))) }
	 & (#None()) {
		target = sources.lookup(c.index, name.at)
			|> (#Some(u) ? known(u.target)) { u.target }
			 & (_) { visible(c, name.text) }
		defs.definitions.find(target.id)
		|> (#Some(b) ? b.constructor != 0) { arrays.of(inference.constructor(target)) }
		 & (_) { arrows(symbols.type_of(target)) }
	 }
}

arguments = (c : #Context, fn : Int, open : Int) -> #Node {
	f = c.file
	start = @if(token(f, fn - 1).text == ".", fn - 2, fn)
	items = coroutines.collect((emit : (#Node) -> ()) {
		@if(token(f, start - 1).text == "|>", emit(named("?")), ())
		argument = (i : Int, stop : Int) {
			label = @if(i + 1 < stop && token(f, i + 1).text == "=", token(f, i).text, "")
			emit(field(named("?"), label))
		}
		next = (i : Int, first : Int) -> () {
			@if(i > c.before, argument(first, i), {
				t = token(f, i)
				t.text
				|> (",") {
					argument(first, i)
					next(i + 1, i + 1)
				}
				 & (_) { next(math.max(t.close, i) + 1, first) }
			})
		}
		next(open + 1, open + 1)
	})
	keys(items)
}

// at finds the innermost call and the completed arguments before the cursor.
at = (f : #File, index : #Index, p : #Place) -> #Context {
	s = line(f, p.line)
	(area, prefix) = word(s, p)
	inside = prose(strings.take(s, p.column - 1))
	preceding = (i : Int, fn : Int, open : Int) -> (Int, Int, Int) {
		arrays.get(f.tokens, i)
		|> (#Some(t) ? compare(t.at, area.start) < 0 && t.kind != "end") {
			candidate = t.text == "(" && t.close > i && compare(token(f, t.close).at, p) >= 0
			name = @if(candidate, callee(f, i), -1)
			@if(name >= 0, preceding(i + 1, name, i), preceding(i + 1, fn, open))
		}
		 & (_) { (i - 1, fn, open) }
	}
	(before, fn, open) = @if(inside, (-1, -1, -1), preceding(0, -1, -1))
	prev = token(f, before).text
	type = arrays.contains(arrays.of(":", "->", "|", "["), prev) || { prev == "=" && token(f, before - 1).kind == "type" }
	c = #Context(file = f, index = index, cursor = p, word = area, prefix = prefix, prose = inside, type = type, before = before, callee = "", functions = arrays.of(), arguments = keys())
	@if(open < 0, c, {
		name = token(f, fn)
		#Context(..c, callee = name.text, functions = functions(c, name, token(f, open).at), arguments = arguments(c, fn, open))
	})
}
