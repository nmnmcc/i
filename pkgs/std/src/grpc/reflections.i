// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What a server of gRPC tells about itself: the names of its services, and the definitions of all that they use.

(
	std/arrays,
	(Bytes) = std/bytes,
	(if) = std/core,
	(catch, or_panic) = std/failures,
	(#Status, failure) = std/grpc/statuses,
	std/maps,
	(#None, #Some, Option) = std/options,
	std/protobuf,
	definitions = (#Definitions) = std/protobuf/definitions,
	std/protobuf/descriptors,
	(#Error, #Ok) = std/results,
	std/schema,
	std/strings,
)

(
	names,
	about,
)

// The service has two names. The first one is that of today.
names = arrays.of("grpc.reflection.v1.ServerReflection", "grpc.reflection.v1alpha.ServerReflection")

Extension = (containing_type = String, extension_number = Int)

// One of the members after the first one says what is asked.
#Question = (
	host                          = String,
	file_by_filename              = Option[String],
	file_containing_symbol        = Option[String],
	file_containing_extension     = Option[Extension],
	all_extension_numbers_of_type = Option[String],
	list_services                 = Option[String],
)

question = @schema.of(#Question(
	host                          = schema.string,
	file_by_filename              = schema.optional(schema.string),
	file_containing_symbol        = schema.optional(schema.string),
	file_containing_extension     = schema.optional(@schema.of((containing_type = schema.string, extension_number = schema.int))),
	all_extension_numbers_of_type = schema.optional(schema.string),
	list_services                 = schema.optional(schema.string),
))

#Answer = (
	valid_host               = String,
	original_request         = #Question,
	file_descriptor_response = Option[(file_descriptor_proto = Array[Bytes])],
	list_services_response   = Option[(service = Array[(name = String)])],
	error_response           = Option[(error_code = Int, error_message = String)],
)

answer = @schema.of(#Answer(
	valid_host               = schema.string,
	original_request         = question,
	file_descriptor_response = schema.optional(@schema.of((file_descriptor_proto = schema.array(schema.bytes)))),
	list_services_response   = schema.optional(@schema.of((service = schema.array(@schema.of((name = schema.string)))))),
	error_response           = schema.optional(@schema.of((error_code = schema.int, error_message = schema.string))),
))

source = (package : String) -> String {
	strings.join(arrays.of(
		"syntax = \"proto3\";",
		"package " <> package <> ";",
		"service ServerReflection {",
		"rpc ServerReflectionInfo(stream ServerReflectionRequest) returns (stream ServerReflectionResponse);",
		"}",
		"message ServerReflectionRequest {",
		"string host = 1;",
		"oneof message_request {",
		"string file_by_filename = 3;",
		"string file_containing_symbol = 4;",
		"ExtensionRequest file_containing_extension = 5;",
		"string all_extension_numbers_of_type = 6;",
		"string list_services = 7;",
		"}",
		"}",
		"message ExtensionRequest { string containing_type = 1; int32 extension_number = 2; }",
		"message ServerReflectionResponse {",
		"string valid_host = 1;",
		"ServerReflectionRequest original_request = 2;",
		"oneof message_response {",
		"FileDescriptorResponse file_descriptor_response = 4;",
		"ExtensionNumberResponse all_extension_numbers_response = 5;",
		"ListServiceResponse list_services_response = 6;",
		"ErrorResponse error_response = 7;",
		"}",
		"}",
		"message FileDescriptorResponse { repeated bytes file_descriptor_proto = 1; }",
		"message ExtensionNumberResponse { string base_type_name = 1; repeated int32 extension_number = 2; }",
		"message ListServiceResponse { repeated ServiceResponse service = 1; }",
		"message ServiceResponse { string name = 1; }",
		"message ErrorResponse { int32 error_code = 1; string error_message = 2; }",
	), "\n")
}

// The definitions of the service, and what answers a question about the services with these names.
about = (services : Array[String], known : #Definitions) -> (#Definitions, (Bytes) <- (#Fail[#Status]) -> Bytes) {
	own = or_panic(() { protobuf.parse(..arrays.map(names, (name : String) -> String { source(definitions.owner_of(name)) })) })
	all = definitions.joined(known, own)
	asked = protobuf.message(question, "grpc.reflection.v1.ServerReflectionRequest", own)
	told = protobuf.message(answer, "grpc.reflection.v1.ServerReflectionResponse", own)
	format = descriptors.file_format(descriptors.file, "FileDescriptorProto")
	paths = descriptors.paths(all)
	// The files that a file needs, and itself.
	with_imports = (path : String, found : Array[String]) -> Array[String] {
		@if(arrays.contains(found, path), found, {
			file = descriptors.descriptor(all, path)
			arrays.fold(file.dependency, arrays.append(found, arrays.of(path)), (found : Array[String], path : String) -> Array[String] { with_imports(path, found) })
		})
	}
	encoded = (path : String) -> Bytes { or_panic(() { format.write(schema.encode(descriptors.file, descriptors.descriptor(all, path))) }) }
	is_defined = (name : String) -> Bool {
		maps.contains_key(all.messages, name) || maps.contains_key(all.enums, name) || maps.contains_key(all.services, name)
	}
	reply = (given : #Question) -> #Answer {
		empty = #Answer(
			valid_host               = given.host,
			original_request         = given,
			file_descriptor_response = #None(),
			list_services_response   = #None(),
			error_response           = #None(),
		)
		missing = (what : String) -> #Answer { #Answer(..empty, error_response = #Some((error_code = 5, error_message = "There is no " <> what <> "."))) }
		file = (path : String) -> #Answer {
			#Answer(..empty, file_descriptor_response = #Some((file_descriptor_proto = arrays.map(with_imports(path, arrays.of()), encoded))))
		}
		(given.list_services, given.file_by_filename, given.file_containing_symbol)
		|> ((#Some(_), _, _)) {
			listed = arrays.map(arrays.sort(arrays.append(services, names)), (name : String) -> (name = String) { (name = name) })
			#Answer(..empty, list_services_response = #Some((service = listed)))
		}
		 & ((_, #Some(path), _)) { @if(arrays.contains(paths, path), file(path), missing("file '" <> path <> "'")) }
		 & ((_, _, #Some(symbol))) {
			// The name can be that of a method or a field, which is in the file of its service or its message.
			arrays.find(arrays.of(symbol, definitions.owner_of(symbol)), is_defined)
			|> (#Some(name)) { file(definitions.file_of(all, name)) }
			 & (#None()) { missing("symbol '" <> symbol <> "'") }
		 }
		 & (_) { missing("extension") }
	}
	(own, (data : Bytes) <- (_ : #Fail[#Status]) -> Bytes {
		catch(() { protobuf.decode(asked, data) })
		|> (#Ok(given)) { or_panic(() { protobuf.encode(told, reply(given)) }) }
		 & (#Error(_)) { failure(13, "The question cannot be read.") }
	})
}
