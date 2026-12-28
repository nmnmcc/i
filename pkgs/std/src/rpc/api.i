// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The procedures of 'std/rpc' over HTTP. An endpoint gives a procedure a method and a path. From the endpoints follow a
// server, a client, and an OpenAPI document.
//
//     find_book = rpc.query("find_book", @schemas.of((id = schemas.int)), book, missing)
//     add_book = rpc.mutation("add_book", @schemas.of((title = schemas.string)), book)
//
//     endpoints = arrays.of(
//         api.get("/books/{id}", find_book),
//         api.post("/books", add_book, status = 201),
//     )
//
//     server.listen(api.handler(handlers, endpoints), 8080)                             // the server
//     rpc.call(find_book, (id = 7)) <- (api.client("http://localhost:8080", endpoints)) // the client
//
// Where the members of the input are in a request follows from the path and the method:
//
// - A name in braces is a part of the path: "/books/{id}".
// - Names after a question mark are the query: "/books{?title,tag}".
// - The other members are the query of 'get' and 'delete', and otherwise the members of an object, which is the body.
//
// In a query, a sequence is one parameter for each element, such as '?tag=a&tag=b'. An input that is not a record is
// the body itself. A procedure that has no endpoint is called with 'POST' at its name: "/find_book".
//
// The answer is JSON, and that of a subscription is a stream of server-sent events: one for each item, and then one
// with the name "end", or one with the name "failure", its status, and its error. An error has the status that the
// procedure names. A request that the schema does not accept is answered with 400 and the issues, as RFC 9457 writes
// problems, and a body that is not of the type 'application/json' with 415.
//
// The handlers of procedures that are 'authenticated' find out who calls from the headers of the request, which they
// receive as 'rpc.#Caller', and a client sends a token with every request with 'http.authorized'. The OpenAPI document
// says which operations need it. What a procedure does not cover, such as cookies, is what services and functions are
// for: the function around the handler looks at the request and provides a service.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	(if, not, show) = std/core,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Http, #Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Remote, RpcError) = std/rpc,
)

(
	#Endpoint(..),
	#Body(..),
	get,
	post,
	put,
	patch,
	delete,
	handler,
	client,
	reached,
	described,
	openapi,
)

// An #Endpoint is a procedure at a method and a path. 'path' has its parts, of which a name in braces is a member of
// the input. 'query' has the members that are in the query, and 'body' says what the body holds. 'status' is that of an
// answer, unless it is an error.
#Endpoint = (
	method = String,
	path   = Array[String],
	query  = Array[(String, schemas.Shape)],
	body   = Option[#Body],
	status = Int,
	about  = rpc.#About,
)

// A #Body is what the body of a request holds: the member with this name, or, without one, all of 'shape', which are
// the members that are nowhere else, or an input that has no members.
#Body = (member = Option[String], shape = schemas.Shape)

// ---- Endpoints ----

// get returns the endpoint of a procedure at 'path' with the method 'GET'. 'status' is that of an answer that is not an
// error: 200 unless you say otherwise, or 204 if the answer holds nothing.
get = [I, O, E](
	path      : String,
	procedure : rpc.#Procedure[I, O, E, "query" | "subscription"],
	status    : Int = usual_status(procedure.about),
) -> #Endpoint {
	endpoint("GET", path, procedure.about, status, "")
}

// post returns the endpoint of a procedure at 'path' with the method 'POST'. 'status' is as for 'get'. 'body' names a
// member that is the whole body, such as a list, or a text; the others are then in the query.
post = [I, O, E](
	path      : String,
	procedure : rpc.#Procedure[I, O, E, rpc.Kind],
	status    : Int = usual_status(procedure.about),
	body      : String = "",
) -> #Endpoint {
	endpoint("POST", path, procedure.about, status, body)
}

// put returns the endpoint of a mutation at 'path' with the method 'PUT'. 'status' and 'body' are as for 'post'.
put = [I, O, E](
	path      : String,
	procedure : rpc.#Procedure[I, O, E, "mutation"],
	status    : Int = usual_status(procedure.about),
	body      : String = "",
) -> #Endpoint {
	endpoint("PUT", path, procedure.about, status, body)
}

// patch returns the endpoint of a mutation at 'path' with the method 'PATCH'. 'status' and 'body' are as for 'post'.
patch = [I, O, E](
	path      : String,
	procedure : rpc.#Procedure[I, O, E, "mutation"],
	status    : Int = usual_status(procedure.about),
	body      : String = "",
) -> #Endpoint {
	endpoint("PATCH", path, procedure.about, status, body)
}

// delete returns the endpoint of a mutation at 'path' with the method 'DELETE'. 'status' is as for 'get'.
delete = [I, O, E](
	path      : String,
	procedure : rpc.#Procedure[I, O, E, "mutation"],
	status    : Int = usual_status(procedure.about),
) -> #Endpoint {
	endpoint("DELETE", path, procedure.about, status, "")
}

// usual_status returns the status of an answer: 204 where it holds nothing and is not a stream, and 200 otherwise.
usual_status = (about : rpc.#About) -> Int {
	@if(schemas.is_nothing(about.output) && about.kind != "subscription", 204, 200)
}

// default_endpoint returns the endpoint of a procedure that has no other.
default_endpoint = (about : rpc.#About) -> #Endpoint {
	#Endpoint(
		method = "POST",
		path   = arrays.of(encoding.to_url(about.name)),
		query  = arrays.of(),
		body   = @if(schemas.is_nothing(about.input), #None(), #Some(#Body(member = #None(), shape = about.input))),
		status = usual_status(about),
		about  = about,
	)
}

// endpoint returns the endpoint of a procedure, with a place for each member of the input. It panics for a path that
// names what is not there.
endpoint = (method : String, path : String, about : rpc.#About, status : Int, body : String) -> #Endpoint {
	wrong = (message : String) {
		panic("api." <> strings.to_lower(method) <> ": '" <> method <> " " <> path <> "' " <> message)
	}
	(before, after) = strings.index_of(path, "{?")
		|> (#Some(index)) { (strings.take(path, index), strings.skip(path, index)) }
		 & (#None()) { (path, "") }
	parts = arrays.filter(strings.split(before, "/"), (part) { part != "" })
	named = @if(after == "", arrays.of[String](), strings.split(strings.slice(after, 2, strings.length(after) - 3), ","))
	has_loose_brace = after != "" && not(strings.ends_with(after, "}"))
		|| arrays.exists(parts, (part) { not(is_name(part)) && has_brace(part) })
	@if(has_loose_brace, wrong("has a brace that is not around a whole part."), ())
	in_path = arrays.map(arrays.filter(parts, is_name), name_of)
	known = members(about.input)
	placed = arrays.concat(arrays.of(in_path, named, @if(body == "", arrays.of(), arrays.of(body))))
	arrays.each(placed, (name) {
		@if(
			arrays.exists(known, ((member, _)) { member == name }),
			(),
			wrong("names '" <> name <> "', which the input of '" <> about.name <> "' does not have."),
		)
		@if(arrays.count(placed, (other) { other == name }) == 1, (), wrong("names '" <> name <> "' twice."))
	})
	shape_of = (name : String) -> schemas.Shape {
		arrays.find(known, ((member, _)) { member == name })
		|> (#Some((_, shape))) { shape }
		 & (#None()) { schemas.#Anything() }
	}
	rest = arrays.filter(known, ((member, _)) { not(arrays.contains(placed, member)) })
	bodiless = method == "GET" || method == "DELETE"
	@if(
		bodiless && not(is_record(about.input)),
		wrong("has no body, and the input of '" <> about.name <> "' has no members, which could be in the query."),
		(),
	)
	listed = arrays.map(named, (name) { (name, shape_of(name)) })
	#Endpoint(
		method = method,
		path   = parts,
		query  = @if(bodiless || body != "", arrays.append(listed, rest), listed),
		body   = (bodiless, body, arrays.is_empty(rest) && is_record(about.input))
			|> ((#True(), _, _)) { #None() }
			 & ((_, "", #True())) { #None() }
			 // A document refers to the input by its name if the body is all of it.
			 & ((_, "", _)) {
				all_of_it = @if(arrays.is_empty(placed), about.input, schemas.#Object(rest))
				#Some(#Body(member = #None(), shape = all_of_it))
			 }
			 & ((_, member, _)) { #Some(#Body(member = #Some(member), shape = shape_of(member))) },
		status = status,
		about  = about,
	)
}

is_name = (part : String) -> Bool { strings.starts_with(part, "{") && strings.ends_with(part, "}") }

has_brace = (part : String) -> Bool { strings.contains(part, "{") || strings.contains(part, "}") }

name_of = (part : String) -> String { strings.slice(part, 1, strings.length(part) - 2) }

members = (shape : schemas.Shape) -> Array[(String, schemas.Shape)] {
	schemas.members(shape) |> options.default_value(arrays.of())
}

is_record = (shape : schemas.Shape) -> Bool { options.is_some(schemas.members(shape)) }

is_sequence = (shape : schemas.Shape) -> Bool {
	schemas.plain(shape) |> (schemas.#Sequence(_)) { #True() } & (_) { #False() }
}

// elements returns the shape of each element of a sequence or a tuple, by its position.
elements = (shape : schemas.Shape) -> Option[(Int) -> schemas.Shape] {
	schemas.plain(shape)
	|> (schemas.#Sequence(element)) { #Some((_ : Int) -> schemas.Shape { element }) }
	 & (schemas.#Tuple(items)) {
		#Some((index : Int) -> schemas.Shape { arrays.get(items, index) |> options.default_value(schemas.#Text()) })
	 }
	 & (schemas.#Nullable(inner)) { elements(inner) }
	 & (_) { #None() }
}

// ---- Server ----

// A #Route is an endpoint with what answers it.
#Route = [N](endpoint = #Endpoint, handler = rpc.#Handler[(..N)])

// A #Node has the routes by the parts of their paths: those that end here, those that continue with a certain part, and
// those that continue with any.
#Node = [N](
	routes = Array[#Route[(..N)]],
	parts  = #Map[String, #Node[(..N)]],
	any    = Option[#Node[(..N)]],
)

// handler returns the handler of HTTP that answers these procedures. A path without a procedure is answered with 404,
// and a method that its path does not have with 405. A literal part of a path is preferred to a name in braces. An
// endpoint for 'GET' answers 'HEAD' as well. It panics if two endpoints answer the same request and neither is more
// specific, or if an endpoint has no handler.
handler = [N](
	handlers  : Array[rpc.#Handler[(..N, rpc.#Caller)]],
	endpoints : Array[#Endpoint] = arrays.of(),
) -> http.Handler[(..N)] {
	routes = routes_of(handlers, endpoints, "api.handler")
	arrays.each_indexed(routes, (index, first) {
		arrays.each(arrays.skip(routes, index + 1), (second) {
			@if(
				first.endpoint.method == second.endpoint.method && conflicts(first.endpoint.path, second.endpoint.path),
				panic("api.handler: '" <> spelled(first.endpoint) <> "' and '" <> spelled(second.endpoint) <> "' answer the same request, and neither is more specific."),
				(),
			)
		})
	})
	tree = arrays.fold(routes, no_routes(), (node : #Node[(..N, rpc.#Caller)], route : #Route[(..N, rpc.#Caller)]) -> #Node[(..N, rpc.#Caller)] {
		with_route(node, route, depth = 0)
	})
	(request : #Request) -> #Response {
		segments = http.segments(request)
		dispatch(matching(tree, segments, depth = 0), request, segments) <- (rpc.#Caller(headers = request.headers))
	}
}

// routes_of returns every handler with its endpoints. 'function' is what asks for them.
routes_of = [N](
	handlers  : Array[rpc.#Handler[(..N)]],
	endpoints : Array[#Endpoint],
	function  : String,
) -> Array[#Route[(..N)]] {
	known = rpc.by_name(handlers)
	arrays.each(endpoints, (endpoint) {
		@if(
			maps.contains_key(known, endpoint.about.name),
			(),
			panic(function <> ": nothing handles '" <> endpoint.about.name <> "' of '" <> spelled(endpoint) <> "'."),
		)
	})
	arrays.flat_map(handlers, (handler : rpc.#Handler[(..N)]) -> Array[#Route[(..N)]] {
		own = arrays.filter(endpoints, (endpoint) { endpoint.about.name == handler.about.name })
		@if(arrays.is_empty(own), arrays.of(default_endpoint(handler.about)), own)
		|> arrays.map((endpoint) -> #Route[(..N)] { #Route(endpoint = endpoint, handler = handler) })
	})
}

spelled = (endpoint : #Endpoint) -> String { endpoint.method <> " " <> address_of(endpoint) }

address_of = (endpoint : #Endpoint) -> String { "/" <> strings.join(endpoint.path, "/") }

// conflicts reports whether there is a path that both patterns match, although neither has only what the other matches
// too.
conflicts = (first : Array[String], second : Array[String]) -> Bool {
	arrays.length(first) == arrays.length(second) && {
		parts = arrays.zip(first, second)
		// Whether each part of the first is at least as specific as that of the second.
		is_narrower = (parts : Array[(String, String)]) -> Bool {
			arrays.all(parts, ((own, other)) { is_name(other) || own == other })
		}
		narrower = is_narrower(parts)
		wider = is_narrower(arrays.map(parts, ((own, other)) { (other, own) }))
		meets = arrays.all(parts, ((own, other)) { is_name(own) || is_name(other) || own == other })
		meets && narrower == wider
	}
}

no_routes = [N]() -> #Node[(..N)] { #Node(routes = arrays.of(), parts = maps.empty(), any = #None()) }

with_route = [N](node : #Node[(..N)], route : #Route[(..N)], depth : Int) -> #Node[(..N)] {
	arrays.get(route.endpoint.path, depth)
	|> (#None()) { #Node(..node, routes = arrays.append(node.routes, arrays.of(route))) }
	 & (#Some(part)) {
		deeper = (next : Option[#Node[(..N)]]) -> #Node[(..N)] {
			with_route(options.default_value(next, no_routes()), route, depth + 1)
		}
		@if(is_name(part), #Node(..node, any = #Some(deeper(node.any))), {
			literal = encoding.from_url(part) |> options.default_value(part)
			#Node(..node, parts = maps.insert(node.parts, literal, deeper(maps.get(node.parts, literal))))
		})
	 }
}

// matching returns the routes of a path, the most specific one first.
matching = [N](node : #Node[(..N)], segments : Array[String], depth : Int) -> Array[#Route[(..N)]] {
	arrays.get(segments, depth)
	|> (#None()) { node.routes }
	 & (#Some(segment)) {
		below = (next : Option[#Node[(..N)]]) -> Array[#Route[(..N)]] {
			next |> (#Some(child)) { matching(child, segments, depth + 1) } & (#None()) { arrays.of() }
		}
		arrays.append(below(maps.get(node.parts, segment)), below(node.any))
	 }
}

dispatch = [N](routes : Array[#Route[(..N)]], request : #Request, segments : Array[String]) -> #Response {
	route_for = (method : String) -> Option[#Route[(..N)]] {
		arrays.find(routes, (route) { route.endpoint.method == method })
	}
	exact = route_for(request.method)
	@if(options.is_none(exact) && request.method == "HEAD", route_for("GET"), exact)
	|> (#Some(route)) { answer(route, request, segments) }
	 & (#None()) {
		methods = arrays.map(routes, (route) { route.endpoint.method })
			|> arrays.flat_map((method) { @if(method == "GET", arrays.of("GET", "HEAD"), arrays.of(method)) })
			|> arrays.distinct
		@if(
			arrays.is_empty(routes),
			http.text("Not Found", status = 404),
			http.with_header(http.text("Method Not Allowed", status = 405), "Allow", strings.join(methods, ", ")),
		)
	 }
}

answer = [N](route : #Route[(..N)], request : #Request, segments : Array[String]) -> #Response {
	endpoint = route.endpoint
	catch(() { route.handler.accept(read_input(endpoint, request, segments)) })
	|> (#Error(schemas.#Invalid(issues))) { problem(issues) }
	 & (#Error(#NotJson())) { http.text("The body has to be of the type application/json.", status = 415) }
	 & (#Ok(work)) {
		@if(
			endpoint.about.kind == "subscription",
			http.events((send : (String | http.#Event) -> ()) {
				catch(() { work((item) { send(json.stringify(item)) }) })
				|> (#Ok(_)) { send(http.event("null", name = "end")) }
				 & (#Error(failed)) {
					send(http.event(json.stringify(json.object(status = failed.status, error = failed.error)), name = "failure"))
				 }
			}, status = endpoint.status),
			states.cell(json.#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> #Response {
				catch(() { work(write) })
				|> (#Ok(_)) {
					@if(
						schemas.is_nothing(endpoint.about.output),
						http.empty(endpoint.status),
						http.json(read(), status = endpoint.status),
					)
				}
				 & (#Error(failed)) { http.json(failed.error, status = failed.status) }
			}),
		)
	 }
}

// A #Problem is what a server says of a request that a schema does not accept, as RFC 9457 writes problems.
#Problem = (title = String, status = Int, issues = Array[schemas.#Issue])

problem_schema = @schemas.of[#Problem]()

problem = (issues : Array[schemas.#Issue]) -> #Response {
	content = schemas.stringify(problem_schema, #Problem(title = "Bad Request", status = 400, issues = issues))
	http.with_header(http.text(content, status = 400), "Content-Type", "application/problem+json")
}

// read_input returns the input that a request holds. What does not fit is left as it is, so that the schema says where
// it is wrong.
read_input = (endpoint : #Endpoint, request : #Request, segments : Array[String]) -> Json {
	start = endpoint.body
		|> (#None()) { json.object() }
		 & (#Some(body)) { read_body(body, request) }
	start
	|> (object : #Map[String, Json]) {
		shapes = members(endpoint.about.input)
		with_path = arrays.fold(arrays.zip(endpoint.path, segments), object, (object, (part, segment)) {
			@if(is_name(part), {
				name = name_of(part)
				arrays.find(shapes, ((member, _)) { member == name })
				|> (#Some((_, shape))) { maps.insert(object, name, schemas.from_text(shape, segment)) }
				 & (#None()) { object }
			}, object)
		})
		arrays.fold(endpoint.query, with_path, (object, (name, shape)) {
			from_query(shape, http.queries(request, name))
			|> (#Some(value)) { maps.insert(object, name, value) }
			 & (#None()) { maps.remove(object, name) }
		})
	}
	 & (other) { other }
}

// from_query returns the value of a member that a query gives with these texts. A sequence has one for each element.
from_query = (shape : schemas.Shape, texts : Array[String]) -> Option[Json] {
	elements(shape)
	|> (#None()) { arrays.get(texts, 0) |> options.map((text) { schemas.from_text(shape, text) }) }
	 & (#Some(element)) {
		@if(
			arrays.is_empty(texts) && schemas.is_omissible(shape),
			#None(),
			#Some(arrays.map_indexed(texts, (index, text) { schemas.from_text(element(index), text) })),
		)
	 }
}

read_body = (body : #Body, request : #Request) -> Json {
	place = options.map(body.member, (member) { "$." <> member }) |> options.default_value("$")
	text = http.body_text(request)
	// A body that is not there has no members, and the schema says which ones have to be.
	missing = text == "" && body.member == #None() && is_record(body.shape)
	@if(missing || is_json(request), (), raise(#NotJson()))
	value = @if(
		missing,
		json.object(),
		catch(() { json.parse(text) })
		|> (#Ok(parsed)) { parsed }
		 & (#Error(json.#InvalidJson(message, ..))) {
			raise(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = place, message = "Expected JSON: " <> message))))
		 },
	)
	body.member |> (#Some(member)) { json.object((member, value)) } & (#None()) { value }
}

// #NotJson says that a request has a body of another type than JSON, or of none.
#NotJson = ()

// is_json reports whether a request says that its body is JSON. A page of another site can send any other type without
// the consent of the server, along with the cookies of the server.
is_json = (request : #Request) -> Bool { http.media_type(request) == #Some("application/json") }

// ---- Client ----

// client returns what calls the procedures of the server at 'base', such as "http://localhost:8080". The endpoints are
// those that the server has; a procedure without one is called at its name.
client = (base : String, endpoints : Array[#Endpoint] = arrays.of()) <- (client : #Http) -> #Remote {
	#Remote(ask = (about : rpc.#About, input : Json, action : (Json) -> ()) {
		endpoint = arrays.find(endpoints, (endpoint) { endpoint.about.name == about.name })
			|> options.default_with(() { default_endpoint(about) })
		request = write_input(endpoint, base, input)
		reached(() {
			@if(
				about.kind == "subscription",
				client.receive(request, (response : #Response) { take_events(endpoint, response, action) }),
				take_answer(endpoint, client.send(request), action),
			)
		})
	})
}

// reached returns the result of 'body', in which a failure of the network is that of a call. Other protocols over HTTP
// use it as well.
reached = [A, N](body : () <- (..N, #Fail[http.HttpError | rpc.#Failed | RpcError]) -> A) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(http.#Unreachable(message, ..))) { raise(rpc.#Unreachable(message = message)) }
	 & (#Error(http.#InvalidUrl(url))) { raise(rpc.#Unreachable(message = "'" <> url <> "' is not an address.")) }
	 & (#Error(http.#InvalidRequest(message))) { raise(rpc.#Unreachable(message = message)) }
	 & (#Error(other : rpc.#Failed | RpcError)) { raise(other) }
}

take_answer = (endpoint : #Endpoint, response : #Response, action : (Json) -> ()) -> () {
	text = http.body_text(response)
	@if(
		response.status != endpoint.status,
		raise_refusal(response.status, response, text),
		@if(schemas.is_nothing(endpoint.about.output), action(json.object()), {
			catch(() { json.parse(text) })
			|> (#Ok(value)) { action(value) }
			 & (#Error(json.#InvalidJson(..))) { raise(rpc.#Unexpected(status = response.status, message = text)) }
		}),
	)
}

// take_events passes each item of a stream to 'action'. The end of a stream has to say that it is the end; otherwise,
// the connection was lost.
take_events = (endpoint : #Endpoint, response : #Response, action : (Json) -> ()) -> () {
	@if(response.status != endpoint.status, raise_refusal(response.status, response, http.body_text(response)), ())
	states.cell(#False(), (ended : () -> Bool, end : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
		http.each_event(response, (event : http.#Event) {
			unknown = () { raise(rpc.#Unexpected(status = response.status, message = event.data)) }
			value = catch(() { json.parse(event.data) })
				|> (#Ok(parsed)) { parsed }
				 & (#Error(json.#InvalidJson(..))) { unknown() }
			event.name
			|> ("message") { action(value) }
			 & ("end") { end(#True()) }
			 & ("failure") {
				(json.get(value, "status"), json.get(value, "error"))
				|> ((#Some(status : Int), #Some(error))) {
					raise(rpc.#Failed(error = error, status = status, message = json.stringify(error)))
				}
				 & (_) { unknown() }
			 }
			 // A later version of the server can say more.
			 & (_) { () }
		})
		@if(ended(), (), raise(rpc.#Unreachable(message = "The connection was lost before the end of '" <> endpoint.about.name <> "'.")))
	})
}

// raise_refusal raises what an answer says that is not the one of the endpoint.
raise_refusal = (status : Int, response : #Response, text : String) -> Never {
	http.media_type(response)
	|> (#Some("application/problem+json")) {
		catch(() { schemas.parse(problem_schema, text) })
		|> (#Ok(parsed)) { raise(schemas.#Invalid(issues = parsed.issues)) }
		 & (#Error(_ : json.#InvalidJson | schemas.#Invalid)) { raise(rpc.#Unexpected(status = status, message = text)) }
	}
	 & (_) {
		catch(() { json.parse(text) })
		|> (#Ok(error)) { raise(rpc.#Failed(error = error, status = status, message = text)) }
		 & (#Error(json.#InvalidJson(..))) { raise(rpc.#Unexpected(status = status, message = text)) }
	 }
}

// write_input returns the request that holds an input.
write_input = (endpoint : #Endpoint, base : String, input : Json) -> #Request {
	object = input |> (object : #Map[String, Json]) { object } & (_) { maps.empty() }
	path = arrays.map(endpoint.path, (part) { @if(is_name(part), path_text(object, name_of(part)), part) })
	query = arrays.flat_map(endpoint.query, ((name, _)) {
		maps.get(object, name)
		|> (#Some(json.#Null())) { arrays.of() }
		 & (#None()) { arrays.of() }
		 & (#Some(items : Array[Json])) { arrays.map(items, (item) { (name, schemas.to_text(item)) }) }
		 & (#Some(value)) { arrays.of((name, schemas.to_text(value))) }
	})
	start = @if(strings.ends_with(base, "/"), base, base <> "/")
	url = http.with_query(start <> strings.join(path, "/"), query)
	endpoint.body
	|> (#None()) { http.request(endpoint.method, url) }
	 & (#Some(body)) {
		elsewhere = arrays.append(
			arrays.map(arrays.filter(endpoint.path, is_name), name_of),
			arrays.map(endpoint.query, ((name, _)) { name }),
		)
		content = body.member
			|> (#Some(member)) { maps.get(object, member) |> options.default_value(json.#Null()) }
			 & (#None()) {
				input |> (object : #Map[String, Json]) -> Json { arrays.fold(elsewhere, object, maps.remove) } & (other) -> Json { other }
			 }
		http.request(
			endpoint.method,
			url,
			body    = json.stringify(content),
			headers = arrays.of(("Content-Type", "application/json; charset=utf-8")),
		)
	 }
}

// path_text returns a member as a part of a path. No encoding keeps some texts from leading to another address, such as
// that of all books instead of one, so it raises for them.
path_text = (object : #Map[String, Json], name : String) -> String {
	text = maps.get(object, name) |> (#Some(value)) { schemas.to_text(value) } & (#None()) { "" }
	@if(
		arrays.contains(arrays.of("", ".", ".."), text),
		raise(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$." <> name, message = "'" <> text <> "' cannot be a part of a path.")))),
		encoding.to_url(text),
	)
}

// ---- Documentation ----

// described returns the handler of 'handler' with one more path: 'GET /openapi.json' is answered with the document.
described = [N](
	title     : String,
	version   : String,
	handlers  : Array[rpc.#Handler[(..N, rpc.#Caller)]],
	endpoints : Array[#Endpoint] = arrays.of(),
) -> http.Handler[(..N)] {
	document = openapi(title, version, handlers, endpoints)
	about = rpc.query("openapi", schemas.nothing, schemas.anything)
	handler(
		arrays.append(handlers, arrays.of(rpc.handle(about, (_ : ()) -> Json { document }))),
		arrays.append(endpoints, arrays.of(get("/openapi.json", about))),
	)
}

// openapi returns the OpenAPI document of these procedures. The schemas of named data are under 'components'. The
// version is 3.1, or 3.2 if there is a subscription, which 3.1 cannot describe.
openapi = [N](
	title     : String,
	version   : String,
	handlers  : Array[rpc.#Handler[(..N)]],
	endpoints : Array[#Endpoint] = arrays.of(),
) -> Json {
	listed = arrays.map(routes_of(handlers, endpoints, "api.openapi"), (route) { route.endpoint })
	shapes = arrays.flat_map(listed, shapes_of)
	(json_schemas, definitions) = schemas.json_schemas(shapes, "#/components/schemas/")
	(paths, _) = arrays.fold(
		listed,
		(maps.empty(), 0),
		((paths : #Map[String, Json], start : Int), endpoint : #Endpoint) -> (#Map[String, Json], Int) {
			used = arrays.slice(json_schemas, start, arrays.length(shapes_of(endpoint)))
			address = address_of(endpoint)
			operations = maps.get(paths, address) |> (#Some(object : #Map[String, Json])) { object } & (_) { maps.empty() }
			entry = maps.insert(operations, strings.to_lower(endpoint.method), operation(endpoint, used))
			(maps.insert(paths, address, entry), start + arrays.length(used))
		},
	)
	streams = arrays.exists(listed, (endpoint) { endpoint.about.kind == "subscription" })
	authenticated = arrays.exists(listed, (endpoint) { endpoint.about.authenticated })
	components = arrays.concat(arrays.of(
		arrays.of(("schemas", definitions)),
		@if(
			authenticated,
			arrays.of(("securitySchemes", json.object(bearer = json.object(type = "http", scheme = "bearer")))),
			arrays.of(),
		),
	))
	json.object(
		openapi    = @if(streams, "3.2.0", "3.1.0"),
		info       = json.object(title = title, version = version),
		paths      = paths,
		components = maps.from_array(components),
	)
}

// A Parameter is a member of the input that is in the address.
Parameter = (name = String, shape = schemas.Shape, is_in_path = Bool)

// parameters_of returns the members in the address, each with whether it is in the path.
parameters_of = (endpoint : #Endpoint) -> Array[Parameter] {
	names = arrays.map(arrays.filter(endpoint.path, is_name), name_of)
	arrays.append(
		arrays.filter(members(endpoint.about.input), ((name, _)) { arrays.contains(names, name) })
		|> arrays.map(((name, shape)) { (name = name, shape = shape, is_in_path = #True()) }),
		arrays.map(endpoint.query, ((name, shape)) { (name = name, shape = shape, is_in_path = #False()) }),
	)
}

// shapes_of returns the shapes that the document of an endpoint needs, in the order in which 'operation' takes their
// schemas.
shapes_of = (endpoint : #Endpoint) -> Array[schemas.Shape] {
	arrays.concat(arrays.of(
		arrays.of(endpoint.about.output, problem_schema.shape),
		endpoint.body |> (#Some(body)) { arrays.of(body.shape) } & (#None()) { arrays.of() },
		arrays.map(endpoint.about.errors, ((_, shape)) { shape }),
		arrays.map(parameters_of(endpoint), (parameter) { parameter.shape }),
	))
}

content = (media_type : String, schema : Json) -> Json { json.object((media_type, json.object(schema = schema))) }

operation = (endpoint : #Endpoint, json_schemas : Array[Json]) -> Json {
	about = endpoint.about
	after_body = @if(options.is_some(endpoint.body), 3, 2)
	after_errors = after_body + arrays.length(about.errors)
	listed = parameters_of(endpoint)
	parameters = arrays.map_indexed(listed, (index, parameter) {
		json.object(
			("name", parameter.name),
			("in", @if(parameter.is_in_path, "path", "query")),
			// No element of a sequence in a query is the empty one, so a request does not have to give it.
			("required", parameter.is_in_path || not(schemas.is_omissible(parameter.shape) || is_sequence(parameter.shape))),
			("schema", arrays.at(json_schemas, after_errors + index)),
		)
	})
	output = arrays.at(json_schemas, 0)
	streams = about.kind == "subscription"
	errors = arrays.zip(about.errors, arrays.skip(json_schemas, after_body))
	success = @if(
		streams,
		json.object(
			description = "The items, as they come.",
			content     = events_content(output, arrays.map(errors, ((_, schema)) { schema })),
		),
		@if(
			schemas.is_nothing(about.output),
			json.object(description = "Success."),
			json.object(description = "Success.", content = content("application/json", output)),
		),
	)
	// The errors of a subscription are events.
	refused = arrays.map(@if(streams, arrays.of(), errors), (((status, _), schema)) {
		(show(status), json.object(description = "An error.", content = content("application/json", schema)))
	})
	checked = @if(
		schemas.is_nothing(about.input),
		arrays.of(),
		arrays.of((
			"400",
			json.object(
				description = "The request is not valid.",
				content     = content("application/problem+json", arrays.at(json_schemas, 1)),
			),
		)),
	)
	responses = maps.from_array(arrays.concat(arrays.of(checked, arrays.of((show(endpoint.status), success)), refused)))
	maps.from_array(arrays.concat(arrays.of(
		arrays.of(("operationId", about.name), ("responses", responses)),
		@if(about.summary == "", arrays.of(), arrays.of(("summary", about.summary))),
		@if(arrays.is_empty(listed), arrays.of(), arrays.of(("parameters", parameters))),
		@if(about.authenticated, arrays.of(("security", arrays.of(json.object(bearer = arrays.of[String]())))), arrays.of()),
		endpoint.body
		|> (#None()) { arrays.of() }
		 & (#Some(_)) {
			arrays.of((
				"requestBody",
				json.object(required = #True(), content = content("application/json", arrays.at(json_schemas, 2))),
			))
		 },
	)))
}

// events_content returns what OpenAPI 3.2 says of a stream: each event, whose data is a text that holds JSON.
events_content = (item : Json, errors : Array[Json]) -> Json {
	event = (name : String, required : Array[Json], schema : Json) -> Json {
		data = json.object(("type", "string"), ("contentMediaType", "application/json"), ("contentSchema", schema))
		json.object(
			type       = "object",
			properties = json.object(event = json.object(const = name), data = data),
			required   = required,
		)
	}
	failure = json.object(
		type       = "object",
		properties = json.object(status = json.object(type = "integer"), error = json.object(("anyOf", errors))),
		required   = arrays.of("status", "error"),
	)
	events = arrays.append(
		arrays.of(
			// An event without a name is a message.
			event("message", arrays.of("data"), item),
			event("end", arrays.of("event", "data"), json.object(type = "null")),
		),
		@if(arrays.is_empty(errors), arrays.of(), arrays.of(event("failure", arrays.of("event", "data"), failure))),
	)
	json.object(("text/event-stream", json.object(("itemSchema", json.object(("oneOf", events))))))
}
