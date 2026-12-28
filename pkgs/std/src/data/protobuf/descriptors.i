// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Definitions as messages, which is how programs tell each other about them: 'google.protobuf.FileDescriptorProto'. Not
// for other packages: import 'std/data/protobuf'.

(
	std/collections/arrays,
	std/collections/maps,
	(if, not) = std/core,
	(#Dictionary, #Enum, #Field, #Message, #Reference, #Registry, #Service) = std/data/protobuf/definitions,
	std/data/protobuf/documents,
	std/data/protobuf/formats,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
)

(
	#File(..),
	file,
	file_format,
	paths,
	descriptor,
)

// A #File is a file as 'google.protobuf.FileDescriptorProto' describes it, with the names of its fields there.
#File = (
	name         = String,
	package      = String,
	dependency   = Array[String],
	message_type = Array[#Type],
	enum_type    = Array[#Choices],
	service      = Array[#ServiceDescriptor],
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

#ServiceDescriptor = (name = String, method = Array[#Procedure])

#Procedure = (
	name             = String,
	input_type       = String,
	output_type      = String,
	options          = Option[(idempotency_level = Int)],
	client_streaming = Bool,
	server_streaming = Bool,
)

name_or_empty = schemas.default(schemas.string, "")

flag_or_false = schemas.default(schemas.bool, #False())

choices = @schemas.of(#Choices(
	name    = name_or_empty,
	value   = schemas.array(@schemas.of((name = name_or_empty, number = schemas.default(schemas.int, 0)))),
	options = schemas.optional(@schemas.of((allow_alias = flag_or_false))),
))

part = @schemas.of(#Part(
	name            = name_or_empty,
	number          = schemas.int,
	label           = schemas.default(schemas.int, 1),
	type            = schemas.default(schemas.int, 0),
	type_name       = schemas.optional(schemas.string),
	oneof_index     = schemas.optional(schemas.int),
	json_name       = name_or_empty,
	options         = schemas.optional(@schemas.of((packed = schemas.optional(schemas.bool)))),
	proto3_optional = schemas.optional(schemas.bool),
))

message_type = () -> schemas.#Schema[#Type] {
	@schemas.of(#Type(
		name        = name_or_empty,
		field       = schemas.array(part),
		nested_type = schemas.array(schemas.lazy(message_type)),
		enum_type   = schemas.array(choices),
		options     = schemas.optional(@schemas.of((map_entry = flag_or_false))),
		oneof_decl  = schemas.array(@schemas.of((name = name_or_empty))),
	))
}

procedure = @schemas.of(#Procedure(
	name             = name_or_empty,
	input_type       = name_or_empty,
	output_type      = name_or_empty,
	options          = schemas.optional(@schemas.of((idempotency_level = schemas.default(schemas.int, 0)))),
	client_streaming = flag_or_false,
	server_streaming = flag_or_false,
))

// file is the schema of a 'google.protobuf.FileDescriptorProto'.
file = @schemas.of(#File(
	name         = name_or_empty,
	package      = name_or_empty,
	dependency   = schemas.array(schemas.string),
	message_type = schemas.array(message_type()),
	enum_type    = schemas.array(choices),
	service      = schemas.array(@schemas.of(#ServiceDescriptor(name = name_or_empty, method = schemas.array(procedure)))),
	syntax       = schemas.default(schemas.string, "proto2"),
))

// The part of 'google/protobuf/descriptor.proto' that says what a program needs to know to call another.
descriptor_source = strings.join(arrays.of(
	"syntax = \"proto2\";",
	"package google.protobuf;",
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

// file_format returns the format of the message 'message' of 'google/protobuf/descriptor.proto', for data of the
// schema.
file_format = [A](described : schemas.#Schema[A], message : String) -> formats.#Format {
	registry = catch(() { documents.parse(arrays.of(descriptor_source)) })
		|> (#Ok(parsed)) { parsed }
		 & (#Error(invalid)) { panic("descriptors.file_format: the definition of definitions is wrong: " <> invalid.message) }
	formats.format_of(registry, described.shape, "google.protobuf." <> message)
}

// paths returns the paths of all files of the definitions.
paths = (registry : #Registry) -> Array[String] {
	arrays.distinct(arrays.map(names(registry), (name) { definitions.file_of(registry, name) }))
}

names = (registry : #Registry) -> Array[String] {
	arrays.concat(arrays.of(maps.keys(registry.messages), maps.keys(registry.enums), maps.keys(registry.services)))
}

// descriptor returns the file of the definitions with this path.
descriptor = (registry : #Registry, path : String) -> #File {
	is_own = (name : String) { definitions.file_of(registry, name) == path }
	package = options.map(arrays.find(names(registry), is_own), (name) { definitions.package_of(registry, name) })
	contents = definitions.contents_of(registry, options.default_value(package, ""), is_own)
	#File(
		name         = path,
		package      = contents.package,
		dependency   = contents.imports,
		message_type = types_in(registry, contents, contents.package),
		enum_type    = enums_in(contents, contents.package),
		service      = arrays.map(contents.services, service_of),
		syntax       = @if(contents.is_old, "proto2", "proto3"),
	)
}

types_in = (registry : #Registry, contents : definitions.#File, owner : String) -> Array[#Type] {
	arrays.choose(
		contents.inner(owner),
		(message : #Message) { #Some(type_of(registry, contents, message)) } & (_ : #Enum) { #None() },
	)
}

enums_in = (contents : definitions.#File, owner : String) -> Array[#Choices] {
	arrays.choose(
		contents.inner(owner),
		(enum : #Enum) {
			values = arrays.map(enum.values, ((name, number)) { (name = name, number = number) })
			aliased = @if(definitions.has_alias(enum), #Some((allow_alias = #True())), #None())
			#Some(#Choices(name = definitions.local_name(enum.name), value = values, options = aliased))
		} & (_ : #Message) { #None() },
	)
}

service_of = (service : #Service) -> #ServiceDescriptor {
	#ServiceDescriptor(name = definitions.local_name(service.name), method = arrays.map(service.methods, (method) {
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

type_of = (registry : #Registry, contents : definitions.#File, message : #Message) -> #Type {
	choice_names = arrays.distinct(arrays.choose(message.fields, (field) { field.choice }))
	// In the present form of the language, a field that can be absent is the only one of a choice.
	is_alone = (field : #Field) { not(contents.is_old) && field.label == "optional" && field.choice == #None() }
	alone = arrays.map(arrays.filter(message.fields, is_alone), (field) { "_" <> field.name })
	all_choices = arrays.append(choice_names, alone)
	place_of = (choice : String) { arrays.find_index(all_choices, (other) { other == choice }) }
	entries = arrays.choose(message.fields, (field) {
		field.type |> (#Dictionary(key, value)) { #Some(entry_of(registry, field.name, key, value)) } & (_) { #None() }
	})
	#Type(
		name = definitions.local_name(message.name),
		field = arrays.map(message.fields, (field) {
			(number, type) = field.type
				|> (_ : #Dictionary) { (11, #Some("." <> message.name <> "." <> entry_name(field.name))) }
				 & (type : definitions.Scalar | #Reference) { number_of(registry, type) }
			packs = field.label == "repeated" && definitions.can_pack(registry, field.type) && field.is_packed == contents.is_old
			#Part(
				name   = field.name,
				number = field.number,
				label  = field.label
					|> ("repeated") { 3 }
					 & ("required") { 2 }
					 & (_ : "plain" | "optional") { 1 },
				type            = number,
				type_name       = type,
				oneof_index     = @if(is_alone(field), #Some("_" <> field.name), field.choice) |> options.flat_map(place_of),
				json_name       = json_name(field.name),
				options         = @if(packs, #Some((packed = #Some(field.is_packed))), #None()),
				proto3_optional = @if(is_alone(field), #Some(#True()), #None()),
			)
		}),
		nested_type = arrays.append(types_in(registry, contents, message.name), entries),
		enum_type   = enums_in(contents, message.name),
		options     = #None(),
		oneof_decl  = arrays.map(all_choices, (choice) { (name = choice) }),
	)
}

// A map is written as a message for each of its entries.
entry_of = (
	registry : #Registry,
	name     : String,
	key      : definitions.Scalar,
	value    : definitions.Scalar | #Reference,
) -> #Type {
	entry_field = (name : String, number : Int, type : definitions.Scalar | #Reference) {
		(kind, type_name) = number_of(registry, type)
		#Part(
			name            = name,
			number          = number,
			label           = 1,
			type            = kind,
			type_name       = type_name,
			oneof_index     = #None(),
			json_name       = name,
			options         = #None(),
			proto3_optional = #None(),
		)
	}
	#Type(
		name        = entry_name(name),
		field       = arrays.of(entry_field("key", 1, key), entry_field("value", 2, value)),
		nested_type = arrays.of(),
		enum_type   = arrays.of(),
		options     = #Some((map_entry = #True())),
		oneof_decl  = arrays.of(),
	)
}

entry_name = (name : String) -> String { definitions.to_pascal_case(name) <> "Entry" }

// "display_name" is "displayName".
json_name = (name : String) -> String {
	words = arrays.map_indexed(strings.split(name, "_"), (index, word) {
		@if(index == 0, word, strings.to_upper(strings.take(word, 1)) <> strings.skip(word, 1))
	})
	strings.join(words, "")
}

number_of = (registry : #Registry, type : definitions.Scalar | #Reference) -> (Int, Option[String]) {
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
		 & (#Reference(name)) { @if(maps.contains_key(registry.enums, name), 14, 11) }
		 & ("bytes") { 12 }
		 & ("uint32") { 13 }
		 & ("sfixed32") { 15 }
		 & ("sfixed64") { 16 }
		 & ("sint32") { 17 }
		 & ("sint64") { 18 }
	(number, type |> (#Reference(name)) { #Some("." <> name) } & (_) { #None() })
}
