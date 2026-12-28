// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Documents of GraphQL as data: the operations and fragments of the edition of September 2025. What describes types is
// not a part of a request, and is refused.
//
// Not for other packages: import 'std/rpc/graphql'.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	std/concurrency/states,
	(if, not) = std/core,
	(Json) = std/data/json,
	std/data/regex,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Ok) = std/results,
)

(
	#Document(..),
	Kind,
	#Operation(..),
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

// A #Document is what a text of GraphQL asks. Each of its parts has 'at', the index in the text at which it starts.
#Document = (operations = Array[#Operation], fragments = Array[#Fragment])

// Kind is what an operation does, as it is written before it.
Kind = "query" | "mutation" | "subscription"

// An #Operation is one operation of a document: what it does, its name if it has one, and what it asks for.
#Operation = (
	kind       = Kind,
	name       = Option[String],
	variables  = Array[#Variable],
	directives = Array[#Directive],
	selections = Array[Selection],
	at         = Int,
)

// A #Fragment is a named part of selections of the type 'on'.
#Fragment = (name = String, on = String, directives = Array[#Directive], selections = Array[Selection], at = Int)

// A #Variable is a variable that an operation declares.
#Variable = (name = String, type = Type, default = Option[Value], directives = Array[#Directive], at = Int)

// Selection is a part of a selection set: a field, a fragment that is named, or one in place.
Selection = #Field | #Spread | #Inline

// A #Field asks for a member. 'key' is the name that it has in the answer. One without '{ }' is a leaf, which differs
// from one that selects nothing.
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

// An #Argument is a value that is given to a field or a directive by its name.
#Argument = (name = String, value = Value, at = Int)

// A #Directive is a directive, such as '@include(if: $all)'.
#Directive = (name = String, arguments = Array[#Argument], at = Int)

// Type is a type as a variable names it. One that is not required can be null.
Type = #Name | #List | #Required

#Name = (String)

#List = (Type)

#Required = (Type)

// Value is a value as it is written: the use of a variable, a text, a number, a boolean, or null, a name that is a
// constant of an enumeration, several values, or members.
Value = #Use | #Literal | #Constant | #Items | #Members

#Use = (String)

#Literal = (Json)

#Constant = (String)

#Items = (Array[Value])

#Members = (Array[(String, Value)])

// #InvalidDocument says what is wrong with the text of a document.
#InvalidDocument = (message = String, at = Int)

// ---- Tokens ----

#Token = (kind = "name" | "number" | "text" | "mark" | "end", text = String, at = Int)

// token_pattern matches what is ignored, a name, a number, a text in three quotes, a text in one, a mark, and anything
// else.
token_pattern = strings.join(arrays.of(
	"((?:[\\uFEFF\\t ,\\r\\n]|#[^\\r\\n]*)+)",
	"([_A-Za-z][_0-9A-Za-z]*)",
	"(-?(?:0|[1-9][0-9]*)(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?(?![0-9A-Za-z_.]))",
	"\"\"\"((?:\\\\\"\"\"|(?!\"\"\")[\\s\\S])*)\"\"\"",
	"(\"(?:[^\"\\\\\\r\\n]|\\\\.)+\"|\"\"(?!\"))",
	"(\\.\\.\\.|[!$&():=@\\[\\]{}|])",
	"([\\s\\S])",
), "|")

// most_characters is the most characters that a document can have, so that a request cannot keep a server busy with
// reading it.
most_characters = 1048576

// most_tokens is the most tokens that a document can have, for the same reason.
most_tokens = 15000

tokens_of = (source : String) -> Array[#Token] {
	@if(strings.length(source) > most_characters, refuse("The document is too long.", most_characters), ())
	// What is ignored is one match, so that at most every other match is no token.
	matches = regex.find_all(source, token_pattern, matches = 2 * most_tokens + 2)
	tokens = arrays.choose(matches, (regex.#Match(text, index, groups)) -> Option[#Token] {
		token = (kind : "name" | "number" | "text" | "mark", text : String) -> Option[#Token] {
			#Some(#Token(kind = kind, text = text, at = index))
		}
		// The first part of the pattern that matched.
		arrays.find_index(groups, (group) { group != "" })
		|> (#Some(0)) { #None() }
		 & (#Some(1)) { token("name", text) }
		 & (#Some(2)) { token("number", text) }
		 & (#Some(4)) { token("text", unescaped(text, index)) }
		 & (#Some(5)) { token("mark", text) }
		 // The text in three quotes can be empty, in which case no part matched it.
		 & (_ ? strings.starts_with(text, "\"\"\"")) { token("text", block_text(arrays.at(groups, 3))) }
		 & (_) {
			refuse(@if(text == "\"", "This text does not end.", "'" <> text <> "' is not expected here."), index)
		 }
	})
	@if(arrays.length(tokens) > most_tokens, refuse("The document has too many parts.", arrays.at(tokens, most_tokens).at), ())
	arrays.append(tokens, arrays.of(#Token(kind = "end", text = "", at = strings.length(source))))
}

refuse = (message : String, index : Int) { raise(#InvalidDocument(message = message, at = index)) }

// unescaped returns the text that a text in quotes stands for. Its escape sequences are those of JSON, and
// "\\u{1F600}". 'index' is where it starts.
unescaped = (quoted : String, index : Int) -> String {
	wrong = () { refuse("This text has an escape sequence that is not one.", index) }
	in_json = regex.replace_with(
		quoted,
		"\\\\u\\{0*([0-9A-Fa-f]{1,8})\\}|(?:[^\\\\\\x00-\\x1F]|\\\\[^u]|\\\\u[0-9A-Fa-f])+|\\\\u|([\\x00-\\x1F]+)",
		(regex.#Match(text, groups, ..)) -> String {
			code = arrays.at(groups, 0)
			control = arrays.at(groups, 1)
			meant = @if(code == "", control, options.default_with(character(code), wrong))
			@if(meant == "", text, content_of(json.stringify(meant)))
		},
	)
	catch(() { json.parse(in_json) }) |> (#Ok(text : String)) { text } & (_) { wrong() }
}

// content_of returns what is between the quotes.
content_of = (quoted : String) -> String { strings.slice(quoted, 1, strings.length(quoted) - 2) }

// character returns the character whose code the hexadecimal digits write, if there is one.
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

// block_text returns the text of a text in three quotes, from what is between them: without the empty lines around it,
// and without the space that all lines but the first one begin with.
block_text = (content : String) -> String {
	lines = regex.split(strings.replace(content, "\\\"\"\"", "\"\"\""), "\r\n|\n|\r")
	indent = (line : String) -> Int { strings.length(line) - strings.length(regex.replace(line, "^[\t ]+", "")) }
	is_blank = (line : String) -> Bool { indent(line) == strings.length(line) }
	common = arrays.min(arrays.map(arrays.filter(arrays.skip(lines, 1), (line) { not(is_blank(line)) }), indent))
		|> options.default_value(0)
	moved = arrays.map_indexed(lines, (index, line) { @if(index == 0, line, strings.skip(line, common)) })
	kept = arrays.skip_while(moved, is_blank)
	filled = arrays.fold_back(kept, 0, (count : Int, line : String) -> Int { @if(count > 0 || not(is_blank(line)), count + 1, 0) })
	strings.join(arrays.take(kept, filled), "\n")
}

// ---- Reading ----

// most_levels is the most levels of selections, values, or types within each other.
most_levels = 100

// A #Reader reads the tokens from left to right.
#Reader = (peek = () -> #Token, next = () -> #Token)

unexpected = (token : #Token) {
	refuse(@if(token.kind == "end", "The document ends too early.", "'" <> token.text <> "' is not expected here."), token.at)
}

is_mark = (token : #Token, text : String) -> Bool { token.kind == "mark" && token.text == text }

// accept reads the mark if it comes next, and reports whether it did.
accept = (reader : #Reader, text : String) -> Bool {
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

// until returns what 'read' reads until the mark that ends it, of which it needs one at least.
until = [A, N](reader : #Reader, end : String, read : () <- (..N) -> A) -> Array[A] {
	coroutines.collect((yield : (A) -> ()) {
		rest = () -> () {
			yield(read())
			@if(accept(reader, end), (), rest())
		}
		rest()
	})
}

// parse returns the document that a text holds. It raises '#InvalidDocument' for what is not a request, such as a
// description of types, and for a document that is too long or nested too deeply.
parse = (source : String) -> #Document {
	reading(source, (reader : #Reader) -> #Document {
		definitions = coroutines.collect((emit : (#Operation | #Fragment) -> ()) {
			rest = () -> () {
				@if(reader.peek().kind == "end", (), {
					emit(definition(reader))
					rest()
				})
			}
			rest()
		})
		@if(arrays.is_empty(definitions), unexpected(reader.peek()), ())
		#Document(
			operations = arrays.choose(definitions, (operation : #Operation) { #Some(operation) } & (_ : #Fragment) { #None() }),
			fragments  = arrays.choose(definitions, (_ : #Operation) { #None() } & (fragment : #Fragment) { #Some(fragment) }),
		)
	})
}

// parse_type returns the type that a text such as "[Book!]!" names. It raises '#InvalidDocument' for a text that names
// none.
parse_type = (source : String) -> Type {
	reading(source, (reader : #Reader) -> Type {
		parsed = type(reader, level = 0)
		@if(reader.peek().kind == "end", parsed, unexpected(reader.peek()))
	})
}

// reading runs 'body' with a reader of the tokens of a text.
reading = [A, N](source : String, body : (#Reader) <- (..N) -> A) -> A {
	tokens = tokens_of(source)
	states.cell(0, (place : () -> Int, move : (Int) -> (), _ : ((Int) -> Int) -> Int) -> A {
		body(#Reader(
			peek = () -> #Token { arrays.at(tokens, place()) },
			next = () -> #Token {
				token = arrays.at(tokens, place())
				@if(token.kind == "end", (), move(place() + 1))
				token
			},
		))
	})
}

// definition reads the definition that comes next, an operation or a fragment.
definition = (reader : #Reader) -> #Operation | #Fragment {
	// A description is for those who read the document.
	described = reader.peek().kind == "text"
	@if(described, {
		_ = reader.next()
		()
	}, ())
	token = reader.peek()
	@if(is_mark(token, "{") && not(described), #Operation(
		kind       = "query",
		name       = #None(),
		variables  = arrays.of(),
		directives = arrays.of(),
		selections = selections(reader, level = 0),
		at         = token.at,
	), @if(token.kind != "name", unexpected(token), {
		name(reader)
		|> (kind : Kind) { operation(reader, kind, token.at) }
		 & ("fragment") { fragment(reader, token.at) }
		 & (_) { unexpected(token) }
	}))
}

operation = (reader : #Reader, kind : Kind, index : Int) -> #Operation {
	operation_name = @if(reader.peek().kind == "name", #Some(name(reader)), #None())
	variables = @if(accept(reader, "("), until(reader, ")", () -> #Variable { variable(reader) }), arrays.of())
	applied = directives(reader)
	#Operation(
		kind       = kind,
		name       = operation_name,
		variables  = variables,
		directives = applied,
		selections = selections(reader, level = 0),
		at         = index,
	)
}

fragment = (reader : #Reader, index : Int) -> #Fragment {
	token = reader.peek()
	fragment_name = name(reader)
	@if(fragment_name == "on", unexpected(token), ())
	on = condition(reader)
	applied = directives(reader)
	#Fragment(name = fragment_name, on = on, directives = applied, selections = selections(reader, level = 0), at = index)
}

// condition reads 'on' and the type of which a fragment is.
condition = (reader : #Reader) -> String {
	token = reader.peek()
	@if(name(reader) == "on", name(reader), unexpected(token))
}

variable = (reader : #Reader) -> #Variable {
	@if(reader.peek().kind == "text", {
		_ = reader.next()
		()
	}, ())
	index = reader.peek().at
	expect(reader, "$")
	variable_name = name(reader)
	expect(reader, ":")
	declared = type(reader, level = 0)
	default = @if(accept(reader, "="), #Some(value(reader, level = 0, is_constant = #True())), #None())
	applied = directives(reader, is_constant = #True())
	#Variable(name = variable_name, type = declared, default = default, directives = applied, at = index)
}

type = (reader : #Reader, level : Int) -> Type {
	deeper(reader, level)
	named = @if(accept(reader, "["), {
		element = type(reader, level + 1)
		expect(reader, "]")
		#List(element)
	}, #Name(name(reader)))
	@if(accept(reader, "!"), #Required(named), named)
}

deeper = (reader : #Reader, level : Int) -> () {
	@if(level > most_levels, refuse("The document has too many levels.", reader.peek().at), ())
}

directives = (reader : #Reader, is_constant : Bool = #False()) -> Array[#Directive] {
	coroutines.collect((emit : (#Directive) -> ()) {
		rest = () -> () {
			index = reader.peek().at
			@if(accept(reader, "@"), {
				directive_name = name(reader)
				emit(#Directive(name = directive_name, arguments = arguments(reader, is_constant), at = index))
				rest()
			}, ())
		}
		rest()
	})
}

arguments = (reader : #Reader, is_constant : Bool) -> Array[#Argument] {
	@if(accept(reader, "("), until(reader, ")", () -> #Argument {
		index = reader.peek().at
		argument_name = name(reader)
		expect(reader, ":")
		#Argument(name = argument_name, value = value(reader, level = 0, is_constant = is_constant), at = index)
	}), arrays.of())
}

selections = (reader : #Reader, level : Int) -> Array[Selection] {
	deeper(reader, level)
	expect(reader, "{")
	@if(accept(reader, "}"), arrays.of(), until(reader, "}", () -> Selection {
		index = reader.peek().at
		@if(accept(reader, "..."), spread(reader, level, index), field(reader, level, index))
	}))
}

spread = (reader : #Reader, level : Int, index : Int) -> Selection {
	token = reader.peek()
	@if(
		token.kind == "name" && token.text != "on",
		{
			fragment_name = name(reader)
			#Spread(name = fragment_name, directives = directives(reader), at = index)
		},
		{
			on = @if(token.kind == "name", #Some(condition(reader)), #None())
			applied = directives(reader)
			#Inline(on = on, directives = applied, selections = selections(reader, level + 1), at = index)
		},
	)
}

field = (reader : #Reader, level : Int, index : Int) -> #Field {
	key = name(reader)
	field_name = @if(accept(reader, ":"), name(reader), key)
	field_arguments = arguments(reader, is_constant = #False())
	applied = directives(reader)
	is_leaf = not(is_mark(reader.peek(), "{"))
	#Field(
		key        = key,
		name       = field_name,
		arguments  = field_arguments,
		directives = applied,
		is_leaf    = is_leaf,
		selections = @if(is_leaf, arrays.of(), selections(reader, level + 1)),
		at         = index,
	)
}

// value reads a value. One that is constant has no variables.
value = (reader : #Reader, level : Int, is_constant : Bool) -> Value {
	deeper(reader, level)
	token = reader.next()
	(token.kind, token.text)
	|> (("text", text)) { #Literal(text) }
	 & (("number", text)) { #Literal(number(text, token.at)) }
	 & (("name", "true")) { #Literal(#True()) }
	 & (("name", "false")) { #Literal(#False()) }
	 & (("name", "null")) { #Literal(json.#Null()) }
	 & (("name", text)) { #Constant(text) }
	 & (("mark", "$")) { @if(is_constant, unexpected(token), #Use(name(reader))) }
	 & (("mark", "[")) {
		@if(accept(reader, "]"), #Items(arrays.of()), #Items(until(reader, "]", () -> Value { value(reader, level + 1, is_constant) })))
	 }
	 & (("mark", "{")) {
		@if(accept(reader, "}"), #Members(arrays.of()), #Members(until(reader, "}", () -> (String, Value) {
			member_name = name(reader)
			expect(reader, ":")
			(member_name, value(reader, level + 1, is_constant))
		})))
	 }
	 & (_) { unexpected(token) }
}

// number returns the number that a text writes. An integer that is too large for an 'Int' is a number with a fraction,
// as in JSON.
number = (text : String, index : Int) -> Json {
	is_whole = not(regex.is_match(text, "[.eE]"))
	(@if(is_whole, strings.parse_int(text), #None()), strings.parse_float(text))
	|> ((#Some(whole), _)) { whole }
	 & ((#None(), #Some(fraction))) { fraction }
	 & (_) { refuse("'" <> text <> "' is not a number.", index) }
}

// ---- Writing ----

// place_in returns the line and the column of an index in a text, both from 1.
place_in = (source : String, index : Int) -> (line = Int, column = Int) {
	lines = regex.split(strings.take(source, index), "\r\n|\n|\r")
	(line = arrays.length(lines), column = strings.length(arrays.at(lines, arrays.length(lines) - 1)) + 1)
}

// type_text returns a type as a document writes it, such as "[Book!]!".
type_text : (Type) -> String =
	  (#Name(name)) { name }
	& (#List(element)) { "[" <> type_text(element) <> "]" }
	& (#Required(inner)) { type_text(inner) <> "!" }

// value_text returns a value as a document writes it.
value_text : (Value) -> String =
	  (#Use(name)) { "$" <> name }
	& (#Literal(literal)) { json.stringify(literal) }
	& (#Constant(name)) { name }
	& (#Items(items)) { "[" <> strings.join(arrays.map(items, value_text), ", ") <> "]" }
	& (#Members(members)) {
		written = arrays.map(members, ((member_name, member_value)) { member_name <> ": " <> value_text(member_value) })
		"{" <> strings.join(written, ", ") <> "}"
	}
