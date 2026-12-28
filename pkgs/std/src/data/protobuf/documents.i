// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Reads files of Protocol Buffers, the '.proto' files: 'proto2', 'proto3', and the editions 2023 and 2024. What does not
// change how data is written is skipped, such as most options.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/collections/sets,
	std/concurrency/coroutines,
	std/concurrency/states,
	(if, not) = std/core,
	definitions = (#Definitions, #Dictionary, #Enum, #Field, #Message, #Method, #Reference, #Service, Label, Scalar, Type) = std/data/protobuf/definitions,
	regex       = (#Match) = std/data/regex,
	std/data/strings,
	(#None, #Some, Option) = std/options,
)

(
	#InvalidDefinitions(..),
	parse,
)

// What is wrong with a text, and where, counted from 1.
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
	found = arrays.choose(regex.find_all(source, token_pattern), (#Match(text, index, groups)) -> Option[#Token] {
		has = (group : Int) -> Bool { arrays.at(groups, group) != "" }
		token = (kind : "name" | "number" | "text" | "mark", text : String) -> Option[#Token] {
			#Some(#Token(kind = kind, text = text, at = index))
		}
		@if(has(0), #None(), @if(has(1), token("name", text), @if(has(2), token("number", text), @if(
			has(3),
			token("text", strings.slice(text, 1, strings.length(text) - 2)),
			token("mark", text),
		))))
	})
	arrays.append(found, arrays.of(#Token(kind = "end", text = "", at = strings.length(source))))
}

// ---- Reading ----

// What a file says for what is within: whether a number without a word before it is always there, and whether several
// numbers are written as one.
Rules = (plain = Label, packs = Bool)

// A type is known by its name until all files have been read. 'scope' is where the name was used.
#Named = (name = String, scope = String, at = Int)

Written = Scalar | #Named | #Entries

#Entries = (key = Scalar, value = Scalar | #Named)

#Raw = (
	name      = String,
	number    = Int,
	type      = Written,
	label     = Label,
	is_packed = Bool,
	choice    = String,
	at        = Int,
)

#RawMessage = (name = String, order = Int, fields = Array[#Raw])

#RawMethod = (name = String, input = #Named, output = #Named, sends_several = Bool, answers_several = Bool, is_query = Bool)

#RawService = (name = String, order = Int, methods = Array[#RawMethod])

#Found = (packages = Array[String], messages = Array[#RawMessage], enums = Array[#Enum], services = Array[#RawService])

#Reader = (
	peek   = () -> #Token,
	next   = () -> #Token,
	refuse = (String, Int) -> Never,
	add    = ((#Found) -> #Found) -> (),
	order  = () -> Int,
)

unexpected = (reader : #Reader, token : #Token) -> Never {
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

expect = (reader : #Reader, text : String) -> () { @if(takes(reader, text), (), unexpected(reader, reader.peek())) }

name = (reader : #Reader) -> String { name_from(reader, reader.next()) }

// The name that begins with a token. Its parts can have spaces and comments between them.
name_from = (reader : #Reader, token : #Token) -> String {
	first = @if(token.kind == "name", token.text, unexpected(reader, token))
	following = reader.peek()
	@if(
		following.kind == "name" && strings.starts_with(following.text, "."),
		first <> name(reader),
		@if(takes(reader, "."), first <> "." <> name(reader), first),
	)
}

// A name without dots, which something new gets.
own_name = (reader : #Reader) -> String {
	token = reader.next()
	@if(token.kind == "name" && not(strings.contains(token.text, ".")), token.text, unexpected(reader, token))
}

text = (reader : #Reader) -> String {
	token = reader.next()
	@if(token.kind == "text", token.text, unexpected(reader, token))
}

whole = (reader : #Reader) -> Int {
	is_negative = takes(reader, "-")
	token = reader.next()
	digits = strings.to_lower(token.text)
	found = @if(
		strings.starts_with(digits, "0x"),
		in_base(strings.skip(digits, 2), 16),
		@if(strings.length(digits) > 1 && strings.starts_with(digits, "0"), in_base(digits, 8), strings.parse_int(digits)),
	)
	(token.kind, found)
	|> (("number", #Some(number))) { @if(is_negative, 0 - number, number) }
	 & (_) { unexpected(reader, token) }
}

in_base = (digits : String, base : Int) -> Option[Int] {
	values = arrays.map(strings.chars(digits), (digit : String) -> Option[Int] { strings.index_of("0123456789abcdef", digit) })
	fits = strings.length(digits) <= 15 && arrays.all(values, (value : Option[Int]) -> Bool { options.default_value(value, base) < base })
	@if(fits, #Some(arrays.fold(values, 0, (sum : Int, value : Option[Int]) -> Int { base * sum + options.default_value(value, 0) })), #None())
}

// Skips what is between a mark that has been taken and the one that ends it.
skip_to = (reader : #Reader, end : String) -> () {
	token = reader.next()
	@if(token.kind == "end", unexpected(reader, token), @if(is_mark(token, end), (), {
		token.kind == "mark"
		|> (#True()) { token.text |> ("{") { skip_to(reader, "}") } & ("[") { skip_to(reader, "]") } & ("(") { skip_to(reader, ")") } & (_) { () } }
		 & (#False()) { () }
		skip_to(reader, end)
	}))
}

// The value of an option as a text, which is empty for one with several parts.
value = (reader : #Reader) -> String {
	@if(takes(reader, "{"), {
		skip_to(reader, "}")
		""
	}, {
		_ = takes(reader, "-") || takes(reader, "+")
		token = reader.next()
		more = () -> () {
			// Texts that follow each other are one.
			@if(token.kind == "text" && reader.peek().kind == "text", {
				_ = reader.next()
				more()
			}, ())
		}
		more()
		@if(token.kind == "mark" || token.kind == "end", unexpected(reader, token), token.text)
	})
}

// The name of an option, such as "packed" or "features.field_presence". One of an extension is empty.
option_name = (reader : #Reader) -> String {
	is_extension = takes(reader, "(")
	@if(is_extension, skip_to(reader, ")"), ())
	first = @if(is_extension, "", name(reader))
	rest = () -> () {
		@if(reader.peek().kind == "name", {
			_ = reader.next()
			rest()
		}, @if(takes(reader, "("), {
			skip_to(reader, ")")
			rest()
		}, ()))
	}
	rest()
	first
}

// An option after its word, up to the semicolon.
option = (reader : #Reader) -> (String, String) {
	found = option_name(reader)
	expect(reader, "=")
	given = value(reader)
	expect(reader, ";")
	(found, given)
}

// The options in brackets, if there are any.
options_in = (reader : #Reader) -> Array[(String, String)] {
	@if(takes(reader, "["), coroutines.collect((yield : ((String, String)) -> ()) {
		rest = () -> () {
			found = option_name(reader)
			expect(reader, "=")
			yield((found, value(reader)))
			@if(takes(reader, ","), rest(), expect(reader, "]"))
		}
		rest()
	}), arrays.of())
}

// The rules after an option of a file, a message, or a field.
with_option = (rules : Rules, (name : String, value : String)) -> Rules {
	(name, value)
	|> (("features.field_presence", "IMPLICIT")) { (plain = "plain", packs = rules.packs) }
	 & (("features.field_presence", "EXPLICIT")) { (plain = "optional", packs = rules.packs) }
	 & (("features.field_presence", "LEGACY_REQUIRED")) { (plain = "required", packs = rules.packs) }
	 & (("features.repeated_field_encoding", "PACKED")) { (plain = rules.plain, packs = #True()) }
	 & (("features.repeated_field_encoding", "EXPANDED")) { (plain = rules.plain, packs = #False()) }
	 & (_) { rules }
}

// What a file has at its top.
file = (reader : #Reader, scope : String, rules : Rules) -> () {
	token = reader.next()
	continue = () -> () { file(reader, scope, rules) }
	(token.kind, token.text)
	|> (("end", _)) { () }
	 & (("mark", ";")) { continue() }
	 & (("name", _ : "syntax" | "edition")) {
		expect(reader, "=")
		version = text(reader)
		expect(reader, ";")
		rules : Rules = version
			|> ("proto2") { (plain = "optional", packs = #False()) }
			 & ("proto3") { (plain = "plain", packs = #True()) }
			 & (_ : "2023" | "2024") { (plain = "optional", packs = #True()) }
			 & (_) { reader.refuse("'" <> version <> "' is not known.", token.at) }
		file(reader, scope, rules)
	 }
	 & (("name", "import")) {
		_ = takes(reader, "public") || takes(reader, "weak") || takes(reader, "option")
		_ = text(reader)
		expect(reader, ";")
		continue()
	 }
	 & (("name", "package")) {
		package = name(reader)
		expect(reader, ";")
		reader.add((found : #Found) -> #Found { #Found(..found, packages = arrays.append(found.packages, arrays.of(package))) })
		file(reader, package, rules)
	 }
	 & (("name", "option")) { file(reader, scope, with_option(rules, option(reader))) }
	 & (("name", "service")) {
		service(reader, scope)
		continue()
	 }
	 & (_) {
		type(reader, token, scope, rules)
		continue()
	 }
}

// A message, an enumeration, or an extension, whose word has been taken.
type = (reader : #Reader, token : #Token, scope : String, rules : Rules) -> () {
	(token.kind, token.text)
	|> (("name", _ : "export" | "local")) { type(reader, reader.next(), scope, rules) }
	 & (("name", "message")) { message(reader, definitions.within(scope, own_name(reader)), rules) }
	 & (("name", "enum")) { enum(reader, definitions.within(scope, own_name(reader))) }
	 & (("name", "extend")) {
		_ = name(reader)
		expect(reader, "{")
		skip_to(reader, "}")
	 }
	 & (_) { unexpected(reader, token) }
}

enum = (reader : #Reader, name : String) -> () {
	order = reader.order()
	expect(reader, "{")
	values = coroutines.collect((yield : ((String, Int)) -> ()) {
		rest = () -> () {
			token = reader.next()
			@if(is_mark(token, "}"), (), {
				next = reader.peek()
				@if(is_mark(token, ";"), (), @if(is_word(token, "option") && not(is_mark(next, "=")), {
					_ = option(reader)
					()
				}, @if(is_word(token, "reserved") && not(is_mark(next, "=")), skip_to(reader, ";"), @if(token.kind == "name", {
					expect(reader, "=")
					number = whole(reader)
					_ = options_in(reader)
					expect(reader, ";")
					yield((token.text, number))
				}, unexpected(reader, token)))))
				rest()
			})
		}
		rest()
	})
	made = #Enum(name = name, comment = "", order = order, values = values)
	reader.add((found : #Found) -> #Found { #Found(..found, enums = arrays.append(found.enums, arrays.of(made))) })
}

message = (reader : #Reader, name : String, rules : Rules) -> () {
	order = reader.order()
	expect(reader, "{")
	fields = coroutines.collect((yield : (#Raw) -> ()) { members(reader, name, "", rules, yield) })
	made = #RawMessage(name = name, order = order, fields = fields)
	reader.add((found : #Found) -> #Found { #Found(..found, messages = arrays.append(found.messages, arrays.of(made))) })
}

// What a message, or a choice in it, has up to its end.
members = (reader : #Reader, scope : String, choice : String, rules : Rules, yield : (#Raw) -> ()) -> () {
	token = reader.next()
	continue = () -> () { members(reader, scope, choice, rules, yield) }
	(token.kind, token.text)
	|> (("mark", "}")) { () }
	 & (("mark", ";")) { continue() }
	 & (("name", "option")) { members(reader, scope, choice, with_option(rules, option(reader)), yield) }
	 & (("name", _ : "message" | "enum" | "extend" | "export" | "local") ? choice == "") {
		type(reader, token, scope, rules)
		continue()
	 }
	 & (("name", _ : "reserved" | "extensions") ? choice == "") {
		skip_to(reader, ";")
		continue()
	 }
	 & (("name", "oneof") ? choice == "") {
		choice = own_name(reader)
		expect(reader, "{")
		members(reader, scope, choice, rules, yield)
		continue()
	 }
	 & (("name", "map") ? is_mark(reader.peek(), "<")) {
		expect(reader, "<")
		key = name(reader) |> (key : Scalar) { key } & (_) { unexpected(reader, token) }
		expect(reader, ",")
		value = type_named(reader, reader.next(), scope)
		expect(reader, ">")
		yield(field(reader, #Entries(key = key, value = value), "repeated", choice, rules))
		continue()
	 }
	 & (("name", _ : "optional" | "required" | "repeated") ? choice == "") {
		label = token.text |> (label : Label) { label } & (_) { unexpected(reader, token) }
		yield(field(reader, type_named(reader, reader.next(), scope), label, choice, rules))
		continue()
	 }
	 & (("name", _)) {
		label = @if(choice == "", rules.plain, "optional")
		yield(field(reader, type_named(reader, token, scope), label, choice, rules))
		continue()
	 }
	 & (_) { unexpected(reader, token) }
}

type_named = (reader : #Reader, token : #Token, scope : String) -> Scalar | #Named {
	token.text
	|> (scalar : Scalar ? token.kind == "name") { scalar }
	 & ("group") { reader.refuse("A group cannot be used. It is written in a way of its own.", token.at) }
	 & (_) { #Named(name = name_from(reader, token), scope = scope, at = token.at) }
}

// A field after its type.
field = (reader : #Reader, type : Written, label : Label, choice : String, rules : Rules) -> #Raw {
	name = own_name(reader)
	expect(reader, "=")
	at = reader.peek().at
	number = whole(reader)
	@if(number < 1 || number > 536870911, reader.refuse("The number of a field is from 1 to 536870911.", at), ())
	options = options_in(reader)
	expect(reader, ";")
	own = arrays.fold(options, rules, with_option)
	#Raw(
		name      = name,
		number    = number,
		type      = type,
		label     = @if(choice == "" && own.plain != rules.plain, own.plain, label),
		is_packed = arrays.find(options, (option : (String, String)) -> Bool { option.0 == "packed" })
			|> (#Some((_, value))) { value == "true" }
			 & (#None()) { own.packs },
		choice = choice,
		at     = at,
	)
}

service = (reader : #Reader, scope : String) -> () {
	order = reader.order()
	name = own_name(reader)
	expect(reader, "{")
	methods = coroutines.collect((yield : (#RawMethod) -> ()) {
		rest = () -> () {
			token = reader.next()
			(token.kind, token.text)
			|> (("mark", "}")) { () }
			 & (("mark", ";")) { rest() }
			 & (("name", "option")) {
				_ = option(reader)
				rest()
			 }
			 & (("name", "rpc")) {
				yield(method(reader, scope))
				rest()
			 }
			 & (_) { unexpected(reader, token) }
		}
		rest()
	})
	made = #RawService(name = definitions.within(scope, name), order = order, methods = methods)
	reader.add((found : #Found) -> #Found { #Found(..found, services = arrays.append(found.services, arrays.of(made))) })
}

method = (reader : #Reader, scope : String) -> #RawMethod {
	name = own_name(reader)
	side = () -> (Bool, #Named) {
		expect(reader, "(")
		first = reader.next()
		// A message can be called 'stream'.
		is_stream = is_word(first, "stream") && reader.peek().kind == "name"
		token = @if(is_stream, reader.next(), first)
		@if(token.kind == "name", (), unexpected(reader, token))
		expect(reader, ")")
		(is_stream, #Named(name = token.text, scope = scope, at = token.at))
	}
	(sends_several, input) = side()
	expect(reader, "returns")
	(answers_several, output) = side()
	given = @if(takes(reader, "{"), coroutines.collect((yield : ((String, String)) -> ()) {
		rest = () -> () {
			@if(takes(reader, "}"), (), {
				@if(takes(reader, ";"), (), {
					expect(reader, "option")
					yield(option(reader))
				})
				rest()
			})
		}
		rest()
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
		is_query        = arrays.contains(given, ("idempotency_level", "NO_SIDE_EFFECTS")),
	)
}

// ---- Files ----

// The definitions of files that use each other. What a file imports has to be one of them, except for the types that come
// with Protocol Buffers.
parse = (sources : Array[String]) -> #Definitions {
	read_all(@if(arrays.exists(sources, (source : String) -> Bool { strings.contains(source, "google/protobuf/") }), arrays.append(arrays.of(known), sources), sources))
}

read_all = (sources : Array[String]) <- (fail : #Fail[#InvalidDefinitions]) -> #Definitions {
	files = arrays.map(sources, (source : String) -> (#Found, (String, Int) -> Never) {
		refuse = (message : String, at : Int) -> Never {
			before = strings.take(source, at)
			lines = strings.split(before, "\n")
			fail.raise(#InvalidDefinitions(
				message = message,
				line    = arrays.length(lines),
				column  = strings.length(options.default_value(arrays.last(lines), "")) + 1,
			))
		}
		(raw(source, refuse), refuse)
	})
	types = maps.from_array(arrays.flat_map(files, ((found : #Found, _ : (String, Int) -> Never)) -> Array[(String, Bool)] {
		arrays.append(
			arrays.map(found.messages, (message : #RawMessage) -> (String, Bool) { (message.name, #True()) }),
			arrays.map(found.enums, (enum : #Enum) -> (String, Bool) { (enum.name, #False()) }),
		)
	}))
	packages = definitions.prefixes(sets.from_array(arrays.flat_map(files, ((found : #Found, _ : (String, Int) -> Never)) -> Array[String] { found.packages })))
	has = (name : String) -> Bool { maps.contains_key(types, name) || sets.contains(packages, name) }
	arrays.fold(files, definitions.nothing, (all : #Definitions, (found : #Found, refuse : (String, Int) -> Never)) -> #Definitions {
		definitions.joined(all, resolved(found, types, has, refuse, maps.size(all.messages) + maps.size(all.enums) + maps.size(all.services)))
	})
}

raw = (source : String, refuse : (String, Int) -> Never) -> #Found {
	tokens = tokens_of(source)
	nothing = #Found(packages = arrays.of(), messages = arrays.of(), enums = arrays.of(), services = arrays.of())
	states.cell((0, nothing), (read : () -> (Int, #Found), write : ((Int, #Found)) -> (), _ : (((Int, #Found)) -> (Int, #Found)) -> (Int, #Found)) -> #Found {
		reader = #Reader(
			peek = () -> #Token { arrays.at(tokens, read().0) },
			next = () -> #Token {
				(place, found) = read()
				token = arrays.at(tokens, place)
				@if(token.kind == "end", (), write((place + 1, found)))
				token
			},
			refuse = refuse,
			add = (change : (#Found) -> #Found) {
				(place, found) = read()
				write((place, change(found)))
			},
			order = () -> Int { read().0 },
		)
		file(reader, "", (plain = "optional", packs = #False()))
		read().1
	})
}

// The definitions of a file, in which every type has its whole name. 'known' says of each type whether it is a message.
resolved = (found : #Found, types : #Map[String, Bool], has : (String) -> Bool, refuse : (String, Int) -> Never, order : Int) -> #Definitions {
	whole_name = (#Named(name, scope, at)) -> String {
		definitions.seek(has, scope, name)
		|> (#Some(whole) ? maps.contains_key(types, whole)) { whole }
		 & (_) { refuse("There is no type '" <> name <> "'.", at) }
	}
	type_of = (type : Scalar | #Named) -> Scalar | #Reference {
		type |> (named : #Named) { #Reference(whole_name(named)) } & (scalar : Scalar) { scalar }
	}
	message_name = (named : #Named) -> String {
		whole = whole_name(named)
		@if(maps.get(types, whole) == #Some(#True()), whole, refuse("'" <> named.name <> "' is no message.", named.at))
	}
	by_name = [A](items : Array[A], name : (A) -> String) -> #Map[String, A] {
		maps.from_array(arrays.map(items, (item : A) -> (String, A) { (name(item), item) }))
	}
	messages = arrays.map(found.messages, (#RawMessage(name, order = place, fields)) -> #Message {
		distinct = (values : Array[String | Int], what : String) {
			arrays.each(arrays.indexed(values), ((index : Int, value : String | Int)) {
				@if(
					arrays.contains(arrays.take(values, index), value),
					refuse("'" <> name <> "' has two fields with the same " <> what <> ".", arrays.at(fields, index).at),
					(),
				)
			})
		}
		distinct(arrays.map(fields, (field : #Raw) -> String | Int { field.name }), "name")
		distinct(arrays.map(fields, (field : #Raw) -> String | Int { field.number }), "number")
		#Message(name = name, comment = "", order = order + place, fields = arrays.map(fields, (field : #Raw) -> #Field {
			type : Type = field.type
				|> (#Entries(key, value)) { #Dictionary(key = key, value = type_of(value)) }
				 & (other : Scalar | #Named) { type_of(other) }
			can_pack = type |> (_ : "string" | "bytes") { #False() } & (_ : Scalar) { #True() } & (#Reference(name)) { maps.get(types, name) == #Some(#False()) } & (_) { #False() }
			#Field(
				name      = field.name,
				number    = field.number,
				type      = type,
				label     = field.label,
				is_packed = field.label == "repeated" && can_pack && field.is_packed,
				choice    = field.choice,
				comment   = "",
			)
		}))
	})
	services = arrays.map(found.services, (service : #RawService) -> #Service {
		#Service(name = service.name, comment = "", order = order + service.order, methods = arrays.map(service.methods, (method : #RawMethod) -> #Method {
			#Method(..method, comment = "", input = message_name(method.input), output = message_name(method.output))
		}))
	})
	#Definitions(
		packages = sets.from_array(found.packages),
		messages = by_name(messages, (message : #Message) -> String { message.name }),
		enums    = by_name(found.enums, (enum : #Enum) -> String { enum.name }),
		services = by_name(services, (service : #Service) -> String { service.name }),
	)
}

// The types that come with Protocol Buffers.
known = strings.join(arrays.of(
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
