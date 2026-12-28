// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Definitions as messages, which is how programs tell each other about them: 'google.protobuf.FileDescriptorProto'.

(
	std/collections/arrays,
	std/collections/maps,
	(if, not) = std/core,
	(#Contents, #Definitions, #Dictionary, #Enum, #Field, #Message, #Reference, #Service, Scalar, can_pack, contents_of, file_of, has_alias, local_name, package_of, pascal_case) = std/data/protobuf/definitions,
	std/data/protobuf/documents,
	(#Format, format_of) = std/data/protobuf/formats,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
)

(
	#File(..),
	#Type(..),
	#Part(..),
	#Choices(..),
	file,
	files,
	file_format,
	paths,
	descriptor,
)

#File = (
	name         = String,
	package      = String,
	dependency   = Array[String],
	message_type = Array[#Type],
	enum_type    = Array[#Choices],
	service      = Array[#Procedures],
	syntax       = String,
)

#Type = (
	name        = String,
	field       = Array[#Part],
	nested_type = Array[#Type],
	enum_type   = Array[#Choices],
	options     = Option[(map_entry = Bool)],
	oneof_decl  = Array[(name = String)],
)

#Part = (
	name            = String,
	number          = Int,
	label           = Int,
	type            = Int,
	type_name       = Option[String],
	oneof_index     = Option[Int],
	json_name       = String,
	options         = Option[(packed = Option[Bool])],
	proto3_optional = Option[Bool],
)

#Choices = (name = String, value = Array[(name = String, number = Int)], options = Option[(allow_alias = Bool)])

#Procedures = (name = String, method = Array[#Procedure])

#Procedure = (
	name             = String,
	input_type       = String,
	output_type      = String,
	options          = Option[(idempotency_level = Int)],
	client_streaming = Bool,
	server_streaming = Bool,
)

name = schemas.default(schemas.string, "")

flag = schemas.default(schemas.bool, #False())

choices = @schemas.of(#Choices(
	name    = name,
	value   = schemas.array(@schemas.of((name = name, number = schemas.default(schemas.int, 0)))),
	options = schemas.optional(@schemas.of((allow_alias = flag))),
))

part = @schemas.of(#Part(
	name            = name,
	number          = schemas.int,
	label           = schemas.default(schemas.int, 1),
	type            = schemas.default(schemas.int, 0),
	type_name       = schemas.optional(schemas.string),
	oneof_index     = schemas.optional(schemas.int),
	json_name       = name,
	options         = schemas.optional(@schemas.of((packed = schemas.optional(schemas.bool)))),
	proto3_optional = schemas.optional(schemas.bool),
))

message_type = () -> schemas.#Schema[#Type] {
	@schemas.of(#Type(
		name        = name,
		field       = schemas.array(part),
		nested_type = schemas.array(schemas.lazy(message_type)),
		enum_type   = schemas.array(choices),
		options     = schemas.optional(@schemas.of((map_entry = flag))),
		oneof_decl  = schemas.array(@schemas.of((name = name))),
	))
}

procedure = @schemas.of(#Procedure(
	name             = name,
	input_type       = name,
	output_type      = name,
	options          = schemas.optional(@schemas.of((idempotency_level = schemas.default(schemas.int, 0)))),
	client_streaming = flag,
	server_streaming = flag,
))

file = @schemas.of(#File(
	name         = name,
	package      = name,
	dependency   = schemas.array(schemas.string),
	message_type = schemas.array(message_type()),
	enum_type    = schemas.array(choices),
	service      = schemas.array(@schemas.of(#Procedures(name = name, method = schemas.array(procedure)))),
	syntax       = schemas.default(schemas.string, "proto2"),
))

// Several files, as 'google.protobuf.FileDescriptorSet' has them.
files = @schemas.of((file = schemas.array(file)))

// The part of 'google/protobuf/descriptor.proto' that says what a program needs to know to call another.
own = strings.join(arrays.of(
	"syntax = \"proto2\";",
	"package google.protobuf;",
	"message FileDescriptorSet { repeated FileDescriptorProto file = 1; }",
	"message FileDescriptorProto {",
	"optional string name = 1;",
	"optional string package = 2;",
	"repeated string dependency = 3;",
	"repeated DescriptorProto message_type = 4;",
	"repeated EnumDescriptorProto enum_type = 5;",
	"repeated ServiceDescriptorProto service = 6;",
	"optional string syntax = 12;",
	"}",
	"message DescriptorProto {",
	"optional string name = 1;",
	"repeated FieldDescriptorProto field = 2;",
	"repeated DescriptorProto nested_type = 3;",
	"repeated EnumDescriptorProto enum_type = 4;",
	"optional MessageOptions options = 7;",
	"repeated OneofDescriptorProto oneof_decl = 8;",
	"}",
	"message MessageOptions { optional bool map_entry = 7; }",
	"message OneofDescriptorProto { optional string name = 1; }",
	"message FieldDescriptorProto {",
	"optional string name = 1;",
	"optional int32 number = 3;",
	"optional int32 label = 4;",
	"optional int32 type = 5;",
	"optional string type_name = 6;",
	"optional FieldOptions options = 8;",
	"optional int32 oneof_index = 9;",
	"optional string json_name = 10;",
	"optional bool proto3_optional = 17;",
	"}",
	"message FieldOptions { optional bool packed = 2; }",
	"message EnumDescriptorProto {",
	"optional string name = 1;",
	"repeated EnumValueDescriptorProto value = 2;",
	"optional EnumOptions options = 3;",
	"}",
	"message EnumOptions { optional bool allow_alias = 2; }",
	"message EnumValueDescriptorProto { optional string name = 1; optional int32 number = 2; }",
	"message ServiceDescriptorProto { optional string name = 1; repeated MethodDescriptorProto method = 2; }",
	"message MethodDescriptorProto {",
	"optional string name = 1;",
	"optional string input_type = 2;",
	"optional string output_type = 3;",
	"optional MethodOptions options = 4;",
	"optional bool client_streaming = 5;",
	"optional bool server_streaming = 6;",
	"}",
	"message MethodOptions { optional int32 idempotency_level = 34; }",
), "\n")

// The format of a file, or of several.
file_format = [A](described : schemas.#Schema[A], message : String) -> #Format {
	parsed = catch(() { documents.parse(arrays.of(own)) })
		|> (#Ok(known)) { known }
		 & (#Error(e)) { panic("protobuf: the definition of definitions is wrong: " <> e.message) }
	format_of(parsed, described.shape, "google.protobuf." <> message)
}

// The paths of all files.
paths = (definitions : #Definitions) -> Array[String] {
	arrays.distinct(arrays.map(names(definitions), (name : String) -> String { file_of(definitions, name) }))
}

names = (definitions : #Definitions) -> Array[String] {
	arrays.concat(arrays.of(maps.keys(definitions.messages), maps.keys(definitions.enums), maps.keys(definitions.services)))
}

// The file with this path.
descriptor = (definitions : #Definitions, path : String) -> #File {
	is_own = (name : String) -> Bool { file_of(definitions, name) == path }
	package = options.map(arrays.find(names(definitions), is_own), (name : String) -> String { package_of(definitions, name) })
	contents = contents_of(definitions, options.default_value(package, ""), is_own)
	#File(
		name         = path,
		package      = contents.package,
		dependency   = contents.imports,
		message_type = types_in(definitions, contents, contents.package),
		enum_type    = enums_in(contents, contents.package),
		service      = arrays.map(contents.services, service_of),
		syntax       = @if(contents.is_old, "proto2", "proto3"),
	)
}

types_in = (definitions : #Definitions, contents : #Contents, owner : String) -> Array[#Type] {
	arrays.choose(contents.inner(owner), (message : #Message) -> Option[#Type] { #Some(type_of(definitions, contents, message)) } & (_) -> Option[#Type] { #None() })
}

enums_in = (contents : #Contents, owner : String) -> Array[#Choices] {
	arrays.choose(contents.inner(owner), (enum : #Enum) -> Option[#Choices] {
		values = arrays.map(enum.values, ((name : String, number : Int)) -> (name = String, number = Int) { (name = name, number = number) })
		#Some(#Choices(name = local_name(enum.name), value = values, options = @if(has_alias(enum), #Some((allow_alias = #True())), #None())))
	} & (_) -> Option[#Choices] { #None() })
}

service_of = (service : #Service) -> #Procedures {
	#Procedures(name = local_name(service.name), method = arrays.map(service.methods, (method) -> #Procedure {
		#Procedure(
			name             = method.name,
			input_type       = "." <> method.input,
			output_type      = "." <> method.output,
			options          = @if(method.is_query, #Some((idempotency_level = 1)), #None()),
			client_streaming = method.sends_several,
			server_streaming = method.answers_several,
		)
	}))
}

type_of = (definitions : #Definitions, contents : #Contents, message : #Message) -> #Type {
	choices = arrays.filter(
		arrays.distinct(arrays.map(message.fields, (field : #Field) -> String { field.choice })),
		(choice : String) -> Bool { choice != "" },
	)
	// In the present form of the language, a field that can be absent is the only one of a choice.
	is_alone = (field : #Field) -> Bool { not(contents.is_old) && field.label == "optional" && field.choice == "" }
	alone = arrays.map(arrays.filter(message.fields, is_alone), (field : #Field) -> String { "_" <> field.name })
	all_choices = arrays.append(choices, alone)
	place_of = (choice : String) -> Option[Int] { arrays.find_index(all_choices, (other : String) -> Bool { other == choice }) }
	entries = arrays.choose(message.fields, (field : #Field) -> Option[#Type] {
		field.type |> (#Dictionary(key, value)) { #Some(entry_of(definitions, field.name, key, value)) } & (_) { #None() }
	})
	#Type(
		name = local_name(message.name),
		field = arrays.map(message.fields, (field : #Field) -> #Part {
			(number, type) = field.type
				|> (_ : #Dictionary) { (11, #Some("." <> message.name <> "." <> entry_name(field.name))) }
				 & (type : Scalar | #Reference) { number_of(definitions, type) }
			packs = field.label == "repeated" && can_pack(definitions, field.type) && field.is_packed == contents.is_old
			#Part(
				name            = field.name,
				number          = field.number,
				label           = field.label |> ("repeated") { 3 } & ("required") { 2 } & (_) { 1 },
				type            = number,
				type_name       = type,
				oneof_index     = place_of(@if(is_alone(field), "_" <> field.name, field.choice)),
				json_name       = json_name(field.name),
				options         = @if(packs, #Some((packed = #Some(field.is_packed))), #None()),
				proto3_optional = @if(is_alone(field), #Some(#True()), #None()),
			)
		}),
		nested_type = arrays.append(types_in(definitions, contents, message.name), entries),
		enum_type   = enums_in(contents, message.name),
		options     = #None(),
		oneof_decl  = arrays.map(all_choices, (choice : String) -> (name = String) { (name = choice) }),
	)
}

// A map is written as a message for each of its entries.
entry_of = (definitions : #Definitions, name : String, key : Scalar, value : Scalar | #Reference) -> #Type {
	part = (name : String, number : Int, type : Scalar | #Reference) -> #Part {
		(kind, type_name) = number_of(definitions, type)
		#Part(name = name, number = number, label = 1, type = kind, type_name = type_name, oneof_index = #None(), json_name = name, options = #None(), proto3_optional = #None())
	}
	#Type(
		name        = entry_name(name),
		field       = arrays.of(part("key", 1, key), part("value", 2, value)),
		nested_type = arrays.of(),
		enum_type   = arrays.of(),
		options     = #Some((map_entry = #True())),
		oneof_decl  = arrays.of(),
	)
}

entry_name = (name : String) -> String { pascal_case(name) <> "Entry" }

// "display_name" is "displayName".
json_name = (name : String) -> String {
	words = arrays.map_indexed(strings.split(name, "_"), (index : Int, word : String) -> String {
		@if(index == 0, word, strings.to_upper(strings.take(word, 1)) <> strings.skip(word, 1))
	})
	strings.join(words, "")
}

number_of = (definitions : #Definitions, type : Scalar | #Reference) -> (Int, Option[String]) {
	number = type
		|> ("double") { 1 }
		 & ("float") { 2 }
		 & ("int64") { 3 }
		 & ("uint64") { 4 }
		 & ("int32") { 5 }
		 & ("fixed64") { 6 }
		 & ("fixed32") { 7 }
		 & ("bool") { 8 }
		 & ("string") { 9 }
		 & (#Reference(name)) { @if(maps.contains_key(definitions.enums, name), 14, 11) }
		 & ("bytes") { 12 }
		 & ("uint32") { 13 }
		 & ("sfixed32") { 15 }
		 & ("sfixed64") { 16 }
		 & ("sint32") { 17 }
		 & ("sint64") { 18 }
	(number, type |> (#Reference(name)) { #Some("." <> name) } & (_) { #None() })
}
