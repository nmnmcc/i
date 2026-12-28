// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Protocol Buffers: data as few bytes, whose fields have numbers in place of names.
//
//     book = @schemas.of(#Book(id = schemas.int, title = schemas.string))
//     message = protobuf.message(book)
//     data = protobuf.encode(message, #Book(id = 7, title = "Emma"))
//     protobuf.decode(message, data) // #Book(id = 7, title = "Emma")
//
// The definition of the message follows from the schema, and 'document' writes it for programs in other languages, as a
// '.proto' file. A field has the number of its place in the data, so a new member goes to the end. The names stay as
// they are, and these are the types:
//
// - 'schemas.int' is an 'int64', or an 'int32' if its bounds fit the 32 bits that one has. 'schemas.float' is a
//   'double'.
// - A record is a message, and a tuple is one with the fields 'item_1', 'item_2', and so on.
// - One of several cases is a message with a 'oneof'. Cases without members, and 'schemas.one_of' for words, are an
//   'enum'.
// - 'schemas.array' is a 'repeated' field, 'schemas.dictionary' is a 'map' whose keys are texts, and 'schemas.optional'
//   is an 'optional' field.
// - 'time.schema' is a 'google.protobuf.Timestamp', and 'schemas.anything' is a 'string' with JSON.
//
// The other way around, 'parse' reads definitions that others have written, or your own, whose numbers then stay as
// they are whatever the order in the schema. The schema describes what your program wants to know of a message:
//
//     library = protobuf.parse(files.read("library.proto"))
//     message = protobuf.message(book, name = "library.v1.Book", registry = library)
//
// A field that has no member is not read, and a member that has no field stops the program. Of the messages that come
// with Protocol Buffers, 'schemas.anything' reads a 'Value' or a 'Struct', and a number, a text, or a boolean its
// wrapper.

(
	std/collections/arrays,
	std/collections/maps,
	(if) = std/core,
	(Bytes) = std/data/bytes,
	(#Registry) = std/data/protobuf/definitions,
	std/data/protobuf/derived,
	(#InvalidDefinitions) = std/data/protobuf/documents,
	(#InvalidEncoding) = std/data/protobuf/formats,
	std/data/schemas,
	(#Some) = std/options,
)

(
	#Message(..),
	#Registry(..),
	#InvalidDefinitions(..),
	#InvalidEncoding(..),
	message,
	encode,
	decode,
	parse,
	document,
)

// A #Message is data of the type 'A' as a message. 'name' is the whole name of the message, with its package.
#Message = [A](name = String, schema = schemas.#Schema[A], definitions = #Registry, format = formats.#Format)

// message returns the message for data that a schema describes. 'name' is its whole name, such as "library.v1.Book",
// and without one it is that of the data. Without definitions, they follow from the schema. It stops the program where
// the schema and the definitions do not fit.
message = [A](schema : schemas.#Schema[A], name : String = "", registry : #Registry = definitions.nothing) -> #Message[A] {
	data_name = schemas.shape_name(schema.shape)
	full_name = @if(name == "", options.default_value(data_name, "Message"), name)
	local_name = definitions.local_name(full_name)
	// The name that is asked for is that of the message, whatever the data is called.
	shape = @if(data_name == #Some(local_name), schema.shape, unnamed(schema.shape))
	(its_definitions, its_name) = @if(
		maps.is_empty(registry.messages),
		derived.making(definitions.owner_of(full_name), (making : derived.#Making) -> String {
			derived.message_of(making, shape, local_name)
		}),
		(registry, full_name),
	)
	#Message(
		name        = its_name,
		schema      = schema,
		definitions = its_definitions,
		format      = formats.format_of(its_definitions, schema.shape, its_name),
	)
}

// The shape without its name, for a message that has another name than the data.
unnamed : (schemas.Shape) -> schemas.Shape =
	  (schemas.#Named(shape = inner, ..)) { inner }
	& (schemas.#Noted(inner, note)) { schemas.#Noted(unnamed(inner), note) }
	& (shape) { shape }

// encode returns the bytes of a value. It raises 'schemas.#Invalid' for a number that the field cannot hold, because
// its definition has fewer bits than the schema allows.
encode = [A](message : #Message[A], value : A) -> Bytes { message.format.write(schemas.encode(message.schema, value)) }

// decode returns the value that bytes hold. It raises '#InvalidEncoding' for bytes that are no such message, and
// 'schemas.#Invalid' for what the schema does not accept.
decode = [A](message : #Message[A], data : Bytes) -> A { schemas.decode(message.schema, message.format.read(data)) }

// parse returns the definitions of '.proto' files that use each other. The files of 'google/protobuf' that describe
// data are known. It raises '#InvalidDefinitions' for a text that is no such file.
parse = (..sources : String) -> #Registry { documents.parse(arrays.of(..sources)) }

// document returns the text of the '.proto' file with the definitions of a package, or of all that have none.
document = (registry : #Registry, package : String = "") -> String { definitions.document(registry, package) }
