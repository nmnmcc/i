// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Reads files of Protocol Buffers, the '.proto' files: 'proto2', 'proto3', and the editions 2023 and 2024. What does
// not change how data is written is skipped, such as most options. Not for other packages: import 'std/data/protobuf'.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	(#Map) = std/collections/maps,
	std/collections/sets,
	std/concurrency/coroutines,
	std/concurrency/states,
	(if, not) = std/core,
	(#Dictionary, #Enum, #Field, #Message, #Method, #Reference, #Registry, #Service) = std/data/protobuf/definitions,
	(#Match) = std/data/regex,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
)

(
	#InvalidDefinitions(..),
	parse,
)

// An #InvalidDefinitions says what is wrong with a text, and where, counted from 1.
#InvalidDefinitions = (message = String, line = Int, column = Int)

// ---- Tokens ----

#Token = (kind = "name" | "number" | "text" | "mark" | "end", text = String, at = Int)

// What is ignored, a name, a number, a text, a mark, and anything else.
token_pattern = strings.join(arrays.of(
	"((?:\\s|//[^\\n]*|/\\*(?:[^*]|\\*(?!/))*\\*/)+)",
	"(\\.?[A-Za-z_][0-9A-Za-z_]*(?:\\.[A-Za-z_][0-9A-Za-z_]*)*)",
	"([0-9][0-9A-Za-z_.]*(?:(?<=[eE])[+-][0-9]+)?|\\.[0-9][0-9A-Za-z_]*)",
	"(\"(?:[^\"\\\\\\n]|\\\\.)*\"|'(?:[^'\\\\\\n]|\\\\.)*')",
	"([{}\\[\\]()<>;=,:/+-])",
	"([\\s\\S])",
), "|")

tokens_of = (source : String) -> Array[#Token] {
	tokens = arrays.choose(regex.find_all(source, token_pattern), (#Match(text, index, groups)) {
		has = (group : Int) -> Bool { arrays.at(groups, group) != "" }
		token = (kind : "name" | "number" | "text" | "mark", text : String) {
			#Some(#Token(kind = kind, text = text, at = index))
		}
		text
		|> (_ ? has(0)) { #None() }
		 & (_ ? has(1)) { token("name", text) }
		 & (_ ? has(2)) { token("number", text) }
		 & (_ ? has(3)) { token("text", strings.slice(text, 1, strings.length(text) - 2)) }
		 & (_) { token("mark", text) }
	})
	arrays.append(tokens, arrays.of(#Token(kind = "end", text = "", at = strings.length(source))))
}

// ---- Reading ----

// What a file says for what is within: whether a number without a word before it is always there, and whether several
// numbers are written as one.
Dialect = (plain = definitions.Label, packs = Bool)

// A type is known by its name until all files have been read. 'scope' is where the name was used.
#NamedType = (name = String, scope = String, at = Int)

RawType = definitions.Scalar | #NamedType | #MapType

#MapType = (key = definitions.Scalar, value = definitions.Scalar | #NamedType)

#RawField = (
	name      = String,
	number    = Int,
	type      = RawType,
	label     = definitions.Label,
	is_packed = Bool,
	choice    = String,
	at        = Int,
)

#RawMessage = (name = String, order = Int, fields = Array[#RawField])

#RawMethod = (
	name            = String,
	input           = #NamedType,
	output          = #NamedType,
	sends_several   = Bool,
	answers_several = Bool,
	is_query        = Bool,
)

#RawService = (name = String, order = Int, methods = Array[#RawMethod])

// What a file declares, in the order of the text.
Declaration = #Package | #RawMessage | #Enum | #RawService

#Package = (String)

// What a file declares, by kind.
#Outline = (
	packages = Array[String],
	messages = Array[#RawMessage],
	enums    = Array[#Enum],
	services = Array[#RawService],
)

#Reader = (
	peek    = () -> #Token,
	next    = () -> #Token,
	refuse  = (String, Int) <- (#Fail[#InvalidDefinitions]) -> Never,
	declare = (Declaration) -> (),
	order   = () -> Int,
)

refuse_token = (reader : #Reader, token : #Token) -> Never {
	reader.refuse(@if(token.kind == "end", "The definitions end too early.", "'" <> token.text <> "' is not expected here."), token.at)
}

is_mark = (token : #Token, text : String) -> Bool { token.kind == "mark" && token.text == text }

is_word = (token : #Token, text : String) -> Bool { token.kind == "name" && token.text == text }

// Takes a mark or a word if it comes next.
takes = (reader : #Reader, text : String) -> Bool {
	token = reader.peek()
	@if(is_mark(token, text) || is_word(token, text), {
		_ = reader.next()
		#True()
	}, #False())
}

expect = (reader : #Reader, text : String) -> () { @if(takes(reader, text), (), refuse_token(reader, reader.peek())) }

read_name = (reader : #Reader) -> String { read_name_from(reader, reader.next()) }

// The name that begins with a token. Its parts can have spaces and comments between them. 'parts' has those before the
// token, the last one first.
read_name_from = (reader : #Reader, token : #Token, parts : List[String] = #Nil()) -> String {
	taken = #Cons(@if(token.kind == "name", token.text, refuse_token(reader, token)), parts)
	following = reader.peek()
	@if(
		following.kind == "name" && strings.starts_with(following.text, "."),
		read_name_from(reader, reader.next(), parts = taken),
		@if(
			takes(reader, "."),
			read_name_from(reader, reader.next(), parts = #Cons(".", taken)),
			strings.join(arrays.reverse(lists.to_array(taken)), ""),
		),
	)
}

// A name without dots, which something new gets.
read_identifier = (reader : #Reader) -> String {
	token = reader.next()
	@if(token.kind == "name" && not(strings.contains(token.text, ".")), token.text, refuse_token(reader, token))
}

read_text = (reader : #Reader) -> String {
	token = reader.next()
	@if(token.kind == "text", token.text, refuse_token(reader, token))
}

read_number = (reader : #Reader) -> Int {
	is_negative = takes(reader, "-")
	token = reader.next()
	digits = strings.to_lower(token.text)
	magnitude = @if(
		strings.starts_with(digits, "0x"),
		parse_digits(strings.skip(digits, 2), 16),
		@if(strings.length(digits) > 1 && strings.starts_with(digits, "0"), parse_digits(digits, 8), strings.parse_int(digits)),
	)
	(token.kind, magnitude)
	|> (("number", #Some(number))) { @if(is_negative, 0 - number, number) }
	 & (_) { refuse_token(reader, token) }
}

parse_digits = (digits : String, base : Int) -> Option[Int] {
	values = arrays.map(strings.chars(digits), (digit) { strings.index_of("0123456789abcdef", digit) })
	fits = strings.length(digits) <= 15 && arrays.all(values, (value) { options.default_value(value, base) < base })
	@if(fits, #Some(arrays.fold(values, 0, (sum, value) { base * sum + options.default_value(value, 0) })), #None())
}

// Skips what is between a mark that has been taken and the one that ends it.
skip_to = (reader : #Reader, end : String) -> () {
	token = reader.next()
	(token.kind, token.text)
	|> (("end", _)) { refuse_token(reader, token) }
	 & (("mark", mark) ? mark == end) { () }
	 & (("mark", mark)) {
		mark
		|> ("{") { skip_to(reader, "}") }
		 & ("[") { skip_to(reader, "]") }
		 & ("(") { skip_to(reader, ")") }
		 & (_) { () }
		skip_to(reader, end)
	 }
	 & (_) { skip_to(reader, end) }
}

// The value of an option as a text, which is empty for one with several parts.
read_value = (reader : #Reader) -> String {
	@if(takes(reader, "{"), {
		skip_to(reader, "}")
		""
	}, {
		_ = takes(reader, "-") || takes(reader, "+")
		token = reader.next()
		skip_following_texts = () -> () {
			// Texts that follow each other are one.
			@if(token.kind == "text" && reader.peek().kind == "text", {
				_ = reader.next()
				skip_following_texts()
			}, ())
		}
		skip_following_texts()
		@if(token.kind == "mark" || token.kind == "end", refuse_token(reader, token), token.text)
	})
}

// The name of an option, such as "packed" or "features.field_presence". One of an extension is empty.
read_option_name = (reader : #Reader) -> String {
	is_extension = takes(reader, "(")
	@if(is_extension, skip_to(reader, ")"), ())
	first = @if(is_extension, "", read_name(reader))
	skip_rest = () -> () {
		@if(reader.peek().kind == "name", {
			_ = reader.next()
			skip_rest()
		}, @if(takes(reader, "("), {
			skip_to(reader, ")")
			skip_rest()
		}, ()))
	}
	skip_rest()
	first
}

// An option after its word, up to the semicolon.
read_option = (reader : #Reader) -> (String, String) {
	name = read_option_name(reader)
	expect(reader, "=")
	value = read_value(reader)
	expect(reader, ";")
	(name, value)
}

// The options in brackets, if there are any.
read_options = (reader : #Reader) -> Array[(String, String)] {
	@if(takes(reader, "["), coroutines.collect((yield : ((String, String)) -> ()) {
		read_next = () -> () {
			name = read_option_name(reader)
			expect(reader, "=")
			yield((name, read_value(reader)))
			@if(takes(reader, ","), read_next(), expect(reader, "]"))
		}
		read_next()
	}), arrays.of())
}

// The dialect after an option of a file, a message, or a field.
with_option = (dialect : Dialect, (name : String, value : String)) -> Dialect {
	(name, value)
	|> (("features.field_presence", "IMPLICIT")) { (plain = "plain", packs = dialect.packs) }
	 & (("features.field_presence", "EXPLICIT")) { (plain = "optional", packs = dialect.packs) }
	 & (("features.field_presence", "LEGACY_REQUIRED")) { (plain = "required", packs = dialect.packs) }
	 & (("features.repeated_field_encoding", "PACKED")) { (plain = dialect.plain, packs = #True()) }
	 & (("features.repeated_field_encoding", "EXPANDED")) { (plain = dialect.plain, packs = #False()) }
	 & (_) { dialect }
}

// What a file has at its top.
read_file = (reader : #Reader, scope : String, dialect : Dialect) -> () {
	token = reader.next()
	read_rest = () -> () { read_file(reader, scope, dialect) }
	(token.kind, token.text)
	|> (("end", _)) { () }
	 & (("mark", ";")) { read_rest() }
	 & (("name", _ : "syntax" | "edition")) {
		expect(reader, "=")
		version = read_text(reader)
		expect(reader, ";")
		declared : Dialect = version
			|> ("proto2") { (plain = "optional", packs = #False()) }
			 & ("proto3") { (plain = "plain", packs = #True()) }
			 & (_ : "2023" | "2024") { (plain = "optional", packs = #True()) }
			 & (_) { reader.refuse("'" <> version <> "' is not known.", token.at) }
		read_file(reader, scope, declared)
	 }
	 & (("name", "import")) {
		_ = takes(reader, "public") || takes(reader, "weak") || takes(reader, "option")
		_ = read_text(reader)
		expect(reader, ";")
		read_rest()
	 }
	 & (("name", "package")) {
		package = read_name(reader)
		expect(reader, ";")
		reader.declare(#Package(package))
		read_file(reader, package, dialect)
	 }
	 & (("name", "option")) { read_file(reader, scope, with_option(dialect, read_option(reader))) }
	 & (("name", "service")) {
		read_service(reader, scope)
		read_rest()
	 }
	 & (_) {
		read_definition(reader, token, scope, dialect)
		read_rest()
	 }
}

// A message, an enumeration, or an extension, whose word has been taken.
read_definition = (reader : #Reader, token : #Token, scope : String, dialect : Dialect) -> () {
	(token.kind, token.text)
	|> (("name", _ : "export" | "local")) { read_definition(reader, reader.next(), scope, dialect) }
	 & (("name", "message")) { read_message(reader, definitions.within(scope, read_identifier(reader)), dialect) }
	 & (("name", "enum")) { read_enum(reader, definitions.within(scope, read_identifier(reader))) }
	 & (("name", "extend")) {
		_ = read_name(reader)
		expect(reader, "{")
		skip_to(reader, "}")
	 }
	 & (_) { refuse_token(reader, token) }
}

read_enum = (reader : #Reader, name : String) -> () {
	order = reader.order()
	expect(reader, "{")
	values = coroutines.collect((yield : ((String, Int)) -> ()) {
		read_next = () -> () {
			token = reader.next()
			@if(is_mark(token, "}"), (), {
				read_enum_statement(reader, token, yield)
				read_next()
			})
		}
		read_next()
	})
	reader.declare(#Enum(name = name, comment = "", order = order, values = values))
}

// One statement of an enumeration, after its first token.
read_enum_statement = (reader : #Reader, token : #Token, yield : ((String, Int)) -> ()) -> () {
	// A word before '=' is the name of a value, also where it is a keyword.
	is_name = is_mark(reader.peek(), "=")
	(token.kind, token.text)
	|> (("mark", ";")) { () }
	 & (("name", "option") ? not(is_name)) {
		_ = read_option(reader)
		()
	 }
	 & (("name", "reserved") ? not(is_name)) { skip_to(reader, ";") }
	 & (("name", value_name)) {
		expect(reader, "=")
		number = read_number(reader)
		_ = read_options(reader)
		expect(reader, ";")
		yield((value_name, number))
	 }
	 & (_) { refuse_token(reader, token) }
}

read_message = (reader : #Reader, name : String, dialect : Dialect) -> () {
	order = reader.order()
	expect(reader, "{")
	fields = coroutines.collect((yield : (#RawField) -> ()) { read_members(reader, name, choice = "", dialect, yield) })
	reader.declare(#RawMessage(name = name, order = order, fields = fields))
}

// What a message, or a choice in it, has up to its end.
read_members = (
	reader  : #Reader,
	scope   : String,
	choice  : String,
	dialect : Dialect,
	yield   : (#RawField) -> (),
) -> () {
	token = reader.next()
	read_rest = () -> () { read_members(reader, scope, choice, dialect, yield) }
	(token.kind, token.text)
	|> (("mark", "}")) { () }
	 & (("mark", ";")) { read_rest() }
	 & (("name", "option")) { read_members(reader, scope, choice, with_option(dialect, read_option(reader)), yield) }
	 & (("name", _ : "message" | "enum" | "extend" | "export" | "local") ? choice == "") {
		read_definition(reader, token, scope, dialect)
		read_rest()
	 }
	 & (("name", _ : "reserved" | "extensions") ? choice == "") {
		skip_to(reader, ";")
		read_rest()
	 }
	 & (("name", "oneof") ? choice == "") {
		group = read_identifier(reader)
		expect(reader, "{")
		read_members(reader, scope, group, dialect, yield)
		read_rest()
	 }
	 & (("name", "map") ? is_mark(reader.peek(), "<")) {
		expect(reader, "<")
		key = read_name(reader) |> (key : definitions.Scalar) { key } & (_) { refuse_token(reader, token) }
		expect(reader, ",")
		value = read_field_type(reader, reader.next(), scope)
		expect(reader, ">")
		yield(read_field(reader, #MapType(key = key, value = value), "repeated", choice, dialect))
		read_rest()
	 }
	 & (("name", _ : "optional" | "required" | "repeated") ? choice == "") {
		label = token.text |> (label : definitions.Label) { label } & (_) { refuse_token(reader, token) }
		yield(read_field(reader, read_field_type(reader, reader.next(), scope), label, choice, dialect))
		read_rest()
	 }
	 & (("name", _)) {
		label = @if(choice == "", dialect.plain, "optional")
		yield(read_field(reader, read_field_type(reader, token, scope), label, choice, dialect))
		read_rest()
	 }
	 & (_) { refuse_token(reader, token) }
}

read_field_type = (reader : #Reader, token : #Token, scope : String) -> definitions.Scalar | #NamedType {
	token.text
	|> (scalar : definitions.Scalar ? token.kind == "name") { scalar }
	 & ("group") { reader.refuse("A group cannot be used. It is written in a way of its own.", token.at) }
	 & (_) { #NamedType(name = read_name_from(reader, token), scope = scope, at = token.at) }
}

// A field after its type.
read_field = (
	reader  : #Reader,
	type    : RawType,
	label   : definitions.Label,
	choice  : String,
	dialect : Dialect,
) -> #RawField {
	name = read_identifier(reader)
	expect(reader, "=")
	at = reader.peek().at
	number = read_number(reader)
	@if(number < 1 || number > 536870911, reader.refuse("The number of a field is from 1 to 536870911.", at), ())
	settings = read_options(reader)
	expect(reader, ";")
	own_dialect = arrays.fold(settings, dialect, with_option)
	#RawField(
		name      = name,
		number    = number,
		type      = type,
		label     = @if(choice == "" && own_dialect.plain != dialect.plain, own_dialect.plain, label),
		is_packed = arrays.find(settings, ((name, _)) { name == "packed" })
			|> (#Some((_, value))) { value == "true" }
			 & (#None()) { own_dialect.packs },
		choice = choice,
		at     = at,
	)
}

read_service = (reader : #Reader, scope : String) -> () {
	order = reader.order()
	name = read_identifier(reader)
	expect(reader, "{")
	methods = coroutines.collect((yield : (#RawMethod) -> ()) {
		read_next = () -> () {
			token = reader.next()
			(token.kind, token.text)
			|> (("mark", "}")) { () }
			 & (("mark", ";")) { read_next() }
			 & (("name", "option")) {
				_ = read_option(reader)
				read_next()
			 }
			 & (("name", "rpc")) {
				yield(read_method(reader, scope))
				read_next()
			 }
			 & (_) { refuse_token(reader, token) }
		}
		read_next()
	})
	reader.declare(#RawService(name = definitions.within(scope, name), order = order, methods = methods))
}

read_method = (reader : #Reader, scope : String) -> #RawMethod {
	name = read_identifier(reader)
	read_side = () -> (Bool, #NamedType) {
		expect(reader, "(")
		first = reader.next()
		// A message can be called 'stream'.
		is_stream = is_word(first, "stream") && reader.peek().kind == "name"
		token = @if(is_stream, reader.next(), first)
		@if(token.kind == "name", (), refuse_token(reader, token))
		expect(reader, ")")
		(is_stream, #NamedType(name = token.text, scope = scope, at = token.at))
	}
	(sends_several, input) = read_side()
	expect(reader, "returns")
	(answers_several, output) = read_side()
	settings = @if(takes(reader, "{"), coroutines.collect((yield : ((String, String)) -> ()) {
		read_next = () -> () {
			@if(takes(reader, "}"), (), {
				@if(takes(reader, ";"), (), {
					expect(reader, "option")
					yield(read_option(reader))
				})
				read_next()
			})
		}
		read_next()
	}), {
		expect(reader, ";")
		arrays.of()
	})
	#RawMethod(
		name            = name,
		input           = input,
		output          = output,
		sends_several   = sends_several,
		answers_several = answers_several,
		is_query        = arrays.contains(settings, ("idempotency_level", "NO_SIDE_EFFECTS")),
	)
}

// ---- Files ----

// parse returns the definitions of '.proto' files that use each other. What a file imports has to be one of them,
// except for the types that come with Protocol Buffers. It raises '#InvalidDefinitions' for a text that is no such
// file.
parse = (sources : Array[String]) -> #Registry {
	imports_known = arrays.exists(sources, (source) { strings.contains(source, "google/protobuf/") })
	read_all(@if(imports_known, arrays.append(arrays.of(well_known_types), sources), sources))
}

read_all = (sources : Array[String]) <- (_ : #Fail[#InvalidDefinitions]) -> #Registry {
	files = arrays.map(sources, (source : String) -> (#Outline, (String, Int) <- (#Fail[#InvalidDefinitions]) -> Never) {
		refuse = (message : String, at : Int) -> Never {
			lines = strings.split(strings.take(source, at), "\n")
			raise(#InvalidDefinitions(
				message = message,
				line    = arrays.length(lines),
				column  = strings.length(options.default_value(arrays.last(lines), "")) + 1,
			))
		}
		(read_source(source, refuse), refuse)
	})
	types = maps.from_array(arrays.flat_map(files, ((outline, _)) {
		arrays.append(
			arrays.map(outline.messages, (message) { (message.name, #True()) }),
			arrays.map(outline.enums, (enum) { (enum.name, #False()) }),
		)
	}))
	packages = definitions.prefixes(sets.from_array(arrays.flat_map(files, ((outline, _)) { outline.packages })))
	has = (name : String) -> Bool { maps.contains_key(types, name) || sets.contains(packages, name) }
	arrays.fold(files, definitions.nothing, (all, (outline, refuse)) {
		order = maps.size(all.messages) + maps.size(all.enums) + maps.size(all.services)
		definitions.join(all, resolve(outline, types, order, has, refuse))
	})
}

read_source = (source : String, refuse : (String, Int) <- (#Fail[#InvalidDefinitions]) -> Never) -> #Outline {
	tokens = tokens_of(source)
	declared = coroutines.collect((yield : (Declaration) -> ()) {
		states.cell(0, (read : () -> Int, write : (Int) -> (), _ : ((Int) -> Int) -> Int) {
			reader = #Reader(
				peek = () -> #Token { arrays.at(tokens, read()) },
				next = () -> #Token {
					place = read()
					token = arrays.at(tokens, place)
					@if(token.kind == "end", (), write(place + 1))
					token
				},
				refuse  = refuse,
				declare = yield,
				order   = read,
			)
			read_file(reader, "", (plain = "optional", packs = #False()))
		})
	})
	#Outline(
		packages = arrays.choose(declared, (declaration) {
			declaration |> (#Package(name)) { #Some(name) } & (_) { #None() }
		}),
		messages = arrays.choose(declared, (declaration) {
			declaration |> (message : #RawMessage) { #Some(message) } & (_) { #None() }
		}),
		enums = arrays.choose(declared, (declaration) {
			declaration |> (enum : #Enum) { #Some(enum) } & (_) { #None() }
		}),
		services = arrays.choose(declared, (declaration) {
			declaration |> (service : #RawService) { #Some(service) } & (_) { #None() }
		}),
	)
}

// The definitions of a file, in which every type has its whole name. 'types' says of each type whether it is a message,
// and 'order' is the number of definitions before those of the file.
resolve = (
	outline : #Outline,
	types   : #Map[String, Bool],
	order   : Int,
	has     : (String) -> Bool,
	refuse  : (String, Int) <- (#Fail[#InvalidDefinitions]) -> Never,
) -> #Registry {
	whole_name = (#NamedType(name, scope, at)) -> String {
		definitions.seek(has, scope, name)
		|> (#Some(whole) ? maps.contains_key(types, whole)) { whole }
		 & (_) { refuse("There is no type '" <> name <> "'.", at) }
	}
	type_of = (type : definitions.Scalar | #NamedType) -> definitions.Scalar | #Reference {
		type |> (named : #NamedType) { #Reference(whole_name(named)) } & (scalar : definitions.Scalar) { scalar }
	}
	message_name = (named : #NamedType) -> String {
		whole = whole_name(named)
		@if(maps.get(types, whole) == #Some(#True()), whole, refuse("'" <> named.name <> "' is no message.", named.at))
	}
	by_name = [A](items : Array[A], key : (A) -> String) -> #Map[String, A] {
		maps.from_array(arrays.map(items, (item) { (key(item), item) }))
	}
	messages = arrays.map(outline.messages, (#RawMessage(name, order = place, fields)) -> #Message {
		check_distinct = (values : Array[String | Int], what : String) -> sets.#Set[String | Int] {
			arrays.fold(arrays.indexed(values), sets.empty[String | Int](), (seen, (index, value)) {
				@if(
					sets.contains(seen, value),
					refuse("'" <> name <> "' has two fields with the same " <> what <> ".", arrays.at(fields, index).at),
					sets.add(seen, value),
				)
			})
		}
		_ = check_distinct(arrays.map(fields, (field) { field.name }), "name")
		_ = check_distinct(arrays.map(fields, (field) { field.number }), "number")
		#Message(name = name, comment = "", order = order + place, fields = arrays.map(fields, (field) {
			type : definitions.Type = field.type
				|> (#MapType(key, value)) { #Dictionary(key = key, value = type_of(value)) }
				 & (other : definitions.Scalar | #NamedType) { type_of(other) }
			can_pack = type
				|> (_ : "string" | "bytes" | #Dictionary) { #False() }
				 & (_ : definitions.Scalar) { #True() }
				 & (#Reference(name)) { maps.get(types, name) == #Some(#False()) }
			#Field(
				name      = field.name,
				number    = field.number,
				type      = type,
				label     = field.label,
				is_packed = field.label == "repeated" && can_pack && field.is_packed,
				choice    = @if(field.choice == "", #None(), #Some(field.choice)),
				comment   = "",
			)
		}))
	})
	services = arrays.map(outline.services, (service) {
		methods = arrays.map(service.methods, (method) {
			#Method(..method, comment = "", input = message_name(method.input), output = message_name(method.output))
		})
		#Service(name = service.name, comment = "", order = order + service.order, methods = methods)
	})
	#Registry(
		packages = sets.from_array(outline.packages),
		messages = by_name(messages, (message) { message.name }),
		enums    = by_name(outline.enums, (enum) { enum.name }),
		services = by_name(services, (service) { service.name }),
	)
}

// The types that come with Protocol Buffers.
well_known_types = strings.join(arrays.of(
	"syntax = \"proto3\";",
	"package google.protobuf;",
	"message Any { string type_url = 1; bytes value = 2; }",
	"message Duration { int64 seconds = 1; int32 nanos = 2; }",
	"message Empty {}",
	"message FieldMask { repeated string paths = 1; }",
	"message Timestamp { int64 seconds = 1; int32 nanos = 2; }",
	"message Struct { map<string, Value> fields = 1; }",
	"message Value {",
	"oneof kind {",
	"NullValue null_value = 1;",
	"double number_value = 2;",
	"string string_value = 3;",
	"bool bool_value = 4;",
	"Struct struct_value = 5;",
	"ListValue list_value = 6;",
	"}",
	"}",
	"enum NullValue { NULL_VALUE = 0; }",
	"message ListValue { repeated Value values = 1; }",
	"message DoubleValue { double value = 1; }",
	"message FloatValue { float value = 1; }",
	"message Int64Value { int64 value = 1; }",
	"message UInt64Value { uint64 value = 1; }",
	"message Int32Value { int32 value = 1; }",
	"message UInt32Value { uint32 value = 1; }",
	"message BoolValue { bool value = 1; }",
	"message StringValue { string value = 1; }",
	"message BytesValue { bytes value = 1; }",
), "\n")
