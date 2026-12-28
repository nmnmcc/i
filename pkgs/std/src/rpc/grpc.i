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
// schemas as 'std/data/protobuf' says: a record that 'schemas.named' or its type names has this name, and anything else is a
// 'FindBookRequest' or a 'FindBookResponse'. A subscription answers with a stream of messages. 'document' writes all this
// as a '.proto' file, from which others make their clients. To keep the numbers of the fields whatever the schemas do,
// keep this file, and give it to 'service' and 'client':
//
//     definitions = protobuf.parse(files.read("library.proto"))
//     grpc.service("library.v1.Library", handlers, definitions)
//
// In the same way, a procedure describes a method of a service that somebody else has written.
//
// An error has the code that belongs to its status, such as NOT_FOUND for 404, and its data as a message in the details of
// the status. An input that does not fit has the code INVALID_ARGUMENT, and a 'google.rpc.BadRequest'. A call ends when
// the time is over that the caller gives it, or when the caller leaves, and its work is cancelled.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	(#InvalidEncoding) = std/data/protobuf,
	definitions = (#Definitions) = std/data/protobuf/definitions,
	std/data/schemas,
	std/data/strings,
	(catch, or_panic, raise) = std/failures,
	(#Http, #Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Caller, #Failed, #Handler, #Remote) = std/rpc,
	std/rpc/api,
	std/rpc/grpc/calls,
	std/rpc/grpc/frames,
	methods = (#Wire) = std/rpc/grpc/methods,
	std/rpc/grpc/reflections,
	statuses = (#Status) = std/rpc/grpc/statuses,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	#Service,
	service,
	reflection,
	handler,
	is_call,
	document,
	client,
)

// ---- The side that answers ----

// Methods by their paths, with their definitions.
#Service = [N](names = Array[String], definitions = #Definitions, methods = #Map[String, #Method[(..N)]])

// What answers a call. The first function passes every message of the caller to its argument, and 'send' takes each
// answer. A method that does not stream has one answer, which is known when 'serve' returns.
#Method = [N](
	streams = Bool,
	serve   = (((Bytes) -> ()) <- (#Fail[#Status]) -> (), (Bytes) -> ()) <- (..N, #Fail[#Status]) -> (),
)

// Answers the methods of a service. 'name' is its whole name, with its package. Without definitions, they follow from the
// procedures.
service = [N](name : String, handlers : Array[#Handler[(..N)]], known : #Definitions = definitions.nothing) -> #Service[(..N)] {
	by_name = rpc.by_name(handlers)
	abouts = arrays.map(handlers, (handler : #Handler[(..N)]) -> #About { handler.about })
	found = @if(maps.is_empty(known.services), methods.derived_from(name, abouts), known)
	#Service(
		names       = arrays.of(name),
		definitions = found,
		methods = maps.from_array(arrays.map(maps.values(by_name), (handler : #Handler[(..N)]) -> (String, #Method[(..N)]) {
			wire = methods.wire_of(found, name, handler.about)
			(wire.path, method(wire, handler))
		})),
	)
}

method = [N](wire : #Wire, handler : #Handler[(..N)]) -> #Method[(..N)] {
	#Method(
		streams = handler.about.kind == "subscription",
		serve = (each : ((Bytes) -> ()) <- (#Fail[#Status]) -> (), send : (Bytes) -> ()) <- (fail : #Fail[#Status]) -> () {
			work = catch(() { handler.accept(wire.input.read(only(each))) })
				|> (#Ok(work)) { work }
				 & (#Error(#InvalidEncoding(message))) { statuses.failure(13, message) }
				 & (#Error(schemas.#Invalid(issues))) { fail.raise(statuses.invalid(issues)) }
				 & (#Error(status : #Status)) { fail.raise(status) }
			// An answer that the definition does not take is a mistake of this side.
			answer = (output : Json) { send(or_panic(() { wire.output.write(output) })) }
			catch(() { work(answer) }) |> (#Ok(_)) { () } & (#Error(failed : #Failed)) { fail.raise(methods.status_for(wire, failed)) }
		},
	)
}

// The only message of a caller.
only = (each : ((Bytes) -> ()) <- (#Fail[#Status]) -> ()) <- (_ : #Fail[#Status]) -> Bytes {
	states.cell(#None(), (read : () -> Option[Bytes], write : (Option[Bytes]) -> (), _ : ((Option[Bytes]) -> Option[Bytes]) -> Option[Bytes]) -> Bytes {
		each(bound((message : Bytes) -> () {
			@if(options.is_some(read()), statuses.failure(12, "The call has several messages, and the method takes one."), write(#Some(message)))
		}))
		read() |> (#Some(message)) { message } & (#None()) { statuses.failure(12, "The call has no message, and the method takes one.") }
	})
}

// The service with which a client asks what these services offer, such as 'grpcurl'. It answers both names that clients
// know it by.
reflection = [N](..services : #Service[(..N)]) -> #Service[()] {
	listed = arrays.of(..services)
	known = arrays.fold(listed, definitions.nothing, (all : #Definitions, service : #Service[(..N)]) -> #Definitions {
		definitions.joined(all, service.definitions)
	})
	names = arrays.flat_map(listed, (service : #Service[(..N)]) -> Array[String] { service.names })
	(own, answer) = reflections.about(names, known)
	#Service(
		names       = reflections.names,
		definitions = own,
		methods = maps.from_array(arrays.map(reflections.names, (name : String) -> (String, #Method[()]) {
			("/" <> name <> "/ServerReflectionInfo", #Method(streams = #True(), serve = (each : ((Bytes) -> ()) <- (#Fail[#Status]) -> (), send : (Bytes) -> ()) <- (_ : #Fail[#Status]) -> () {
				each(bound((question : Bytes) -> () { send(answer(question)) }))
			}))
		})),
	)
}

// Whether a request is a call of gRPC or gRPC-Web, and not one for the rest of a server.
is_call = (request : #Request) -> Bool { strings.starts_with(http.media_type(request), "application/grpc") }

// How a call is written: with the status as trailers, or, for a browser, as the last part of the body, which can also be
// Base64. 'compresses' says whether the messages of the caller are compressed, and then so are the answers.
#Call = (request = #Request, form = "whole" | "web" | "text", compresses = Bool, limit = Int)

call_of = (request : #Request, limit : Int) <- (_ : #Fail[#Response]) -> #Call {
	form = http.media_type(request)
		|> (_ : "application/grpc" | "application/grpc+proto") { "whole" }
		 & (_ : "application/grpc-web" | "application/grpc-web+proto") { "web" }
		 & (_ : "application/grpc-web-text" | "application/grpc-web-text+proto") { "text" }
		 & (_) { raise(http.text("Expected a call of gRPC, whose messages are Protocol Buffers.", 415)) }
	@if(request.method == "POST", (), raise(http.with_header(http.text("A call of gRPC is a POST.", 405), "Allow", "POST")))
	#Call(request = request, form = form, compresses = http.header(request, "grpc-encoding") == #Some("gzip"), limit = limit)
}

// The handler of HTTP that answers the calls of these services. 'limit' is the most bytes of a message that a caller can
// send.
handler = [N](..services : #Service[(..N, #Caller)], limit = limit : Int = 4194304) -> http.Handler[(..N, #Clock)] {
	known = arrays.fold(arrays.of(..services), maps.empty(), (all : #Map[String, #Method[(..N, #Caller)]], service : #Service[(..N, #Caller)]) {
		maps.union(all, service.methods)
	})
	respond = (request : #Request) -> #Response {
		call = call_of(request, limit)
		catch(() {
			@if(
				call.compresses || options.default_value(http.header(request, "grpc-encoding"), "identity") == "identity",
				(),
				statuses.failure(12, "Messages can be compressed with gzip, and with nothing else."),
			)
			path = http.path(request)
			method = maps.get(known, path) |> (#Some(method)) { method } & (#None()) { statuses.failure(12, "There is no method '" <> path <> "'.") }
			(method, statuses.time_limit(request))
		})
		|> (#Error(status : #Status)) { refused(call, status) }
		 & (#Ok((method, time_limit))) {
			@if(method.streams, answers(call, (send : (Bytes) -> ()) -> #Status { ended(call, method, time_limit, send) }), {
				states.cell(#None(), (read : () -> Option[Bytes], write : (Option[Bytes]) -> (), _ : ((Option[Bytes]) -> Option[Bytes]) -> Option[Bytes]) -> #Response {
					status = ended(call, method, time_limit, (message : Bytes) -> () { write(#Some(message)) })
					(status.code, read())
					|> ((0, #Some(message))) {
						answers(call, (send : (Bytes) -> ()) -> #Status {
							send(message)
							status
						})
					}
					 & (_) { refused(call, status) }
				})
			})
		 }
	}
	(request : #Request) -> #Response { respond(request) <- (#Caller(headers = request.headers)) }
}

// Does the work of a call, and says how it ended.
ended = [N](call : #Call, method : #Method[(..N)], time_limit : Option[time.#Duration], send : (Bytes) -> ()) -> #Status {
	each = (action : (Bytes) -> ()) <- (_ : #Fail[#Status]) -> () {
		source = (feed : (Bytes) -> ()) -> () {
			call.form
			|> ("text") { frames.from_text(http.body_text(call.request)) |> (#Some(data)) { feed(data) } & (#None()) { statuses.failure(13, "The body is no Base64.") } }
			 & (_) { http.each_chunk(call.request, feed) }
		}
		frames.each(source, @if(call.compresses, "gzip", ""), call.limit, action)
	}
	work = () -> #Status {
		catch(() { method.serve(each, send) }) |> (#Ok(_)) { statuses.ok } & (#Error(status : #Status)) { status }
	}
	time_limit
	|> (#None()) { work() }
	 & (#Some(duration)) {
		tasks.timeout(duration, work)
		|> options.default_value(#Status(code = 4, message = "The time for the call is over.", details = arrays.of()))
	 }
}

headers_of = (call : #Call) -> Array[(String, String)] {
	arrays.append(
		arrays.of(("Content-Type", http.media_type(call.request)), ("grpc-accept-encoding", "gzip")),
		@if(call.compresses, arrays.of(("grpc-encoding", "gzip")), arrays.of()),
	)
}

// The response to a call that ended without an answer.
refused = (call : #Call, status : #Status) -> #Response {
	#Response(status = 200, headers = arrays.append(headers_of(call), statuses.headers_of(status)), body = "")
}

// The response with the messages that 'serve' sends.
answers = [N](call : #Call, serve : ((Bytes) -> ()) <- (..N) -> #Status) -> #Response {
	part = (data : Bytes) -> Bytes | String { @if(call.form == "text", encoding.to_base64(data), data) }
	response = http.stream((write) {
		status = serve((message : Bytes) -> () { write(part(frames.framed(message, call.compresses))) })
		trailers = statuses.headers_of(status)
		@if(call.form == "whole", trailers, {
			write(part(frames.last(trailers)))
			arrays.of()
		})
	})
	#Response(..response, headers = headers_of(call))
}

// The '.proto' file of a service, as other programs need it.
document = [N](service : #Service[(..N)]) -> String {
	definitions.document(service.definitions, definitions.package_of(service.definitions, arrays.at(service.names, 0)))
}

// ---- The side that calls ----

// What calls the methods of a service at an address. "http://" stands for HTTP/2 without HTTPS here, because gRPC needs
// HTTP/2. Without definitions, they follow from the procedures, as for 'service'. 'compresses' says whether the messages
// are compressed, in both directions, which takes time and saves bytes. 'limit' is the most bytes of a message that the
// server can send.
client = (
	url        : String,
	service    : String,
	known      : #Definitions = definitions.nothing,
	compresses : Bool = #False(),
	limit      : Int = 4194304,
) <- (network : #Http) -> #Remote {
	base = @if(strings.starts_with(url, "http://"), "h2c://" <> strings.skip(url, 7), url)
	address = @if(strings.ends_with(base, "/"), strings.take(base, strings.length(base) - 1), base)
	// The methods of a service have different names, so a name says which method it is.
	Known = #Map[String, #Wire]
	states.cell(maps.empty(), (read : () -> Known, _ : (Known) -> (), change : ((Known) -> Known) -> Known) -> #Remote {
		wire_for = (about : #About) -> #Wire {
			maps.get(read(), about.name)
			|> (#Some(wire)) { wire }
			 & (#None()) {
				found = @if(maps.is_empty(known.services), methods.derived_from(service, arrays.of(about)), known)
				wire = methods.wire_of(found, service, about)
				_ = change((all : Known) -> Known { maps.insert(all, about.name, wire) })
				wire
			 }
		}
		#Remote(ask = (about : #About, input : Json, action : (Json) -> ()) {
			wire = wire_for(about)
			message = wire.input.write(input)
			api.reached(() {
				status = calls.ask(address <> wire.path, message, about.kind == "subscription", compresses, limit, (answer : Bytes) -> () {
					catch(() { wire.output.read(answer) })
					|> (#Ok(output)) { action(output) }
					 & (#Error(#InvalidEncoding(message))) { raise(rpc.#Unexpected(status = 500, message = message)) }
				})
				@if(status.code == 0, (), refuse(wire, status))
			}) <- (network)
		})
	})
}

// Raises how a call has ended.
refuse = (wire : #Wire, status : #Status) <- (fail : #Fail[#Failed | rpc.RpcError]) -> Never {
	(methods.failed_for(wire, status), statuses.issues_of(status))
	|> ((#Some(failed), _)) { fail.raise(failed) }
	 & ((_, #Some(issues))) { fail.raise(schemas.#Invalid(issues = issues)) }
	 & (_) {
		message = statuses.name_of(status.code) <> @if(status.message == "", "", ": " <> status.message)
		fail.raise(rpc.#Unexpected(status = statuses.http_status(status.code), message = message))
	 }
}
