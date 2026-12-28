// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Protocol Buffers: data as few bytes, whose fields have numbers in place of names.
//
//     book = @schemas.of(#Book(id = schemas.int, title = schemas.string))
//     message = protobuf.message(book)
//     data = protobuf.encode(message, #Book(id = 7, title = "Emma"))
//     protobuf.decode(message, data)                                    // #Book(id = 7, title = "Emma")
//
// The definition of the message follows from the schema, and 'document' writes it for programs in other languages, as a
// '.proto' file. A field has the number of its place in the data, so a new member goes to the end. The names stay as they
// are, and these are the types:
//
// - 'schemas.int' is an 'int64', or an 'int32' if its bounds fit the 32 bits that one has. 'schemas.float' is a 'double'.
// - A record is a message, and a tuple is one with the fields 'item_1', 'item_2', and so on.
// - One of several cases is a message with a 'oneof'. Cases without members, and 'schemas.one_of' for words, are an 'enum'.
// - 'schemas.array' is a 'repeated' field, 'schemas.dictionary' is a 'map' whose keys are texts, and 'schemas.optional' is an
//   'optional' field.
// - 'time.schema' is a 'google.protobuf.Timestamp', and 'schemas.anything' is a 'string' with JSON.
//
// The other way around, 'parse' reads definitions that others have written, or your own, whose numbers then stay as they
// are whatever the order in the schema. The schema describes what your program wants to know of a message:
//
//     library = protobuf.parse(files.read("library.proto"))
//     message = protobuf.message(book, "library.v1.Book", library)
//
// A field that has no member is not read, and a member that has no field stops the program. Of the messages that come with
// Protocol Buffers, 'schemas.anything' reads a 'Value' or a 'Struct', and a number, a text, or a boolean its wrapper.

(
	std/collections/arrays,
	std/collections/maps,
	(if) = std/core,
	(Bytes) = std/data/bytes,
	definitions = (#Definitions) = std/data/protobuf/definitions,
	std/data/protobuf/derived,
	documents = (#InvalidDefinitions) = std/data/protobuf/documents,
	(#Format, #InvalidEncoding, format_of) = std/data/protobuf/formats,
	std/data/schemas,
	std/data/strings,
)

(
	#Message(..),
	message,
	encode,
	decode,
	#InvalidEncoding(..),
	#Definitions(..),
	#InvalidDefinitions(..),
	parse,
	document,
)

// Data of the type 'A' as a message. 'name' is the whole name of the message, with its package.
#Message = [A](name = String, schema = schemas.#Schema[A], definitions = #Definitions, format = #Format)

// The message for data that a schema describes. 'name' is its whole name, such as "library.v1.Book", and without one it is
// that of the data. Without definitions, they follow from the schema.
message = [A](schema : schemas.#Schema[A], name : String = "", known : #Definitions = definitions.nothing) -> #Message[A] {
	own = schemas.shape_name(schema.shape)
	asked = @if(name == "", @if(own == "", "Message", own), name)
	parts = strings.split(asked, ".")
	package = strings.join(arrays.take(parts, arrays.length(parts) - 1), ".")
	local = definitions.local_name(asked)
	// The name that is asked for is that of the message, whatever the data is called.
	shape = @if(own == local, schema.shape, unnamed(schema.shape))
	(found, whole) = @if(
		maps.is_empty(known.messages),
		derived.making(package, (making : derived.#Making) -> String { derived.message_of(making, shape, local) }),
		(known, asked),
	)
	#Message(name = whole, schema = schema, definitions = found, format = format_of(found, schema.shape, whole))
}

unnamed = (shape : schemas.Shape) -> schemas.Shape {
	shape |> (schemas.#Named(_, _, inner)) { inner } & (schemas.#Noted(inner, note)) { schemas.#Noted(unnamed(inner), note) } & (other) { other }
}

// The bytes of a value. A number that the field cannot hold, because its definition has fewer bits than the schema
// allows, is raised.
encode = [A](message : #Message[A], value : A) -> Bytes { message.format.write(schemas.encode(message.schema, value)) }

// The value that bytes hold. Bytes that are no such message are raised, and so is what the schema does not accept.
decode = [A](message : #Message[A], bytes : Bytes) -> A { schemas.decode(message.schema, message.format.read(bytes)) }

// The definitions of '.proto' files that use each other. The files of 'google/protobuf' that describe data are known.
parse = (..sources : String) -> #Definitions { documents.parse(arrays.of(..sources)) }

// The text of the '.proto' file with the definitions of a package, or of all that have none.
document = (known : #Definitions, package : String = "") -> String { definitions.document(known, package) }
