// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Documents of GraphQL as data: the operations and fragments of the edition of September 2025. What describes types is
// not a part of a request, and is refused.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/states,
	(if, not) = std/core,
	(#Null, Json) = std/data/json,
	(#Match) = std/data/regex,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Ok) = std/results,
)

(
	#Document(..),
	#Operation(..),
	Kind,
	#Fragment(..),
	#Variable(..),
	Selection,
	#Field(..),
	#Spread(..),
	#Inline(..),
	#Argument(..),
	#Directive(..),
	Type,
	#Name(..),
	#List(..),
	#Required(..),
	Value,
	#Use(..),
	#Literal(..),
	#Constant(..),
	#Items(..),
	#Members(..),
	#InvalidDocument(..),
	parse,
	parse_type,
	place_in,
	type_text,
	value_text,
)

// Each part has 'at', the index in the text at which it starts.
#Document = (operations = Array[#Operation], fragments = Array[#Fragment])

Kind = "query" | "mutation" | "subscription"

#Operation = (
	kind       = Kind,
	name       = Option[String],
	variables  = Array[#Variable],
	directives = Array[#Directive],
	selections = Array[Selection],
	at         = Int,
)

#Fragment = (name = String, on = String, directives = Array[#Directive], selections = Array[Selection], at = Int)

#Variable = (name = String, type = Type, default = Option[Value], directives = Array[#Directive], at = Int)

Selection = #Field | #Spread | #Inline

// 'key' is the name that the field has in the answer. One without '{ }' is a leaf, which differs from one that selects
// nothing.
#Field = (
	key        = String,
	name       = String,
	arguments  = Array[#Argument],
	directives = Array[#Directive],
	is_leaf    = Bool,
	selections = Array[Selection],
	at         = Int,
)

#Spread = (name = String, directives = Array[#Directive], at = Int)

#Inline = (on = Option[String], directives = Array[#Directive], selections = Array[Selection], at = Int)

#Argument = (name = String, value = Value, at = Int)

#Directive = (name = String, arguments = Array[#Argument], at = Int)

// A type as a variable names it. One that is not required can be null.
Type = #Name | #List | #Required

#Name = (String)

#List = (Type)

#Required = (Type)

// A value as it is written: the use of a variable, a text, a number, a boolean, or null, a name that is a constant of an
// enumeration, several values, or members.
Value = #Use | #Literal | #Constant | #Items | #Members

#Use = (String)

#Literal = (Json)

#Constant = (String)

#Items = (Array[Value])

#Members = (Array[(String, Value)])

// What is wrong with the text of a document.
#InvalidDocument = (message = String, at = Int)

// ---- Tokens ----

#Token = (kind = "name" | "number" | "text" | "mark" | "end", text = String, at = Int)

// What is ignored, a name, a number, a text in three quotes, a text in one, a mark, and anything else.
token_pattern = strings.join(arrays.of(
	"((?:[\\uFEFF\\t ,\\r\\n]|#[^\\r\\n]*)+)",
	"([_A-Za-z][_0-9A-Za-z]*)",
	"(-?(?:0|[1-9][0-9]*)(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?(?![0-9A-Za-z_.]))",
	"\"\"\"((?:\\\\\"\"\"|(?!\"\"\")[\\s\\S])*)\"\"\"",
	"(\"(?:[^\"\\\\\\r\\n]|\\\\.)+\"|\"\"(?!\"))",
	"(\\.\\.\\.|[!$&():=@\\[\\]{}|])",
	"([\\s\\S])",
), "|")

// The most characters and tokens that a document can have, so that a request cannot keep a server busy with reading it.
most_characters = 1048576

most_tokens = 15000

tokens_of = (source : String) -> Array[#Token] {
	@if(strings.length(source) > most_characters, refuse("The document is too long.", most_characters), ())
	// What is ignored is one match, so that at most every other match is no token.
	found = arrays.choose(regex.find_all(source, token_pattern, limit = 2 * most_tokens + 2), (#Match(text, index, groups)) -> Option[#Token] {
		has = (group : Int) -> Bool { arrays.at(groups, group) != "" }
		token = (kind : "name" | "number" | "text" | "mark", text : String) -> Option[#Token] {
			#Some(#Token(kind = kind, text = text, at = index))
		}
		@if(has(0), #None(), @if(has(1), token("name", text), @if(has(5), token("mark", text), @if(
			has(2),
			token("number", text),
			@if(
				has(4),
				token("text", unescaped(text, index)),
				@if(
					strings.starts_with(text, "\"\"\""),
					token("text", block_text(arrays.at(groups, 3))),
					refuse(@if(
						text == "\"",
						"This text does not end.",
						"'" <> text <> "' is not expected here.",
					), index),
				),
			),
		))))
	})
	@if(arrays.length(found) > most_tokens, refuse("The document has too many parts.", arrays.at(found, most_tokens).at), ())
	arrays.append(found, arrays.of(#Token(kind = "end", text = "", at = strings.length(source))))
}

refuse = (message : String, at : Int) { raise(#InvalidDocument(message = message, at = at)) }

// The text that a text in quotes stands for. Its escape sequences are those of JSON, and "\\u{1F600}".
unescaped = (written : String, at : Int) -> String {
	wrong = () { refuse("This text has an escape sequence that is not one.", at) }
	in_json = regex.replace_with(
		written,
		"\\\\u\\{0*([0-9A-Fa-f]{1,8})\\}|(?:[^\\\\\\x00-\\x1F]|\\\\[^u]|\\\\u[0-9A-Fa-f])+|\\\\u|([\\x00-\\x1F]+)",
		(#Match(text, groups, ..)) -> String {
			code = arrays.at(groups, 0)
			control = arrays.at(groups, 1)
			meant = @if(code == "", control, character(code) |> (#Some(found)) { found } & (#None()) { wrong() })
			@if(meant == "", text, content_of(json.stringify(meant)))
		},
	)
	catch(() { json.parse(in_json) }) |> (#Ok(text : String)) { text } & (_) { wrong() }
}

// What is between the quotes.
content_of = (quoted : String) -> String { strings.slice(quoted, 1, strings.length(quoted) - 2) }

// The character with this code, whose digits are hexadecimal.
character = (digits : String) -> Option[String] {
	code = arrays.fold(strings.chars(strings.to_lower(digits)), 0, (sum : Int, digit : String) -> Int {
		16 * sum + options.or_panic(strings.index_of("0123456789abcdef", digit))
	})
	@if(
		code > 1114111 || code >= 55296 && code <= 57343,
		#None(),
		#Some(strings.from_codes(@if(
			code < 65536,
			arrays.of(code),
			arrays.of(55296 + { code - 65536 } / 1024, 56320 + { code - 65536 } % 1024),
		))),
	)
}

// The text of a text in three quotes: without the empty lines around it, and without the space that all lines but the
// first one begin with.
block_text = (written : String) -> String {
	lines = regex.split(strings.replace(written, "\\\"\"\"", "\"\"\""), "\r\n|\n|\r")
	indent = (line : String) -> Int { strings.length(line) - strings.length(regex.replace(line, "^[\t ]+", "")) }
	is_blank = (line : String) -> Bool { indent(line) == strings.length(line) }
	common = arrays.min(arrays.map(arrays.filter(arrays.skip(lines, 1), (line : String) -> Bool { not(is_blank(line)) }), indent))
		|> options.default_value(0)
	moved = arrays.map_indexed(lines, (index : Int, line : String) -> String { @if(index == 0, line, strings.skip(line, common)) })
	kept = arrays.skip_while(moved, is_blank)
	filled = arrays.fold_back(kept, 0, (count : Int, line : String) -> Int { @if(count > 0 || not(is_blank(line)), count + 1, 0) })
	strings.join(arrays.take(kept, filled), "\n")
}

// ---- Reading ----

// The most levels of selections, values, or types within each other.
most_levels = 100

// Reads the tokens from left to right.
#Reader = (peek = () -> #Token, next = () -> #Token)

unexpected = (token : #Token) {
	refuse(@if(token.kind == "end", "The document ends too early.", "'" <> token.text <> "' is not expected here."), token.at)
}

is_mark = (token : #Token, text : String) -> Bool { token.kind == "mark" && token.text == text }

// Takes a mark if it comes next.
takes = (reader : #Reader, text : String) -> Bool {
	@if(is_mark(reader.peek(), text), {
		_ = reader.next()
		#True()
	}, #False())
}

expect = (reader : #Reader, text : String) -> () {
	token = reader.next()
	@if(is_mark(token, text), (), unexpected(token))
}

name = (reader : #Reader) -> String {
	token = reader.next()
	@if(token.kind == "name", token.text, unexpected(token))
}

// What 'read' reads until the mark that ends it, which needs one at least.
until = [A, N](reader : #Reader, end : String, read : () <- (..N) -> A) -> Array[A] {
	coroutines.collect((yield : (A) -> ()) {
		rest = () -> () {
			yield(read())
			@if(takes(reader, end), (), rest())
		}
		rest()
	})
}

parse = (source : String) -> #Document {
	reading(source, (reader : #Reader) -> #Document {
		definitions = (found : #Document) -> #Document {
			@if(reader.peek().kind == "end", found, definitions(definition(reader, found)))
		}
		found = definitions(#Document(operations = arrays.of(), fragments = arrays.of()))
		@if(arrays.is_empty(found.operations) && arrays.is_empty(found.fragments), unexpected(reader.peek()), ())
		found
	})
}

// The type that a text such as "[Book!]!" names.
parse_type = (source : String) -> Type {
	reading(source, (reader : #Reader) -> Type {
		found = type(reader, 0)
		@if(reader.peek().kind == "end", found, unexpected(reader.peek()))
	})
}

reading = [A, N](source : String, read : (#Reader) <- (..N) -> A) -> A {
	tokens = tokens_of(source)
	states.cell(0, (place : () -> Int, move : (Int) -> (), _ : ((Int) -> Int) -> Int) -> A {
		read(#Reader(
			peek = () -> #Token { arrays.at(tokens, place()) },
			next = () -> #Token {
				token = arrays.at(tokens, place())
				@if(token.kind == "end", (), move(place() + 1))
				token
			},
		))
	})
}

// The document with the definition that comes next.
definition = (reader : #Reader, found : #Document) -> #Document {
	// A description is for those who read the document.
	described = reader.peek().kind == "text"
	@if(described, {
		_ = reader.next()
		()
	}, ())
	token = reader.peek()
	with_operation = (operation : #Operation) -> #Document {
		#Document(..found, operations = arrays.append(found.operations, arrays.of(operation)))
	}
	@if(is_mark(token, "{") && not(described), with_operation(#Operation(
		kind       = "query",
		name       = #None(),
		variables  = arrays.of(),
		directives = arrays.of(),
		selections = selections(reader, 0),
		at         = token.at,
	)), @if(token.kind != "name", unexpected(token), {
		word = name(reader)
		word
		|> (kind : Kind) { with_operation(operation(reader, kind, token.at)) }
		 & ("fragment") { #Document(..found, fragments = arrays.append(found.fragments, arrays.of(fragment(reader, token.at)))) }
		 & (_) { unexpected(token) }
	}))
}

operation = (reader : #Reader, kind : Kind, at : Int) -> #Operation {
	own = @if(reader.peek().kind == "name", #Some(name(reader)), #None())
	variables = @if(takes(reader, "("), until(reader, ")", () -> #Variable { variable(reader) }), arrays.of())
	applied = directives(reader)
	#Operation(
		kind       = kind,
		name       = own,
		variables  = variables,
		directives = applied,
		selections = selections(reader, 0),
		at         = at,
	)
}

fragment = (reader : #Reader, at : Int) -> #Fragment {
	token = reader.peek()
	own = name(reader)
	@if(own == "on", unexpected(token), ())
	on = condition(reader)
	applied = directives(reader)
	#Fragment(name = own, on = on, directives = applied, selections = selections(reader, 0), at = at)
}

// The type of which a fragment is.
condition = (reader : #Reader) -> String {
	token = reader.peek()
	@if(name(reader) == "on", name(reader), unexpected(token))
}

variable = (reader : #Reader) -> #Variable {
	@if(reader.peek().kind == "text", {
		_ = reader.next()
		()
	}, ())
	at = reader.peek().at
	expect(reader, "$")
	own = name(reader)
	expect(reader, ":")
	wanted = type(reader, 0)
	default = @if(takes(reader, "="), #Some(value(reader, 0, #True())), #None())
	#Variable(name = own, type = wanted, default = default, directives = directives(reader, #True()), at = at)
}

type = (reader : #Reader, level : Int) -> Type {
	deeper(reader, level)
	found = @if(takes(reader, "["), {
		element = type(reader, level + 1)
		expect(reader, "]")
		#List(element)
	}, #Name(name(reader)))
	@if(takes(reader, "!"), #Required(found), found)
}

deeper = (reader : #Reader, level : Int) -> () {
	@if(level > most_levels, refuse("The document has too many levels.", reader.peek().at), ())
}

directives = (reader : #Reader, is_constant : Bool = #False()) -> Array[#Directive] {
	at = reader.peek().at
	@if(takes(reader, "@"), {
		own = name(reader)
		found = #Directive(name = own, arguments = arguments(reader, is_constant), at = at)
		arrays.append(arrays.of(found), directives(reader, is_constant))
	}, arrays.of())
}

arguments = (reader : #Reader, is_constant : Bool) -> Array[#Argument] {
	@if(takes(reader, "("), until(reader, ")", () -> #Argument {
		at = reader.peek().at
		own = name(reader)
		expect(reader, ":")
		#Argument(name = own, value = value(reader, 0, is_constant), at = at)
	}), arrays.of())
}

selections = (reader : #Reader, level : Int) -> Array[Selection] {
	deeper(reader, level)
	expect(reader, "{")
	@if(takes(reader, "}"), arrays.of(), until(reader, "}", () -> Selection {
		at = reader.peek().at
		@if(takes(reader, "..."), spread(reader, level, at), field(reader, level, at))
	}))
}

spread = (reader : #Reader, level : Int, at : Int) -> Selection {
	token = reader.peek()
	@if(
		token.kind == "name" && token.text != "on",
		{
			own = name(reader)
			#Spread(name = own, directives = directives(reader), at = at)
		},
		{
			on = @if(token.kind == "name", #Some(condition(reader)), #None())
			found = directives(reader)
			#Inline(on = on, directives = found, selections = selections(reader, level + 1), at = at)
		},
	)
}

field = (reader : #Reader, level : Int, at : Int) -> #Field {
	key = name(reader)
	own = @if(takes(reader, ":"), name(reader), key)
	given = arguments(reader, #False())
	applied = directives(reader)
	is_leaf = not(is_mark(reader.peek(), "{"))
	#Field(
		key        = key,
		name       = own,
		arguments  = given,
		directives = applied,
		is_leaf    = is_leaf,
		selections = @if(is_leaf, arrays.of(), selections(reader, level + 1)),
		at         = at,
	)
}

// A value. One that is constant has no variables.
value = (reader : #Reader, level : Int, is_constant : Bool) -> Value {
	deeper(reader, level)
	token = reader.next()
	(token.kind, token.text)
	|> (("text", text)) { #Literal(text) }
	 & (("number", text)) { #Literal(number(text, token.at)) }
	 & (("name", "true")) { #Literal(#True()) }
	 & (("name", "false")) { #Literal(#False()) }
	 & (("name", "null")) { #Literal(#Null()) }
	 & (("name", text)) { #Constant(text) }
	 & (("mark", "$")) { @if(is_constant, unexpected(token), #Use(name(reader))) }
	 & (("mark", "[")) {
		@if(takes(reader, "]"), #Items(arrays.of()), #Items(until(reader, "]", () -> Value { value(reader, level + 1, is_constant) })))
	 }
	 & (("mark", "{")) {
		@if(takes(reader, "}"), #Members(arrays.of()), #Members(until(reader, "}", () -> (String, Value) {
			own = name(reader)
			expect(reader, ":")
			(own, value(reader, level + 1, is_constant))
		})))
	 }
	 & (_) { unexpected(token) }
}

// An integer that is too large for an 'Int' is a number with a fraction, as in JSON.
number = (text : String, at : Int) -> Json {
	is_whole = not(regex.is_match(text, "[.eE]"))
	(@if(is_whole, strings.parse_int(text), #None()), strings.parse_float(text))
	|> ((#Some(whole), _)) { whole }
	 & ((#None(), #Some(number))) { number }
	 & (_) { refuse("'" <> text <> "' is not a number.", at) }
}

// ---- Writing ----

// The line and the column of an index in a text, both from 1.
place_in = (source : String, at : Int) -> (Int, Int) {
	lines = regex.split(strings.take(source, at), "\r\n|\n|\r")
	(arrays.length(lines), strings.length(arrays.at(lines, arrays.length(lines) - 1)) + 1)
}

type_text = (type : Type) -> String {
	type
	|> (#Name(name)) { name }
	 & (#List(element)) { "[" <> type_text(element) <> "]" }
	 & (#Required(inner)) { type_text(inner) <> "!" }
}

value_text = (value : Value) -> String {
	value
	|> (#Use(name)) { "$" <> name }
	 & (#Literal(found)) { json.stringify(found) }
	 & (#Constant(name)) { name }
	 & (#Items(items)) { "[" <> strings.join(arrays.map(items, value_text), ", ") <> "]" }
	 & (#Members(members)) {
		"{" <> strings.join(arrays.map(members, ((name : String, value : Value)) -> String { name <> ": " <> value_text(value) }), ", ") <> "}"
	 }
}
