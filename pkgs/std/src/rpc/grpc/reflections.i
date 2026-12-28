// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What a server of gRPC tells about itself: the names of its services, and the definitions of all that they use.
//
// Not for other packages: import 'std/rpc/grpc'.

(
	std/collections/arrays,
	std/collections/maps,
	(if) = std/core,
	(Bytes) = std/data/bytes,
	std/data/protobuf,
	std/data/protobuf/definitions,
	std/data/protobuf/descriptors,
	std/data/schemas,
	std/data/strings,
	(catch, or_panic) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc/grpc/statuses,
)

(
	names,
	about,
)

// names are the names of the service. The first one is that of today.
names = arrays.of("grpc.reflection.v1.ServerReflection", "grpc.reflection.v1alpha.ServerReflection")

Extension = (containing_type = String, extension_number = Int)

// A #Question asks one thing, which the member after 'host' that it has says.
#Question = (
	host                          = String,
	file_by_filename              = Option[String],
	file_containing_symbol        = Option[String],
	file_containing_extension     = Option[Extension],
	all_extension_numbers_of_type = Option[String],
	list_services                 = Option[String],
)

#Answer = (
	valid_host               = String,
	original_request         = #Question,
	file_descriptor_response = Option[(file_descriptor_proto = Array[Bytes])],
	list_services_response   = Option[(service = Array[(name = String)])],
	error_response           = Option[(error_code = Int, error_message = String)],
)

question = @schemas.of[#Question]()

answer = @schemas.of[#Answer]()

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

// about returns the definitions of the service, and what answers a question about the services with these names, whose
// definitions are 'offered'.
about = (services : Array[String], offered : definitions.#Definitions) -> (definitions.#Definitions, (Bytes) <- (#Fail[statuses.#Status]) -> Bytes) {
	reflection = or_panic(() { protobuf.parse(..arrays.map(names, (name : String) -> String { source(definitions.owner_of(name)) })) })
	all = definitions.joined(offered, reflection)
	questions = protobuf.message(question, "grpc.reflection.v1.ServerReflectionRequest", reflection)
	answers = protobuf.message(answer, "grpc.reflection.v1.ServerReflectionResponse", reflection)
	file_format = descriptors.file_format(descriptors.file, "FileDescriptorProto")
	paths = descriptors.paths(all)
	// The files that a file needs, and itself.
	with_imports = (path : String, collected : Array[String]) -> Array[String] {
		@if(arrays.contains(collected, path), collected, {
			file = descriptors.descriptor(all, path)
			arrays.fold(file.dependency, arrays.append(collected, arrays.of(path)), (files : Array[String], dependency : String) -> Array[String] {
				with_imports(dependency, files)
			})
		})
	}
	encoded = (path : String) -> Bytes { or_panic(() { file_format.write(schemas.encode(descriptors.file, descriptors.descriptor(all, path))) }) }
	is_defined = (name : String) -> Bool {
		maps.contains_key(all.messages, name) || maps.contains_key(all.enums, name) || maps.contains_key(all.services, name)
	}
	reply = (question : #Question) -> #Answer {
		empty = #Answer(
			valid_host               = question.host,
			original_request         = question,
			file_descriptor_response = #None(),
			list_services_response   = #None(),
			error_response           = #None(),
		)
		missing = (what : String) -> #Answer {
			#Answer(..empty, error_response = #Some((error_code = statuses.not_found, error_message = "There is no " <> what <> ".")))
		}
		file = (path : String) -> #Answer {
			#Answer(..empty, file_descriptor_response = #Some((file_descriptor_proto = arrays.map(with_imports(path, arrays.of()), encoded))))
		}
		(question.list_services, question.file_by_filename, question.file_containing_symbol)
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
	(reflection, (data : Bytes) <- (_ : #Fail[statuses.#Status]) -> Bytes {
		catch(() { protobuf.decode(questions, data) })
		|> (#Ok(question)) { or_panic(() { protobuf.encode(answers, reply(question)) }) }
		 & (#Error(_ : protobuf.#InvalidEncoding | schemas.#Invalid)) { statuses.failure(statuses.internal, "The question cannot be read.") }
	})
}
