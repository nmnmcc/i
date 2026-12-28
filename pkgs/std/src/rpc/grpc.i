// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The procedures of 'std/rpc' as gRPC, whose messages are Protocol Buffers:
//
//     library = grpc.service("library.v1.Library", handlers)
//     server.listen(grpc.handler(library, grpc.reflection(library)), 8080)
//
//     rpc.call(find_book, (id = 7)) <- (grpc.client("http://localhost:8080", "library.v1.Library"))
//
// The handler is one of HTTP like any other, so it can share a port: 'is_call' says of a request whether it is one of
// gRPC. gRPC needs HTTP/2, which a server of this library always speaks. A browser cannot, and uses gRPC-Web, which the
// same handler answers with any version of HTTP.
//
// The procedure 'find_book' is the method 'FindBook'. Its input and its output are messages, which follow from the
// schemas as 'std/data/protobuf' says: a record that 'schemas.named' or its type names has this name, and anything else
// is a 'FindBookRequest' or a 'FindBookResponse'. A subscription answers with a stream of messages. 'document' writes
// all this as a '.proto' file, from which others make their clients. To keep the numbers of the fields whatever the
// schemas do, keep this file, and give it to 'service' and 'client':
//
//     definitions = protobuf.parse(files.read("library.proto"))
//     grpc.service("library.v1.Library", handlers, definitions)
//
// In the same way, a procedure describes a method of a service that somebody else has written.
//
// An error has the code that belongs to its status, such as NOT_FOUND for 404, and its data as a message in the details
// of the status. An input that does not fit has the code INVALID_ARGUMENT, and a 'google.rpc.BadRequest'. A call ends
// when the time is over that the caller gives it, or when the caller leaves, and its work is cancelled.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/protobuf,
	std/data/protobuf/definitions,
	std/data/schemas,
	std/data/strings,
	(catch, or_panic, raise) = std/failures,
	(#Http, #Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Remote) = std/rpc,
	std/rpc/api,
	std/rpc/grpc/calls,
	std/rpc/grpc/frames,
	std/rpc/grpc/methods,
	std/rpc/grpc/reflections,
	std/rpc/grpc/statuses,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	#Service,
	service,
	reflection,
	is_call,
	handler,
	document,
	client,
)

// ---- The side that answers ----

// A #Service is the methods of a service by their paths, with their definitions.
#Service = [N](names = Array[String], definitions = definitions.#Registry, methods = #Map[String, #Method[(..N)]])

// #Method is what answers a call. The first function passes every message of the caller to its argument, and 'send'
// takes each answer. A method that does not stream has one answer, which is known when 'serve' returns.
#Method = [N](
	streams = Bool,
	serve   = (((Bytes) -> ()) <- (#Fail[statuses.#Status]) -> (), (Bytes) -> ()) <- (..N, #Fail[statuses.#Status]) -> (),
)

// service returns the service that answers with 'handlers'. 'name' is its whole name, with its package. Without
// definitions, they follow from the procedures. It panics where the definitions do not fit the procedures.
service = [N](
	name     : String,
	handlers : Array[rpc.#Handler[(..N)]],
	registry : definitions.#Registry = definitions.nothing,
) -> #Service[(..N)] {
	by_name = rpc.by_name(handlers)
	abouts = arrays.map(handlers, (handler : rpc.#Handler[(..N)]) -> rpc.#About { handler.about })
	described = @if(maps.is_empty(registry.services), methods.derived_from(name, abouts), registry)
	#Service(
		names       = arrays.of(name),
		definitions = described,
		methods = maps.from_array(arrays.map(maps.values(by_name), (handler : rpc.#Handler[(..N)]) -> (String, #Method[(..N)]) {
			wire = methods.wire_of(described, name, handler.about, "grpc.service")
			(wire.path, method(wire, handler))
		})),
	)
}

method = [N](wire : methods.#Wire, handler : rpc.#Handler[(..N)]) -> #Method[(..N)] {
	#Method(
		streams = handler.about.kind == "subscription",
		serve = (each : ((Bytes) -> ()) <- (#Fail[statuses.#Status]) -> (), send : (Bytes) -> ()) <- (_ : #Fail[statuses.#Status]) -> () {
			work = catch(() { handler.accept(wire.input.read(only(each))) })
				|> (#Ok(work)) { work }
				 & (#Error(protobuf.#InvalidEncoding(message))) { statuses.failure(statuses.internal, message) }
				 & (#Error(schemas.#Invalid(issues))) { raise(statuses.invalid(issues)) }
				 & (#Error(status : statuses.#Status)) { raise(status) }
			// An answer that the definition does not take is a mistake of this side.
			answer = (output : Json) { send(or_panic(() { wire.output.write(output) })) }
			catch(() { work(answer) })
			|> (#Ok(_)) { () }
			 & (#Error(failed : rpc.#Failed)) { raise(methods.status_for(wire, failed)) }
		},
	)
}

// only returns the only message of a caller, and fails the call if there is none, or more than one.
only = (each : ((Bytes) -> ()) <- (#Fail[statuses.#Status]) -> ()) <- (_ : #Fail[statuses.#Status]) -> Bytes {
	states.cell(#None(), (read : () -> Option[Bytes], write : (Option[Bytes]) -> (), _ : ((Option[Bytes]) -> Option[Bytes]) -> Option[Bytes]) -> Bytes {
		each(bound((message : Bytes) -> () {
			@if(
				options.is_some(read()),
				statuses.failure(statuses.unimplemented, "The call has several messages, and the method takes one."),
				write(#Some(message)),
			)
		}))
		options.default_with(read(), () {
			statuses.failure(statuses.unimplemented, "The call has no message, and the method takes one.")
		})
	})
}

// reflection returns the service with which a client asks what these services offer, such as 'grpcurl'. It answers both
// names that clients know it by.
reflection = [N](..services : #Service[(..N)]) -> #Service[()] {
	listed = arrays.of(..services)
	offered = arrays.fold(listed, definitions.nothing, (all : definitions.#Registry, service : #Service[(..N)]) -> definitions.#Registry {
		definitions.join(all, service.definitions)
	})
	names = arrays.flat_map(listed, (service : #Service[(..N)]) -> Array[String] { service.names })
	(described, answer) = reflections.about(names, offered)
	#Service(
		names       = reflections.names,
		definitions = described,
		methods = maps.from_array(arrays.map(reflections.names, (name : String) -> (String, #Method[()]) {
			("/" <> name <> "/ServerReflectionInfo", answering_method(answer))
		})),
	)
}

// answering_method returns the method that answers each message of a caller with 'answer'.
answering_method = (answer : (Bytes) <- (#Fail[statuses.#Status]) -> Bytes) -> #Method[()] {
	#Method(
		streams = #True(),
		serve = (each : ((Bytes) -> ()) <- (#Fail[statuses.#Status]) -> (), send : (Bytes) -> ()) <- (_ : #Fail[statuses.#Status]) -> () {
			each(bound((question : Bytes) -> () { send(answer(question)) }))
		},
	)
}

// is_call reports whether a request is a call of gRPC or gRPC-Web, and not one for the rest of a server.
is_call = (request : #Request) -> Bool {
	strings.starts_with(options.default_value(http.media_type(request), ""), "application/grpc")
}

// A #Call is how a call is written: with the status as trailers, or, for a browser, as the last part of the body, which
// can also be Base64. 'compresses' says whether the messages of the caller are compressed, and then so are the answers.
#Call = (request = #Request, form = "whole" | "web" | "text", compresses = Bool, message_size = Int)

call_of = (request : #Request, message_size : Int) <- (_ : #Fail[#Response]) -> #Call {
	form = options.default_value(http.media_type(request), "")
		|> (_ : "application/grpc" | "application/grpc+proto") { "whole" }
		 & (_ : "application/grpc-web" | "application/grpc-web+proto") { "web" }
		 & (_ : "application/grpc-web-text" | "application/grpc-web-text+proto") { "text" }
		 & (_) { raise(http.text("Expected a call of gRPC, whose messages are Protocol Buffers.", status = 415)) }
	@if(request.method == "POST", (), raise(http.with_header(http.text("A call of gRPC is a POST.", status = 405), "Allow", "POST")))
	#Call(request = request, form = form, compresses = http.header(request, "grpc-encoding") == #Some("gzip"), message_size = message_size)
}

// handler returns the handler of HTTP that answers the calls of these services. 'message_size' is the most bytes of a message
// that a caller can send.
handler = [N](..services : #Service[(..N, rpc.#Caller)], message_size = message_size : Int = 4194304) -> http.Handler[(..N, #Clock)] {
	all_methods = arrays.fold(arrays.of(..services), maps.empty(), (all : #Map[String, #Method[(..N, rpc.#Caller)]], service : #Service[(..N, rpc.#Caller)]) {
		maps.union(all, service.methods)
	})
	respond = (request : #Request) -> #Response {
		call = call_of(request, message_size)
		catch(() {
			@if(
				call.compresses || options.default_value(http.header(request, "grpc-encoding"), "identity") == "identity",
				(),
				statuses.failure(statuses.unimplemented, "Messages can be compressed with gzip, and with nothing else."),
			)
			path = http.path(request)
			method = options.default_with(maps.get(all_methods, path), () {
				statuses.failure(statuses.unimplemented, "There is no method '" <> path <> "'.")
			})
			(method, statuses.time_limit(request))
		})
		|> (#Error(status : statuses.#Status)) { refused(call, status) }
		 & (#Ok((method, time_limit))) {
			@if(method.streams, answers(call, (send : (Bytes) -> ()) -> statuses.#Status { ended(call, method, time_limit, send) }), {
				states.cell(#None(), (read : () -> Option[Bytes], write : (Option[Bytes]) -> (), _ : ((Option[Bytes]) -> Option[Bytes]) -> Option[Bytes]) -> #Response {
					status = ended(call, method, time_limit, (message : Bytes) -> () { write(#Some(message)) })
					(status.code, read())
					|> ((0, #Some(message))) {
						answers(call, (send : (Bytes) -> ()) -> statuses.#Status {
							send(message)
							status
						})
					}
					 & (_) { refused(call, status) }
				})
			})
		 }
	}
	(request : #Request) -> #Response { respond(request) <- (rpc.#Caller(headers = request.headers)) }
}

// ended does the work of a call, and returns how it ended.
ended = [N](call : #Call, method : #Method[(..N)], time_limit : Option[time.#Duration], send : (Bytes) -> ()) -> statuses.#Status {
	each = (action : (Bytes) -> ()) <- (_ : #Fail[statuses.#Status]) -> () {
		source = (feed : (Bytes) -> ()) -> () {
			call.form
			|> ("text") {
				frames.from_text(http.body_text(call.request))
				|> (#Some(data)) { feed(data) }
				 & (#None()) { statuses.failure(statuses.internal, "The body is no Base64.") }
			}
			 & (_ : "whole" | "web") { http.each_chunk(call.request, feed) }
		}
		frames.each(source, @if(call.compresses, "gzip", "identity"), call.message_size, action)
	}
	work = () -> statuses.#Status {
		catch(() { method.serve(each, send) })
		|> (#Ok(_)) { statuses.ok }
		 & (#Error(status : statuses.#Status)) { status }
	}
	time_limit
	|> (#None()) { work() }
	 & (#Some(duration)) {
		tasks.timeout(duration, work)
		|> options.default_value(statuses.#Status(
			code    = statuses.deadline_exceeded,
			message = "The time for the call is over.",
			details = arrays.of(),
		))
	 }
}

headers_of = (call : #Call) -> Array[(String, String)] {
	// 'call_of' has made sure that the request says what kind of call it is.
	media_type = options.default_value(http.media_type(call.request), "application/grpc")
	arrays.append(
		arrays.of(("Content-Type", media_type), ("grpc-accept-encoding", "gzip")),
		@if(call.compresses, arrays.of(("grpc-encoding", "gzip")), arrays.of()),
	)
}

// refused returns the response to a call that ended without an answer.
refused = (call : #Call, status : statuses.#Status) -> #Response {
	#Response(status = 200, headers = arrays.append(headers_of(call), statuses.headers_of(status)), body = "")
}

// answers returns the response with the messages that 'serve' sends.
answers = [N](call : #Call, serve : ((Bytes) -> ()) <- (..N) -> statuses.#Status) -> #Response {
	part = (data : Bytes) -> Bytes | String { @if(call.form == "text", encoding.to_base64(data), data) }
	response = http.stream((write) {
		status = serve((message : Bytes) -> () { write(part(frames.from_message(message, is_compressed = call.compresses))) })
		trailers = statuses.headers_of(status)
		@if(call.form == "whole", trailers, {
			write(part(frames.from_trailers(trailers)))
			arrays.of()
		})
	})
	#Response(..response, headers = headers_of(call))
}

// document returns the '.proto' file of a service, as other programs need it.
document = [N](service : #Service[(..N)]) -> String {
	definitions.document(service.definitions, definitions.package_of(service.definitions, arrays.at(service.names, 0)))
}

// ---- The side that calls ----

// client returns what calls the methods of a service at an address. "http://" stands for HTTP/2 without HTTPS here,
// because gRPC needs HTTP/2. Without definitions, they follow from the procedures, as for 'service'. 'compresses' says
// whether the messages are compressed, in both directions, which takes time and saves bytes. 'message_size' is the most bytes
// of a message that the server can send. A call panics where the definitions do not fit its procedure.
client = (
	url          : String,
	service      : String,
	registry     : definitions.#Registry = definitions.nothing,
	compresses   : Bool = #False(),
	message_size : Int = 4194304,
) <- (client : #Http) -> #Remote {
	plain = "http://"
	base = @if(strings.starts_with(url, plain), "h2c://" <> strings.skip(url, strings.length(plain)), url)
	address = @if(strings.ends_with(base, "/"), strings.take(base, strings.length(base) - 1), base)
	// The methods of a service have different names, so a name says which method it is.
	Wires = #Map[String, methods.#Wire]
	states.cell(maps.empty(), (read : () -> Wires, _ : (Wires) -> (), change : ((Wires) -> Wires) -> Wires) -> #Remote {
		wire_for = (about : rpc.#About) -> methods.#Wire {
			options.default_with(maps.get(read(), about.name), () {
				described = @if(maps.is_empty(registry.services), methods.derived_from(service, arrays.of(about)), registry)
				wire = methods.wire_of(described, service, about, "grpc.client")
				_ = change((wires : Wires) -> Wires { maps.insert(wires, about.name, wire) })
				wire
			})
		}
		#Remote(ask = (about : rpc.#About, input : Json, action : (Json) -> ()) {
			wire = wire_for(about)
			message = wire.input.write(input)
			api.reached(() {
				status = calls.ask(
					address <> wire.path,
					message,
					streams      = about.kind == "subscription",
					compresses   = compresses,
					message_size = message_size,
					action = (answer : Bytes) -> () {
						catch(() { wire.output.read(answer) })
						|> (#Ok(output)) { action(output) }
						 & (#Error(protobuf.#InvalidEncoding(message))) { raise(rpc.#Unexpected(status = 500, message = message)) }
					},
				)
				@if(status.code == 0, (), refuse(wire, status))
			}) <- (client)
		})
	})
}

// refuse raises how a call has ended.
refuse = (wire : methods.#Wire, status : statuses.#Status) <- (_ : #Fail[rpc.#Failed | rpc.RpcError]) -> Never {
	(methods.failed_for(wire, status), statuses.issues_of(status))
	|> ((#Some(failed), _)) { raise(failed) }
	 & ((_, #Some(issues))) { raise(schemas.#Invalid(issues = issues)) }
	 & (_) {
		message = statuses.name_of(status.code) <> @if(status.message == "", "", ": " <> status.message)
		raise(rpc.#Unexpected(status = statuses.http_status(status.code), message = message))
	 }
}
