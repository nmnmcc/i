// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What a file of Protocol Buffers defines, as data: messages, enumerations, and services. 'std/data/protobuf/documents'
// reads it from a text, 'std/data/protobuf/derived' makes it from schemas, and this module writes the text. Not for
// other packages: import 'std/data/protobuf'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Set) = std/collections/sets,
	(if, not, show) = std/core,
	std/data/regex,
	std/data/strings,
	(#None, #Some, Option) = std/options,
)

(
	#Definitions(..),
	#Message(..),
	#Field(..),
	Label,
	Type,
	Scalar,
	#Reference(..),
	#Dictionary(..),
	#Enum(..),
	#Service(..),
	#Method(..),
	#Contents(..),
	nothing,
	joined,
	local_name,
	owner_of,
	package_of,
	file_of,
	within,
	seek,
	contents_of,
	snake_case,
	pascal_case,
	is_same,
	document,
	prefixes,
	can_pack,
	has_alias,
)

// A #Definitions is what files define. Everything has its whole name, such as "library.v1.Book", also within another
// message: "library.v1.Book.Size".
#Definitions = (
	packages = #Set[String],
	messages = #Map[String, #Message],
	enums    = #Map[String, #Enum],
	services = #Map[String, #Service],
)

// A #Message is a message, with its fields. 'order' is its place among the definitions of the text.
#Message = (name = String, comment = String, order = Int, fields = Array[#Field])

// A #Field is a field of a message. 'choice' is the name of the group of fields of which one at most is there, or
// empty.
#Field = (
	name      = String,
	number    = Int,
	type      = Type,
	label     = Label,
	is_packed = Bool,
	choice    = String,
	comment   = String,
)

// Label says whether a field is always there, says whether it is there, has to be written, or has several values.
Label = "plain" | "optional" | "required" | "repeated"

// Type is the type of a field: a scalar, a message or an enumeration by its name, or a map.
Type = Scalar | #Reference | #Dictionary

// Scalar is the type of one value that is not a message: a number, a Boolean, a text, or bytes.
Scalar =
	"double" | "float" | "int32" | "int64" | "uint32" | "uint64" | "sint32" | "sint64" | "fixed32" | "fixed64" |
	"sfixed32" | "sfixed64" | "bool" | "string" | "bytes"

// A #Reference is the whole name of a message or an enumeration.
#Reference = (String)

// A #Dictionary is a map: values by their keys.
#Dictionary = (key = Scalar, value = Scalar | #Reference)

// A #Enum is an enumeration, with the numbers of its values.
#Enum = (name = String, comment = String, order = Int, values = Array[(String, Int)])

// A #Service is a service, with its methods.
#Service = (name = String, comment = String, order = Int, methods = Array[#Method])

// A #Method is a method of a service. 'input' and 'output' are the whole names of messages, and 'is_query' says that a
// call changes nothing.
#Method = (
	name            = String,
	comment         = String,
	input           = String,
	output          = String,
	sends_several   = Bool,
	answers_several = Bool,
	is_query        = Bool,
)

// nothing is a #Definitions that defines nothing.
nothing = #Definitions(packages = sets.empty(), messages = maps.empty(), enums = maps.empty(), services = maps.empty())

// joined returns the definitions of both. For a name that both define, the definition of 'second' counts.
joined = (first : #Definitions, second : #Definitions) -> #Definitions {
	#Definitions(
		packages = sets.union(first.packages, second.packages),
		messages = maps.union(first.messages, second.messages),
		enums    = maps.union(first.enums, second.enums),
		services = maps.union(first.services, second.services),
	)
}

// ---- Names ----

// local_name returns the part of a name after the last dot.
local_name = (name : String) -> String { options.default_value(arrays.last(strings.split(name, ".")), "") }

// owner_of returns the part of a name before the last dot: what something is in.
owner_of = (name : String) -> String {
	parts = strings.split(name, ".")
	strings.join(arrays.take(parts, arrays.length(parts) - 1), ".")
}

// package_of returns the package in which something with this name is: the longest one that it begins with.
package_of = (definitions : #Definitions, name : String) -> String {
	owner = owner_of(name)
	@if(owner == "" || sets.contains(definitions.packages, owner), owner, package_of(definitions, owner))
}

// file_of returns the path of the file that defines something. A package is one file, but the types that come with
// Protocol Buffers are in the files that every implementation has.
file_of = (definitions : #Definitions, name : String) -> String {
	package_of(definitions, name)
	|> ("google.protobuf") {
		top = arrays.at(strings.split(name, "."), 2)
		file = top
			|> (_ : "Any" | "Duration" | "Empty" | "Timestamp") { strings.to_lower(top) }
			 & ("FieldMask") { "field_mask" }
			 & ("SourceContext") { "source_context" }
			 & (_ : "Struct" | "Value" | "ListValue" | "NullValue") { "struct" }
			 & (_ : "Api" | "Method" | "Mixin") { "api" }
			 & (_ : "Type" | "Field" | "Enum" | "EnumValue" | "Option" | "Syntax") { "type" }
			 & (_ ? strings.ends_with(top, "Value")) { "wrappers" }
			 & (_) { "descriptor" }
		"google/protobuf/" <> file <> ".proto"
	}
	 & ("") { "main.proto" }
	 & (package) { strings.replace(package, ".", "/") <> ".proto" }
}

// within returns the name of something that is in 'owner', or 'name' alone where the owner is empty.
within = (owner : String, name : String) -> String { @if(owner == "", name, owner <> "." <> name) }

// seek returns the whole name of the type that 'name' means at 'scope', which is the name of a message or a package, or
// '#None' if it means none. The first scope around it that has the first part of the name decides. 'has' says whether a
// type or a package has a name.
seek = [N](has : (String) <- (..N) -> Bool, scope : String, name : String) -> Option[String] {
	first = options.default_value(arrays.first(strings.split(name, ".")), "")
	only = (whole : String) { @if(has(whole), #Some(whole), #None()) }
	(first, scope)
	|> (("", _)) { only(strings.skip(name, 1)) }
	 & (_ ? has(within(scope, first))) { only(within(scope, name)) }
	 & ((_, "")) { #None() }
	 & (_) { seek(has, owner_of(scope), name) }
}

// A #Contents is what one file defines. 'inner' has the messages and the enumerations that are in a message or a
// package, in order, and 'imports' has the paths of the other files that these need. 'is_old' says whether the file
// needs the older form of the language, which can say that a field has to be written, and in which the first value of
// an enumeration can be another one than 0.
#Contents = (
	package  = String,
	services = Array[#Service],
	inner    = (String) -> Array[#Message | #Enum],
	imports  = Array[String],
	is_old   = Bool,
)

// contents_of returns what the file of a package defines: what 'is_own' accepts by its name.
contents_of = [N](definitions : #Definitions, package : String, is_own : (String) <- (..N) -> Bool) -> #Contents {
	messages = arrays.filter(maps.values(definitions.messages), (message) { is_own(message.name) })
	enums = arrays.filter(maps.values(definitions.enums), (enum) { is_own(enum.name) })
	services = arrays.filter(maps.values(definitions.services), (service) { is_own(service.name) })
	types : Array[#Message | #Enum] = arrays.append(messages, enums)
	in_order = arrays.sort_by(types, (type) { type.order })
	by_owner = maps.from_array(arrays.group_by(in_order, (type) { owner_of(type.name) }))
	fields = arrays.flat_map(messages, (message) { message.fields })
	used = arrays.choose(fields, (field) {
		field.type
		|> (#Reference(name)) { #Some(name) }
		 & (#Dictionary(value = #Reference(name), ..)) { #Some(name) }
		 & (_) { #None() }
	})
	called = arrays.flat_map(services, (service) {
		arrays.flat_map(service.methods, (method) { arrays.of(method.input, method.output) })
	})
	others = arrays.filter(arrays.distinct(arrays.append(used, called)), (name) { not(is_own(name)) })
	#Contents(
		package  = package,
		services = arrays.sort_by(services, (service) { service.order }),
		inner    = (owner : String) -> Array[#Message | #Enum] { maps.get_or(by_owner, owner, arrays.of()) },
		imports  = arrays.sort(arrays.distinct(arrays.map(others, (name) { file_of(definitions, name) }))),
		is_old   = arrays.exists(fields, (field) { field.label == "required" })
			|| arrays.exists(enums, (enum) { options.map(arrays.first(enum.values), ((_, number)) { number }) != #Some(0) }),
	)
}

// snake_case returns a name in snake case: "NoSuchBook" is "no_such_book", and what Protocol Buffers cannot write in a
// name is an underscore.
snake_case = (name : String) -> String {
	parted = regex.replace(regex.replace(name, "([A-Z]+)([A-Z][a-z])", "$1_$2"), "([a-z0-9])([A-Z])", "$1_$2")
	plain = strings.to_lower(regex.replace(parted, "[^0-9A-Za-z_]", "_"))
	@if(regex.is_match(plain, "^[0-9]"), "_" <> plain, plain)
}

// pascal_case returns a name in Pascal case: "find_book" is "FindBook".
pascal_case = (name : String) -> String {
	words = arrays.filter(regex.split(name, "[^0-9A-Za-z]+"), (word) { word != "" })
	strings.join(arrays.map(words, (word) { strings.to_upper(strings.take(word, 1)) <> strings.skip(word, 1) }), "")
}

// is_same reports whether two names are the same but for the way in which their words are parted: "display_name" and
// "displayName".
is_same = (first : String, second : String) -> Bool { letters(first) == letters(second) }

letters = (name : String) -> String { strings.to_lower(regex.replace(name, "[^0-9A-Za-z]", "")) }

// ---- The text ----

// What the text of a definition needs to know: whether a type or a package has a name, and whether several values of a
// type can be one field.
#Style = (contents = #Contents, has = (String) -> Bool, can_pack = (Type) -> Bool)

// document returns the text of the '.proto' file with the definitions of a package.
document = (definitions : #Definitions, package : String) -> String {
	contents = contents_of(definitions, package, (name) { package_of(definitions, name) == package })
	style = #Style(contents = contents, has = name_check(definitions), can_pack = (type) { can_pack(definitions, type) })
	imports = arrays.map(contents.imports, (path) { "import \"" <> path <> "\";" })
	parts = arrays.concat(arrays.of(
		arrays.of("syntax = \"" <> @if(contents.is_old, "proto2", "proto3") <> "\";"),
		@if(package == "", arrays.of(), arrays.of("package " <> package <> ";")),
		@if(arrays.is_empty(imports), arrays.of(), arrays.of(strings.join(imports, "\n"))),
		arrays.map(contents.services, (service) { service_text(style, service) }),
		types_in(style, package, margin = ""),
	))
	strings.join(parts, "\n\n") <> "\n"
}

// prefixes returns the names of packages and of those that they are in: "library.v1" is in "library".
prefixes = (packages : #Set[String]) -> #Set[String] {
	sets.from_array(arrays.flat_map(sets.to_array(packages), (package) {
		parts = strings.split(package, ".")
		arrays.map(arrays.range(1, arrays.length(parts) + 1), (count) { strings.join(arrays.take(parts, count), ".") })
	}))
}

// Whether a type has this name, or a package that has it or one within it.
name_check = (definitions : #Definitions) -> (String) -> Bool {
	packages = prefixes(definitions.packages)
	(name : String) -> Bool {
		maps.contains_key(definitions.messages, name) || maps.contains_key(definitions.enums, name)
			|| sets.contains(packages, name)
	}
}

// can_pack reports whether several values of a type can be one field: those that are written as numbers.
can_pack = (definitions : #Definitions, type : Type) -> Bool {
	type
	|> (_ : "string" | "bytes" | #Dictionary) { #False() }
	 & (#Reference(name)) { maps.contains_key(definitions.enums, name) }
	 & (_ : Scalar) { #True() }
}

comment_text = (comment : String, margin : String) -> String {
	@if(comment == "", "", {
		lines = arrays.map(strings.split(comment, "\n"), (line) { margin <> @if(line == "", "//", "// " <> line) <> "\n" })
		strings.join(lines, "")
	})
}

service_text = (style : #Style, service : #Service) -> String {
	methods = arrays.map(service.methods, (method : #Method) {
		side = (is_stream : Bool, name : String) {
			"(" <> @if(is_stream, "stream ", "") <> short_name(style, name, service.name) <> ")"
		}
		line = "  rpc " <> method.name <> side(method.sends_several, method.input)
			<> " returns " <> side(method.answers_several, method.output)
		end = @if(method.is_query, " {\n    option idempotency_level = NO_SIDE_EFFECTS;\n  }\n", ";\n")
		comment_text(method.comment, margin = "  ") <> line <> end
	})
	head = comment_text(service.comment, margin = "") <> "service " <> local_name(service.name)
	head <> " {\n" <> strings.join(methods, "\n") <> "}"
}

// The messages and the enumerations in a message or a package.
types_in = (style : #Style, owner : String, margin : String) -> Array[String] {
	arrays.map(
		style.contents.inner(owner),
		(message : #Message) { message_text(style, message, margin) } & (enum : #Enum) { enum_text(enum, margin) },
	)
}

// has_alias reports whether two values of an enumeration have the same number.
has_alias = (enum : #Enum) -> Bool {
	numbers = arrays.map(enum.values, ((_, number)) { number })
	arrays.length(arrays.distinct(numbers)) != arrays.length(numbers)
}

enum_text = (enum : #Enum, margin : String) -> String {
	values = arrays.map(enum.values, ((name, number)) { margin <> "  " <> name <> " = " <> show(number) <> ";\n" })
	alias = @if(has_alias(enum), margin <> "  option allow_alias = true;\n", "")
	head = comment_text(enum.comment, margin) <> margin <> "enum " <> local_name(enum.name)
	head <> " {\n" <> alias <> strings.join(values, "") <> margin <> "}"
}

// The fields in groups that follow each other: those of one choice, or those between two of them.
runs = (fields : Array[#Field]) -> Array[Array[#Field]] {
	starts = arrays.filter(arrays.range(0, arrays.length(fields)), (index) {
		index == 0 || arrays.at(fields, index).choice != arrays.at(fields, index - 1).choice
	})
	ends = arrays.append(arrays.skip(starts, 1), arrays.of(arrays.length(fields)))
	arrays.map(arrays.zip(starts, ends), ((start, end)) { arrays.slice(fields, start, end - start) })
}

message_text = (style : #Style, message : #Message, margin : String) -> String {
	deeper = margin <> "  "
	inner = types_in(style, message.name, deeper)
	lines = (fields : Array[#Field], margin : String) {
		strings.join(arrays.map(fields, (field) { field_text(style, field, margin, message.name) }), "")
	}
	fields = arrays.map(runs(message.fields), (group) {
		choice = arrays.at(group, 0).choice
		@if(
			choice == "",
			lines(group, deeper),
			deeper <> "oneof " <> choice <> " {\n" <> lines(group, deeper <> "  ") <> deeper <> "}\n",
		)
	})
	content = strings.join(arrays.append(arrays.map(inner, (text) { text <> "\n" }), fields), "\n")
	head = comment_text(message.comment, margin) <> margin <> "message " <> local_name(message.name)
	@if(content == "", head <> " {}", head <> " {\n" <> content <> margin <> "}")
}

field_text = (style : #Style, field : #Field, margin : String, owner : String) -> String {
	// A map has several entries, and a field of a choice can be absent, without a word that says so.
	label = (field.label, field.type)
		|> ((_, _ : #Dictionary)) { "" }
		 & (("repeated", _)) { "repeated " }
		 & (("required", _)) { "required " }
		 & ((label, _) ? field.choice == "" && { style.contents.is_old || label == "optional" }) { "optional " }
		 & (_) { "" }
	named = (name : String) { short_name(style, name, owner) }
	type = field.type
		|> (#Reference(name)) { named(name) }
		 & (#Dictionary(key, value)) {
			"map<" <> key <> ", " <> { value |> (#Reference(name)) { named(name) } & (scalar : Scalar) { scalar } } <> ">"
		 }
		 & (scalar : Scalar) { scalar }
	// Numbers are one field in the present form of the language, and one for each in the older one.
	packed = @if(
		field.label == "repeated" && style.can_pack(field.type) && field.is_packed == style.contents.is_old,
		" [packed = " <> @if(field.is_packed, "true", "false") <> "]",
		"",
	)
	head = comment_text(field.comment, margin) <> margin <> label <> type <> " " <> field.name
	head <> " = " <> show(field.number) <> packed <> ";\n"
}

// The shortest name that means the type at this place.
short_name = (style : #Style, name : String, owner : String) -> String {
	candidates = arrays.append(
		arrays.choose(arrays.of(owner, style.contents.package), (scope) {
			@if(strings.starts_with(name, scope <> "."), #Some(strings.skip(name, strings.length(scope) + 1)), #None())
		}),
		arrays.of(name),
	)
	arrays.find(candidates, (candidate) { seek(style.has, owner, candidate) == #Some(name) })
	|> options.default_value("." <> name)
}
