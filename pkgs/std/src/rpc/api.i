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
//     server.listen(api.handler(handlers, endpoints), 8080)                              // the server
//     rpc.call(find_book, (id = 7)) <- (api.client("http://localhost:8080", endpoints)) // the client
//
// Where the members of the input are in a request follows from the path and the method:
//
// - A name in braces is a part of the path: "/books/{id}".
// - Names after a question mark are the query: "/books{?title,tag}".
// - The other members are the query of 'get' and 'delete', and otherwise the members of an object, which is the body.
//
// In a query, a sequence is one parameter for each element, such as '?tag=a&tag=b'. An input that is not a record is the
// body itself. A procedure that has no endpoint is called with 'POST' at its name: "/find_book".
//
// The answer is JSON, and that of a subscription is a stream of server-sent events: one for each item, and then one with
// the name "end", or one with the name "failure", its status, and its error. An error has the status that the procedure
// names. A request that the schema does not accept is answered with 400 and the issues, as RFC 9457 writes problems, and
// a body that is not of the type 'application/json' with 415.
//
// The handlers of procedures that are 'authenticated' find out who calls from the headers of the request, which they
// receive as 'rpc.#Caller', and a client sends a token with every request with 'http.authorized'. The OpenAPI document
// says which operations need it. What a procedure does not cover, such as cookies, is what services and functions are
// for: the function around the handler looks at the request and provides a service.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(cell) = std/concurrency/states,
	(if, not, show) = std/core,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Http, #Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Caller, #Failed, #Handler, #Procedure, #Remote, RpcError) = std/rpc,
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
	described,
	openapi,
	client,
	reached,
)

// A procedure at a method and a path. 'path' has its parts, of which a name in braces is a member of the input. 'query'
// has the members that are in the query, and 'body' says what the body holds. 'status' is that of an answer, unless it
// is an error.
#Endpoint = (
	method = String,
	path   = Array[String],
	query  = Array[(String, schemas.Shape)],
	body   = Option[#Body],
	status = Int,
	about  = #About,
)

// What the body holds: the member with this name, or, if the name is empty, all of 'shape', which are the members that
// are nowhere else, or an input that has no members.
#Body = (member = String, shape = schemas.Shape)

// ---- Endpoints ----

// In these functions, 'status' is that of an answer: 200 unless you say otherwise, or 204 if the answer holds nothing.
// 'body' names a member that is the whole body, such as a list, or a text; the others are then in the query.

get = [I, O, E](
	path      : String,
	procedure : #Procedure[I, O, E, "query" | "subscription"],
	status    : Int = usual_status(procedure.about),
) -> #Endpoint {
	endpoint("GET", path, procedure.about, status, "")
}

post = [I, O, E](
	path      : String,
	procedure : #Procedure[I, O, E, rpc.Kind],
	status    : Int = usual_status(procedure.about),
	body      : String = "",
) -> #Endpoint {
	endpoint("POST", path, procedure.about, status, body)
}

put = [I, O, E](
	path      : String,
	procedure : #Procedure[I, O, E, "mutation"],
	status    : Int = usual_status(procedure.about),
	body      : String = "",
) -> #Endpoint {
	endpoint("PUT", path, procedure.about, status, body)
}

patch = [I, O, E](
	path      : String,
	procedure : #Procedure[I, O, E, "mutation"],
	status    : Int = usual_status(procedure.about),
	body      : String = "",
) -> #Endpoint {
	endpoint("PATCH", path, procedure.about, status, body)
}

delete = [I, O, E](
	path      : String,
	procedure : #Procedure[I, O, E, "mutation"],
	status    : Int = usual_status(procedure.about),
) -> #Endpoint {
	endpoint("DELETE", path, procedure.about, status, "")
}

usual_status = (about : #About) -> Int {
	@if(schemas.is_nothing(about.output) && about.kind != "subscription", 204, 200)
}

// The endpoint of a procedure that has no other.
default_endpoint = (about : #About) -> #Endpoint {
	#Endpoint(
		method = "POST",
		path   = arrays.of(encoding.to_url(about.name)),
		query  = arrays.of(),
		body   = @if(schemas.is_nothing(about.input), #None(), #Some(#Body(member = "", shape = about.input))),
		status = usual_status(about),
		about  = about,
	)
}

// Finds a place for each member of the input. A path that names what is not there stops the program.
endpoint = (method : String, path : String, about : #About, status : Int, body : String) -> #Endpoint {
	wrong = (message : String) { panic("api: '" <> method <> " " <> path <> "' " <> message) }
	(before, after) = strings.index_of(path, "{?")
		|> (#Some(at)) { (strings.take(path, at), strings.skip(path, at)) }
		 & (#None()) { (path, "") }
	parts = arrays.filter(strings.split(before, "/"), (part : String) -> Bool { part != "" })
	named = @if(after == "", arrays.of[String](), strings.split(strings.slice(after, 2, strings.length(after) - 3), ","))
	@if(
		after != "" && not(strings.ends_with(after, "}")) || arrays.exists(parts, (part : String) -> Bool { not(is_name(part)) && has_brace(part) }),
		wrong("has a brace that is not around a whole part."),
		(),
	)
	in_path = arrays.map(arrays.filter(parts, is_name), name_of)
	known = members(about.input)
	placed = arrays.concat(arrays.of(in_path, named, @if(body == "", arrays.of(), arrays.of(body))))
	arrays.each(placed, (name : String) {
		@if(
			arrays.exists(known, (member : (String, schemas.Shape)) -> Bool { member.0 == name }),
			(),
			wrong("names '" <> name <> "', which the input of '" <> about.name <> "' does not have."),
		)
		@if(
			arrays.count(placed, (other : String) -> Bool { other == name }) == 1,
			(),
			wrong("names '" <> name <> "' twice."),
		)
	})
	shape_of = (name : String) -> schemas.Shape {
		arrays.find(known, (member : (String, schemas.Shape)) -> Bool { member.0 == name })
		|> (#Some(member)) { member.1 }
		 & (#None()) { schemas.#Anything() }
	}
	rest = arrays.filter(known, (member : (String, schemas.Shape)) -> Bool { not(arrays.contains(placed, member.0)) })
	bodiless = method == "GET" || method == "DELETE"
	@if(
		bodiless && not(is_record(about.input)),
		wrong("has no body, and the input of '" <> about.name <> "' has no members, which could be in the query."),
		(),
	)
	listed = arrays.map(named, (name : String) -> (String, schemas.Shape) { (name, shape_of(name)) })
	#Endpoint(
		method = method,
		path   = parts,
		query  = @if(bodiless || body != "", arrays.append(listed, rest), listed),
		body = @if(
			bodiless,
			#None(),
			@if(
				body != "",
				#Some(#Body(member = body, shape = shape_of(body))),
				@if(
					arrays.is_empty(rest) && is_record(about.input),
					#None(),
					// A document refers to the input by its name if the body is all of it.
					#Some(#Body(member = "", shape = @if(arrays.is_empty(placed), about.input, schemas.#Object(rest)))),
				),
			),
		),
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

// The shape of each element of a sequence or a tuple, by its position.
elements = (shape : schemas.Shape) -> Option[(Int) -> schemas.Shape] {
	schemas.plain(shape)
	|> (schemas.#Sequence(element)) { #Some((_ : Int) -> schemas.Shape { element }) }
	 & (schemas.#Tuple(found)) {
		#Some((index : Int) -> schemas.Shape { arrays.get(found, index) |> options.default_value(schemas.#Text()) })
	 }
	 & (schemas.#Nullable(inner)) { elements(inner) }
	 & (_) { #None() }
}

// ---- Server ----

// An endpoint with what answers it.
#Route = [N](endpoint = #Endpoint, handler = #Handler[(..N)])

// The routes by the parts of their paths: those that end here, those that continue with a certain part, and those that
// continue with any.
#Node = [N](
	routes = Array[#Route[(..N)]],
	parts  = #Map[String, #Node[(..N)]],
	any    = Option[#Node[(..N)]],
)

// The handler that answers these procedures. A path without a procedure is answered with 404, and a method that its
// path does not have with 405. A literal part of a path is preferred to a name in braces. An endpoint for 'GET' answers
// 'HEAD' as well. The program stops if two endpoints answer the same request and neither is more specific, or if an
// endpoint has no handler.
handler = [N](
	handlers  : Array[#Handler[(..N, #Caller)]],
	endpoints : Array[#Endpoint] = arrays.of(),
) -> http.Handler[(..N)] {
	routes = routes_of(handlers, endpoints)
	arrays.each_indexed(routes, (index : Int, one : #Route[(..N, #Caller)]) {
		arrays.each(arrays.skip(routes, index + 1), (other : #Route[(..N, #Caller)]) {
			@if(
				one.endpoint.method == other.endpoint.method && conflict(one.endpoint.path, other.endpoint.path),
				panic("api: '" <> spelled(one.endpoint) <> "' and '" <> spelled(other.endpoint) <> "' answer the same request, and neither is more specific."),
				(),
			)
		})
	})
	tree = arrays.fold(routes, no_routes(), (node : #Node[(..N, #Caller)], route : #Route[(..N, #Caller)]) -> #Node[(..N, #Caller)] {
		with_route(node, route, 0)
	})
	(message : #Request) -> #Response {
		segments = http.segments(message)
		dispatch(matching(tree, segments, 0), message, segments) <- (#Caller(headers = message.headers))
	}
}

// Every handler with its endpoints.
routes_of = [N](handlers : Array[#Handler[(..N)]], endpoints : Array[#Endpoint]) -> Array[#Route[(..N)]] {
	known = rpc.by_name(handlers)
	arrays.each(endpoints, (endpoint : #Endpoint) {
		@if(
			maps.contains_key(known, endpoint.about.name),
			(),
			panic("api: nothing handles '" <> endpoint.about.name <> "' of '" <> spelled(endpoint) <> "'."),
		)
	})
	arrays.flat_map(handlers, (handler : #Handler[(..N)]) -> Array[#Route[(..N)]] {
		found = arrays.filter(endpoints, (endpoint : #Endpoint) -> Bool { endpoint.about.name == handler.about.name })
		@if(arrays.is_empty(found), arrays.of(default_endpoint(handler.about)), found)
		|> arrays.map((endpoint : #Endpoint) -> #Route[(..N)] { #Route(endpoint = endpoint, handler = handler) })
	})
}

spelled = (endpoint : #Endpoint) -> String { endpoint.method <> " " <> address_of(endpoint) }

address_of = (endpoint : #Endpoint) -> String { "/" <> strings.join(endpoint.path, "/") }

// Whether there is a path that both patterns match, although neither has only what the other matches too.
conflict = (one : Array[String], other : Array[String]) -> Bool {
	arrays.length(one) == arrays.length(other) && {
		parts = arrays.zip(one, other)
		// Each part of the first is at least as specific as that of the second.
		within = (parts : Array[(String, String)]) -> Bool {
			arrays.all(parts, (pair : (String, String)) -> Bool { is_name(pair.1) || pair.0 == pair.1 })
		}
		narrower = within(parts)
		wider = within(arrays.map(parts, (pair : (String, String)) -> (String, String) { (pair.1, pair.0) }))
		meets = arrays.all(parts, (pair : (String, String)) -> Bool { is_name(pair.0) || is_name(pair.1) || pair.0 == pair.1 })
		meets && narrower == wider
	}
}

no_routes = [N]() -> #Node[(..N)] { #Node(routes = arrays.of(), parts = maps.empty(), any = #None()) }

with_route = [N](node : #Node[(..N)], route : #Route[(..N)], depth : Int) -> #Node[(..N)] {
	arrays.get(route.endpoint.path, depth)
	|> (#None()) { #Node(..node, routes = arrays.append(node.routes, arrays.of(route))) }
	 & (#Some(part)) {
		deeper = (found : Option[#Node[(..N)]]) -> #Node[(..N)] {
			with_route(options.default_value(found, no_routes()), route, depth + 1)
		}
		@if(is_name(part), #Node(..node, any = #Some(deeper(node.any))), {
			literal = encoding.from_url(part) |> options.default_value(part)
			#Node(..node, parts = maps.insert(node.parts, literal, deeper(maps.get(node.parts, literal))))
		})
	 }
}

// The routes of a path, the most specific one first.
matching = [N](node : #Node[(..N)], segments : Array[String], depth : Int) -> Array[#Route[(..N)]] {
	arrays.get(segments, depth)
	|> (#None()) { node.routes }
	 & (#Some(segment)) {
		below = (found : Option[#Node[(..N)]]) -> Array[#Route[(..N)]] {
			found |> (#Some(next)) { matching(next, segments, depth + 1) } & (#None()) { arrays.of() }
		}
		arrays.append(below(maps.get(node.parts, segment)), below(node.any))
	 }
}

dispatch = [N](matching : Array[#Route[(..N)]], message : #Request, segments : Array[String]) -> #Response {
	found = (method : String) -> Option[#Route[(..N)]] {
		arrays.find(matching, (route : #Route[(..N)]) -> Bool { route.endpoint.method == method })
	}
	given = found(message.method)
	@if(options.is_none(given) && message.method == "HEAD", found("GET"), given)
	|> (#Some(route)) { answer(route, message, segments) }
	 & (#None()) {
		methods = arrays.map(matching, (route : #Route[(..N)]) -> String { route.endpoint.method })
			|> arrays.flat_map((method : String) -> Array[String] {
				@if(method == "GET", arrays.of("GET", "HEAD"), arrays.of(method))
			})
			|> arrays.distinct
		@if(
			arrays.is_empty(matching),
			http.text("Not Found", status = 404),
			http.with_header(http.text("Method Not Allowed", status = 405), "Allow", strings.join(methods, ", ")),
		)
	 }
}

answer = [N](route : #Route[(..N)], message : #Request, segments : Array[String]) -> #Response {
	endpoint = route.endpoint
	catch(() { route.handler.accept(read_input(endpoint, message, segments)) })
	|> (#Error(schemas.#Invalid(issues))) { problem(issues) }
	 & (#Error(#NotJson())) { http.text("The body has to be of the type application/json.", status = 415) }
	 & (#Ok(run)) {
		@if(
			endpoint.about.kind == "subscription",
			http.events((send : (String | http.#Event) -> ()) {
				catch(() { run((item : Json) { send(json.stringify(item)) }) })
				|> (#Ok(_)) { send(http.event("null", name = "end")) }
				 & (#Error(failed)) {
					send(http.event(json.stringify(json.object(status = failed.status, error = failed.error)), name = "failure"))
				 }
			}, status = endpoint.status),
			cell(#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> #Response {
				catch(() { run(write) })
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

// What a server says of a request that a schema does not accept, as RFC 9457 writes problems.
#Problem = (title = String, status = Int, issues = Array[schemas.#Issue])

problem_schema = @schemas.of[#Problem]()

problem = (issues : Array[schemas.#Issue]) -> #Response {
	content = schemas.stringify(problem_schema, #Problem(title = "Bad Request", status = 400, issues = issues))
	http.with_header(http.text(content, status = 400), "Content-Type", "application/problem+json")
}

// The input that a request holds. What does not fit is left as it is, so that the schema says where it is wrong.
read_input = (endpoint : #Endpoint, message : #Request, segments : Array[String]) -> Json {
	start = endpoint.body
		|> (#None()) { json.object() }
		 & (#Some(body)) { read_body(body, message) }
	start
	|> (found : #Map[String, Json]) {
		shapes = members(endpoint.about.input)
		with_path = arrays.fold(
			arrays.zip(endpoint.path, segments),
			found,
			(found : #Map[String, Json], pair : (String, String)) -> #Map[String, Json] {
				is_name(pair.0)
				|> (#False()) { found }
				 & (#True()) {
					name = name_of(pair.0)
					arrays.find(shapes, (member : (String, schemas.Shape)) -> Bool { member.0 == name })
					|> (#Some(member)) { maps.insert(found, name, schemas.from_text(member.1, pair.1)) }
					 & (#None()) { found }
				 }
			},
		)
		arrays.fold(
			endpoint.query,
			with_path,
			(found : #Map[String, Json], member : (String, schemas.Shape)) -> #Map[String, Json] {
				from_query(member.1, http.queries(message, member.0))
				|> (#Some(value)) { maps.insert(found, member.0, value) }
				 & (#None()) { maps.remove(found, member.0) }
			},
		)
	}
	 & (other) { other }
}

// The value of a member that a query gives with these texts. A sequence has one for each element.
from_query = (shape : schemas.Shape, texts : Array[String]) -> Option[Json] {
	elements(shape)
	|> (#None()) { arrays.get(texts, 0) |> options.map((text : String) -> Json { schemas.from_text(shape, text) }) }
	 & (#Some(element)) {
		@if(
			arrays.is_empty(texts) && schemas.omissible(shape),
			#None(),
			#Some(arrays.map(arrays.indexed(texts), (entry : (Int, String)) -> Json {
				schemas.from_text(element(entry.0), entry.1)
			})),
		)
	 }
}

read_body = (body : #Body, message : #Request) -> Json {
	place = @if(body.member == "", "$", "$." <> body.member)
	text = http.body_text(message)
	// A body that is not there has no members, and the schema says which ones have to be.
	missing = text == "" && body.member == "" && is_record(body.shape)
	@if(missing || is_json(message), (), raise(#NotJson()))
	value = @if(
		missing,
		json.object(),
		catch(() { json.parse(text) })
		|> (#Ok(found)) { found }
		 & (#Error(wrong)) {
			raise(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = place, message = "Expected JSON: " <> wrong.message))))
		 },
	)
	@if(body.member == "", value, json.object((body.member, value)))
}

// A request whose body is of another type, or of none.
#NotJson = ()

// A page of another site can send any other type without the consent of the server, along with the cookies of the server.
is_json = (message : #Request) -> Bool { http.media_type(message) == "application/json" }

// ---- Client ----

// What calls the procedures of the server at 'base', such as "http://localhost:8080". The endpoints are those that the
// server has; a procedure without one is called at its name.
client = (base : String, endpoints : Array[#Endpoint] = arrays.of()) <- (network : #Http) -> #Remote {
	#Remote(ask = (about : #About, input : Json, action : (Json) -> ()) {
		endpoint = arrays.find(endpoints, (endpoint : #Endpoint) -> Bool { endpoint.about.name == about.name })
			|> (#Some(found)) { found }
			 & (#None()) { default_endpoint(about) }
		message = write_input(endpoint, base, input)
		reached(() {
			about.kind == "subscription"
			|> (#True()) { network.receive(message, (response : #Response) { take_events(endpoint, response, action) }) }
			 & (#False()) { take_answer(endpoint, network.send(message), action) }
		})
	})
}

// The result of 'body', in which a failure of the network is that of a call. Other protocols over HTTP use it as well.
reached = [A, N](body : () <- (..N, #Fail[http.HttpError | #Failed | RpcError]) -> A) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(http.#Unreachable(message, ..))) { raise(rpc.#Unreachable(message = message)) }
	 & (#Error(http.#InvalidUrl(url))) { raise(rpc.#Unreachable(message = "'" <> url <> "' is not an address.")) }
	 & (#Error(http.#InvalidRequest(message))) { raise(rpc.#Unreachable(message = message)) }
	 & (#Error(other : #Failed | RpcError)) { raise(other) }
}

take_answer = (endpoint : #Endpoint, response : #Response, action : (Json) -> ()) -> () {
	text = http.body_text(response)
	@if(
		response.status != endpoint.status,
		raise_refusal(response.status, response, text),
		@if(schemas.is_nothing(endpoint.about.output), action(json.object()), {
			catch(() { json.parse(text) })
			|> (#Ok(value)) { action(value) }
			 & (#Error(_)) { raise(rpc.#Unexpected(status = response.status, message = text)) }
		}),
	)
}

// The end of a stream has to say that it is the end. Otherwise, the connection was lost.
take_events = (endpoint : #Endpoint, response : #Response, action : (Json) -> ()) -> () {
	@if(response.status != endpoint.status, raise_refusal(response.status, response, http.body_text(response)), ())
	cell(#False(), (ended : () -> Bool, write : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
		http.each_event(response, (event : http.#Event) {
			unknown = () { raise(rpc.#Unexpected(status = response.status, message = event.data)) }
			value = catch(() { json.parse(event.data) }) |> (#Ok(found)) { found } & (#Error(_)) { unknown() }
			event.name
			|> ("message") { action(value) }
			 & ("end") { write(#True()) }
			 & ("failure") {
				(json.get(value, "status"), json.get(value, "error"))
				|> ((#Some(status : Int), #Some(error))) {
					raise(#Failed(error = error, status = status, message = json.stringify(error)))
				}
				 & (_) { unknown() }
			 }
			 // A later version of the server can say more.
			 & (_) { () }
		})
		@if(ended(), (), raise(rpc.#Unreachable(message = "The connection was lost before the end of '" <> endpoint.about.name <> "'.")))
	})
}

// Raises what an answer says that is not the one of the endpoint.
raise_refusal = (status : Int, response : #Response, text : String) -> Never {
	http.media_type(response)
	|> ("application/problem+json") {
		catch(() { schemas.parse(problem_schema, text) })
		|> (#Ok(found)) { raise(schemas.#Invalid(issues = found.issues)) }
		 & (#Error(_)) { raise(rpc.#Unexpected(status = status, message = text)) }
	}
	 & (_) {
		catch(() { json.parse(text) })
		|> (#Ok(error)) { raise(#Failed(error = error, status = status, message = text)) }
		 & (#Error(_)) { raise(rpc.#Unexpected(status = status, message = text)) }
	 }
}

// The request that holds an input.
write_input = (endpoint : #Endpoint, base : String, input : Json) -> #Request {
	written = input |> (found : #Map[String, Json]) { found } & (_) { maps.empty() }
	path = arrays.map(endpoint.path, (part : String) -> String { @if(is_name(part), path_text(written, name_of(part)), part) })
	query = arrays.flat_map(endpoint.query, (member : (String, schemas.Shape)) -> Array[(String, String)] {
		maps.get(written, member.0)
		|> (#Some(#Null())) { arrays.of() }
		 & (#None()) { arrays.of() }
		 & (#Some(items : Array[Json])) {
			arrays.map(items, (item : Json) -> (String, String) { (member.0, schemas.to_text(item)) })
		 }
		 & (#Some(other)) { arrays.of((member.0, schemas.to_text(other))) }
	})
	start = @if(strings.ends_with(base, "/"), base, base <> "/")
	url = http.with_query(start <> strings.join(path, "/"), query)
	endpoint.body
	|> (#None()) { http.request(endpoint.method, url) }
	 & (#Some(body)) {
		elsewhere = arrays.append(
			arrays.map(arrays.filter(endpoint.path, is_name), name_of),
			arrays.map(endpoint.query, (member : (String, schemas.Shape)) -> String { member.0 }),
		)
		content = @if(
			body.member != "",
			maps.get(written, body.member) |> options.default_value(#Null()),
			input |> (found : #Map[String, Json]) -> Json { arrays.fold(elsewhere, found, maps.remove) } & (other) -> Json { other },
		)
		http.request(
			endpoint.method,
			url,
			body    = json.stringify(content),
			headers = arrays.of(("Content-Type", "application/json; charset=utf-8")),
		)
	 }
}

// A member as a part of a path. No encoding keeps some texts from leading to another address, such as that of all books
// instead of one.
path_text = (written : #Map[String, Json], name : String) -> String {
	text = maps.get(written, name) |> (#Some(value)) { schemas.to_text(value) } & (#None()) { "" }
	@if(
		arrays.contains(arrays.of("", ".", ".."), text),
		raise(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$." <> name, message = "'" <> text <> "' cannot be a part of a path.")))),
		encoding.to_url(text),
	)
}

// ---- Documentation ----

// As 'handler', with one more path: 'GET /openapi.json' is answered with the document.
described = [N](
	title     : String,
	version   : String,
	handlers  : Array[#Handler[(..N, #Caller)]],
	endpoints : Array[#Endpoint] = arrays.of(),
) -> http.Handler[(..N)] {
	document = openapi(title, version, handlers, endpoints)
	about = rpc.query("openapi", schemas.nothing, schemas.anything)
	handler(
		arrays.append(handlers, arrays.of(rpc.handle(about, (_ : ()) -> Json { document }))),
		arrays.append(endpoints, arrays.of(get("/openapi.json", about))),
	)
}

// The OpenAPI document of these procedures. The schemas of named data are under 'components'. The version is 3.1, or 3.2
// if there is a subscription, which 3.1 cannot describe.
openapi = [N](
	title     : String,
	version   : String,
	handlers  : Array[#Handler[(..N)]],
	endpoints : Array[#Endpoint] = arrays.of(),
) -> Json {
	listed = arrays.map(routes_of(handlers, endpoints), (route : #Route[(..N)]) -> #Endpoint { route.endpoint })
	shapes = arrays.flat_map(listed, shapes_of)
	(written, definitions) = schemas.json_schemas(shapes, "#/components/schemas/")
	(paths, _) = arrays.fold(
		listed,
		(maps.empty(), 0),
		(state : (#Map[String, Json], Int), endpoint : #Endpoint) -> (#Map[String, Json], Int) {
			used = arrays.slice(written, state.1, arrays.length(shapes_of(endpoint)))
			address = address_of(endpoint)
			before = maps.get(state.0, address) |> (#Some(found : #Map[String, Json])) { found } & (_) { maps.empty() }
			entry = maps.insert(before, strings.to_lower(endpoint.method), operation(endpoint, used))
			(maps.insert(state.0, address, entry), state.1 + arrays.length(used))
		},
	)
	streams = arrays.exists(listed, (endpoint : #Endpoint) -> Bool { endpoint.about.kind == "subscription" })
	authenticated = arrays.exists(listed, (endpoint : #Endpoint) -> Bool { endpoint.about.authenticated })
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

// The members in the address, each with whether it is in the path.
parameters_of = (endpoint : #Endpoint) -> Array[(String, schemas.Shape, Bool)] {
	names = arrays.map(arrays.filter(endpoint.path, is_name), name_of)
	arrays.append(
		arrays.filter(members(endpoint.about.input), (member : (String, schemas.Shape)) -> Bool { arrays.contains(names, member.0) })
		|> arrays.map((member : (String, schemas.Shape)) -> (String, schemas.Shape, Bool) { (member.0, member.1, #True()) }),
		arrays.map(endpoint.query, (member : (String, schemas.Shape)) -> (String, schemas.Shape, Bool) { (member.0, member.1, #False()) }),
	)
}

// The shapes that the document of an endpoint needs, in the order in which 'operation' takes their schemas.
shapes_of = (endpoint : #Endpoint) -> Array[schemas.Shape] {
	arrays.concat(arrays.of(
		arrays.of(endpoint.about.output, problem_schema.shape),
		endpoint.body |> (#Some(body)) { arrays.of(body.shape) } & (#None()) { arrays.of() },
		arrays.map(endpoint.about.errors, (entry : (Int, schemas.Shape)) -> schemas.Shape { entry.1 }),
		arrays.map(parameters_of(endpoint), (parameter : (String, schemas.Shape, Bool)) -> schemas.Shape { parameter.1 }),
	))
}

content = (media_type : String, schema : Json) -> Json { json.object((media_type, json.object(schema = schema))) }

operation = (endpoint : #Endpoint, written : Array[Json]) -> Json {
	about = endpoint.about
	after_body = @if(options.is_some(endpoint.body), 3, 2)
	after_errors = after_body + arrays.length(about.errors)
	listed = parameters_of(endpoint)
	parameters = arrays.map(arrays.indexed(listed), (entry : (Int, (String, schemas.Shape, Bool))) -> Json {
		(name, shape, in_path) = entry.1
		json.object(
			("name", name),
			("in", @if(in_path, "path", "query")),
			// No element of a sequence in a query is the empty one, so a request does not have to give it.
			("required", in_path || not(schemas.omissible(shape) || is_sequence(shape))),
			("schema", arrays.at(written, after_errors + entry.0)),
		)
	})
	output = arrays.at(written, 0)
	streams = about.kind == "subscription"
	errors = arrays.zip(about.errors, arrays.skip(written, after_body))
	answered = @if(
		streams,
		json.object(
			description = "The items, as they come.",
			content     = events_content(output, arrays.map(errors, (entry : ((Int, schemas.Shape), Json)) -> Json { entry.1 })),
		),
		@if(
			schemas.is_nothing(about.output),
			json.object(description = "Success."),
			json.object(description = "Success.", content = content("application/json", output)),
		),
	)
	// The errors of a subscription are events.
	refused = arrays.map(@if(streams, arrays.of(), errors), (entry : ((Int, schemas.Shape), Json)) -> (String, Json) {
		(show(entry.0.0), json.object(description = "An error.", content = content("application/json", entry.1)))
	})
	checked = @if(
		schemas.is_nothing(about.input),
		arrays.of(),
		arrays.of((
			"400",
			json.object(
				description = "The request is not valid.",
				content     = content("application/problem+json", arrays.at(written, 1)),
			),
		)),
	)
	responses = maps.from_array(arrays.concat(arrays.of(checked, arrays.of((show(endpoint.status), answered)), refused)))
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
				json.object(required = #True(), content = content("application/json", arrays.at(written, 2))),
			))
		 },
	)))
}

// What OpenAPI 3.2 says of a stream: each event, whose data is a text that holds JSON.
events_content = (item : Json, errors : Array[Json]) -> Json {
	event = (name : String, required : Array[Json], schema : Json) -> Json {
		written = json.object(("type", "string"), ("contentMediaType", "application/json"), ("contentSchema", schema))
		json.object(
			type       = "object",
			properties = json.object(event = json.object(const = name), data = written),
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
