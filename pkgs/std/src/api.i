// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// HTTP interfaces that are described once. An endpoint says what a request holds and what answers it, with schemas.
// From the description follow a server, a client whose calls have types, and an OpenAPI document.
//
//     book = @schema.of((id = schema.int, title = schema.string))
//     missing = @schema.of(#NoSuchBook(id = schema.int))
//
//     get_book = api.get("/books/{id}", book)
//         |> api.parameters(@schema.of((id = schema.int)))
//         |> api.failing(missing, status = 404)
//
//     handler = api.router(api.handle(get_book, (found, _) { load(found.id) }))
//     server.listen(handler, 8080)                        // the server
//     api.call(get_book, "http://localhost:8080", (id = 7), ())     // the client
//
// A name in braces in a path is a member of the parameters; the other members of the parameters are the query, where a
// sequence is written as one parameter for each element, such as '?tag=a&tag=b'. What a request holds that the schemas
// do not accept is answered with 400 and the issues. A handler raises an error of the endpoint, and the client raises
// the same value.
//
// What a description does not cover, such as credentials, is what services and functions are for. A handler that
// needs the request declares it, 'api.handle(get_book, (found, _) <- (message : http.#Request) { ... })', and a client
// that adds a header provides an '#Http' of its own around another.

(
	std/arrays,
	(if, not, show) = std/core,
	std/encoding,
	(catch, raise) = std/failures,
	(#Http, #Request, #Response) = std/http,
	(#Null, Json) = std/json,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	data = std/schema,
	std/strings,
)

(
	#Endpoint(..),
	#Failure(..),
	#Route(..),
	get,
	post,
	put,
	patch,
	delete,
	parameters,
	failing,
	status,
	summary,
	handle,
	router,
	call,
	openapi,
	described,
)

// The errors of an endpoint: how they are written, and the status of each by the name of its case.
#Failure = [E](schema = data.#Schema[E], statuses = Array[(String, Int)], status = Int)

// A request and its answers. 'P' is what the path and the query hold, 'B' the body, 'R' the result, and 'E' what can
// go wrong.
#Endpoint = [P, B, R, E](
	method     = String,
	path       = String,
	summary    = String,
	parameters = data.#Schema[P],
	body       = data.#Schema[B],
	response   = data.#Schema[R],
	status     = Int,
	failure    = Option[#Failure[E]],
)

// ---- Endpoints ----

get = [R](path : String, response : data.#Schema[R]) -> #Endpoint[(), (), R, Never] {
	endpoint("GET", path, data.nothing, response)
}

post = [B, R](path : String, body : data.#Schema[B], response : data.#Schema[R]) -> #Endpoint[(), B, R, Never] {
	endpoint("POST", path, body, response)
}

put = [B, R](path : String, body : data.#Schema[B], response : data.#Schema[R]) -> #Endpoint[(), B, R, Never] {
	endpoint("PUT", path, body, response)
}

patch = [B, R](path : String, body : data.#Schema[B], response : data.#Schema[R]) -> #Endpoint[(), B, R, Never] {
	endpoint("PATCH", path, body, response)
}

delete = [R](path : String, response : data.#Schema[R]) -> #Endpoint[(), (), R, Never] {
	endpoint("DELETE", path, data.nothing, response)
}

endpoint = [B, R](
	method   : String,
	path     : String,
	body     : data.#Schema[B],
	response : data.#Schema[R],
) -> #Endpoint[(), B, R, Never] {
	#Endpoint(
		method     = method,
		path       = path,
		summary    = "",
		parameters = data.nothing,
		body       = body,
		response   = response,
		status     = @if(is_nothing(response.shape), 204, 200),
		failure    = #None(),
	)
}

// The endpoint with a path and a query that hold this.
parameters = [P, Q, B, R, E](from : #Endpoint[P, B, R, E], described : data.#Schema[Q]) -> #Endpoint[Q, B, R, E] {
	#Endpoint(
		method     = from.method,
		path       = from.path,
		summary    = from.summary,
		parameters = described,
		body       = from.body,
		response   = from.response,
		status     = from.status,
		failure    = from.failure,
	)
}

// The endpoint with errors. 'statuses' pairs the name of a case with its status; a case that is not listed has
// 'status', which is 422 unless you say otherwise: the request was understood and then refused.
failing = [P, B, R, F](
	from     : #Endpoint[P, B, R, Never],
	errors   : data.#Schema[F],
	statuses : Array[(String, Int)] = arrays.of(),
	status   : Int = 422,
) -> #Endpoint[P, B, R, F] {
	#Endpoint(
		method     = from.method,
		path       = from.path,
		summary    = from.summary,
		parameters = from.parameters,
		body       = from.body,
		response   = from.response,
		status     = from.status,
		failure    = #Some(#Failure(schema = errors, statuses = statuses, status = status)),
	)
}

// The endpoint with this status of success.
status = [P, B, R, E](from : #Endpoint[P, B, R, E], code : Int) -> #Endpoint[P, B, R, E] {
	#Endpoint(
		method     = from.method,
		path       = from.path,
		summary    = from.summary,
		parameters = from.parameters,
		body       = from.body,
		response   = from.response,
		status     = code,
		failure    = from.failure,
	)
}

// The endpoint with a short description, for its documentation.
summary = [P, B, R, E](from : #Endpoint[P, B, R, E], text : String) -> #Endpoint[P, B, R, E] {
	#Endpoint(
		method     = from.method,
		path       = from.path,
		summary    = text,
		parameters = from.parameters,
		body       = from.body,
		response   = from.response,
		status     = from.status,
		failure    = from.failure,
	)
}

// ---- Server ----

// What a document says about a route.
#Documented = (
	method     = String,
	path       = String,
	summary    = String,
	parameters = data.Shape,
	body       = data.Shape,
	response   = data.Shape,
	status     = Int,
	failure    = Option[(data.Shape, Array[(String, Int)], Int)],
)

// An endpoint with what answers it.
#Route = [N](
	document = #Documented,
	answer   = (#Request, #Map[String, String]) <- (..N, #Fail[#Response]) -> #Response,
)

// Answers an endpoint. 'serve' receives the parameters and the body, and returns the result or raises an error of the
// endpoint. It can also need the request that it answers.
handle = [P, B, R, E, N](
	endpoint : #Endpoint[P, B, R, E],
	serve    : (P, B) <- (..N, #Request, #Fail[E]) -> R,
) -> #Route[(..N)] {
	#Route(
		document = document_of(endpoint),
		answer = (message : #Request, captured : #Map[String, String]) -> #Response {
			found = read_parameters(endpoint.parameters, message, captured)
			content = read_body(endpoint.body, message)
			catch(() { serve(found, content) <- (message) })
			|> (#Ok(result)) { succeeded(endpoint.response, endpoint.status, result) }
			 & (#Error(error)) { failed(endpoint.failure, error) }
		},
	)
}

document_of = [P, B, R, E](endpoint : #Endpoint[P, B, R, E]) -> #Documented {
	#Documented(
		method     = endpoint.method,
		path       = endpoint.path,
		summary    = endpoint.summary,
		parameters = endpoint.parameters.shape,
		body       = endpoint.body.shape,
		response   = endpoint.response.shape,
		status     = endpoint.status,
		failure    = endpoint.failure
			|> (#Some(failure)) { #Some((failure.schema.shape, failure.statuses, failure.status)) }
			 & (#None()) { #None() },
	)
}

invalid = [A](issues : Array[data.#Issue]) <- (fail : #Fail[#Response]) -> A {
	members = arrays.map(issues, (issue : data.#Issue) -> Json {
		json.object(("path", issue.path), ("message", issue.message))
	})
	fail.raise(http.json_response(json.object(("issues", members)), status = 400))
}

read_parameters = [P](schema : data.#Schema[P], message : #Request, captured : #Map[String, String]) -> P {
	found = arrays.fold(
		members(schema.shape),
		maps.empty(),
		(found : #Map[String, Json], member : (String, data.Shape)) -> #Map[String, Json] {
			parameter(member.0, member.1, message, captured)
			|> (#Some(value)) { maps.insert(found, member.0, value) }
			 & (#None()) { found }
		},
	)
	data.validate(schema, found) |> (#Ok(value)) { value } & (#Error(issues)) { invalid(issues) }
}

// The value of a parameter: from the path, or from the query, which gives each element of a sequence by itself.
parameter = (name : String, shape : data.Shape, message : #Request, captured : #Map[String, String]) -> Option[Json] {
	maps.get(captured, name)
	|> (#Some(text)) { #Some(data.from_text(shape, text)) }
	 & (#None()) {
		given = http.queries(message, name)
		elements(shape)
		|> (#None()) {
			arrays.get(given, 0) |> options.map((text : String) -> Json { data.from_text(shape, text) })
		}
		 & (#Some(element)) {
			@if(
				arrays.is_empty(given) && is_optional(shape),
				#None(),
				#Some(arrays.map(arrays.indexed(given), (entry : (Int, String)) -> Json {
					data.from_text(element(entry.0), entry.1)
				})),
			)
		 }
	 }
}

// The shape of each element of a sequence or a tuple, by its position.
elements = (shape : data.Shape) -> Option[(Int) -> data.Shape] {
	data.plain(shape)
	|> (data.#Sequence(element)) { #Some((_ : Int) -> data.Shape { element }) }
	 & (data.#Tuple(found)) {
		#Some((index : Int) -> data.Shape { arrays.get(found, index) |> options.default_value(data.#Text()) })
	 }
	 & (data.#Nullable(inner)) { elements(inner) }
	 & (_) { #None() }
}

read_body = [B](schema : data.#Schema[B], message : #Request) -> B {
	value = @if(
		is_nothing(schema.shape),
		json.object(),
		catch(() { json.parse(http.body_text(message)) })
		|> (#Ok(found)) { found }
		 & (#Error(problem)) {
			invalid(arrays.of(data.#Issue(path = "$", message = "Expected JSON: " <> problem.message)))
		 },
	)
	data.validate(schema, value) |> (#Ok(found)) { found } & (#Error(issues)) { invalid(issues) }
}

succeeded = [R](schema : data.#Schema[R], code : Int, result : R) -> #Response {
	@if(is_nothing(schema.shape), http.empty(code), http.json_response(data.encode(schema, result), status = code))
}

failed = [E](failure : Option[#Failure[E]], error : E) -> #Response {
	failure
	|> (#Some(described)) {
		http.json_response(data.encode(described.schema, error), status = status_of(described, error))
	}
	 & (#None()) { panic("api: an endpoint without errors raised one.") }
}

// The status with which an error is answered.
status_of = [E](described : #Failure[E], error : E) -> Int {
	name = case_name(data.encode(described.schema, error), described.schema.shape)
	arrays.find(described.statuses, (pair : (String, Int)) -> Bool { pair.0 == name })
	|> (#Some(pair)) { pair.1 }
	 & (#None()) { described.status }
}

// The name of the case that was written: its '$type' member, its name, or the name of the data.
case_name = (written : Json, shape : data.Shape) -> String {
	written
	|> (name : String) { name }
	 & (fields : #Map[String, Json]) {
		maps.get(fields, "$type") |> (#Some(name : String)) { name } & (_) { shape_name(shape) }
	 }
	 & (_) { shape_name(shape) }
}

shape_name = (shape : data.Shape) -> String {
	shape
	|> (data.#Named(name, _, _)) { name }
	 & (data.#Noted(inner, _)) { shape_name(inner) }
	 & (_) { "" }
}

// The handler that answers these routes. A path without a route is answered with 404, and a method that its path does
// not have with 405. A literal part of a path is preferred to a name in braces. If two routes answer the same request
// and neither is more specific, the program stops. A route for GET answers HEAD as well.
router = [N](..routes : #Route[(..N)]) -> http.Handler[(..N)] {
	ordered = arrays.sort_by(arrays.of(..routes), (route : #Route[(..N)]) -> Int {
		arrays.count(pattern(route.document.path), is_name)
	})
	documents = arrays.map(ordered, (route : #Route[(..N)]) -> #Documented { route.document })
	arrays.each(documents, (one : #Documented) {
		check_names(one.method, one.path, one.parameters)
	})
	arrays.each_indexed(documents, (index : Int, one : #Documented) {
		arrays.each(arrays.skip(documents, index + 1), (other : #Documented) {
			@if(
				one.method == other.method && conflict(pattern(one.path), pattern(other.path)),
				panic("api: '" <> spelled(one) <> "' and '" <> spelled(other) <> "' answer the same request, and neither is more specific."),
				(),
			)
		})
	})
	(message : #Request) -> #Response { dispatch(ordered, message) }
}

spelled = (route : #Documented) -> String { route.method <> " " <> route.path }

// Whether there is a path that both patterns match, although neither has only what the other matches too.
conflict = (one : Array[String], other : Array[String]) -> Bool {
	parts = arrays.zip(one, other)
	// Each part of the first is at least as specific as that of the second.
	within = (parts : Array[(String, String)]) -> Bool {
		arrays.forall(parts, (pair : (String, String)) -> Bool { is_name(pair.1) || pair.0 == pair.1 })
	}
	narrower = within(parts)
	wider = within(arrays.map(parts, (pair : (String, String)) -> (String, String) { (pair.1, pair.0) }))
	arrays.length(one) == arrays.length(other)
		&& arrays.forall(parts, (pair : (String, String)) -> Bool { is_name(pair.0) || is_name(pair.1) || pair.0 == pair.1 })
		&& narrower == wider
}

// Stops the program if the path has a name that is not a member of the parameters, which nothing could read or write.
check_names = (method : String, path : String, parameters : data.Shape) -> () {
	known = arrays.map(members(parameters), (member : (String, data.Shape)) -> String { member.0 })
	arrays.each(arrays.filter(pattern(path), is_name), (part : String) {
		@if(
			arrays.contains(known, named(part)),
			(),
			panic("api: the parameters of '" <> method <> " " <> path <> "' do not have '" <> named(part) <> "'."),
		)
	})
}

dispatch = [N](routes : Array[#Route[(..N)]], message : #Request) -> #Response {
	segments = http.segments(message)
	matching = arrays.filter(routes, (route : #Route[(..N)]) -> Bool { matches(pattern(route.document.path), segments) })
	arrays.is_empty(matching)
	|> (#True()) { http.text("Not Found", status = 404) }
	 & (#False()) {
		found = (method : String) -> Option[#Route[(..N)]] {
			arrays.find(matching, (route : #Route[(..N)]) -> Bool { route.document.method == method })
		}
		given = found(message.method)
		chosen = @if(options.is_none(given) && message.method == "HEAD", found("GET"), given)
		chosen
		|> (#Some(route)) { route.answer(message, captures(pattern(route.document.path), segments)) }
		 & (#None()) {
			methods = arrays.map(matching, (route : #Route[(..N)]) -> String { route.document.method })
				|> arrays.flat_map((method : String) -> Array[String] {
					@if(method == "GET", arrays.of("GET", "HEAD"), arrays.of(method))
				})
				|> arrays.distinct
				|> strings.join(", ")
			http.with_header(http.text("Method Not Allowed", status = 405), "Allow", methods)
		 }
	 }
}

pattern = (path : String) -> Array[String] {
	strings.split(path, "/") |> arrays.filter((part : String) -> Bool { part != "" })
}

is_name = (part : String) -> Bool { strings.starts_with(part, "{") && strings.ends_with(part, "}") }

named = (part : String) -> String { strings.slice(part, 1, strings.length(part) - 2) }

matches = (parts : Array[String], segments : Array[String]) -> Bool {
	arrays.length(parts) == arrays.length(segments)
		&& arrays.forall(arrays.zip(parts, segments), (pair : (String, String)) -> Bool { is_name(pair.0) || pair.0 == pair.1 })
}

captures = (parts : Array[String], segments : Array[String]) -> #Map[String, String] {
	arrays.fold(
		arrays.zip(parts, segments),
		maps.empty(),
		(found : #Map[String, String], pair : (String, String)) -> #Map[String, String] {
			@if(is_name(pair.0), maps.insert(found, named(pair.0), pair.1), found)
		},
	)
}

members = (shape : data.Shape) -> Array[(String, data.Shape)] {
	data.plain(shape) |> (data.#Object(found)) { found } & (_) { arrays.of() }
}

is_nothing = (shape : data.Shape) -> Bool {
	data.plain(shape) |> (data.#Object(found)) { arrays.is_empty(found) } & (_) { #False() }
}

// ---- Client ----

// Sends the request of an endpoint to the server at 'base', such as "http://localhost:8080". An error of the endpoint
// is raised as the server raised it. A response that is neither a result nor an error is raised as 'http.#Status'.
call = [P, B, R, E](
	endpoint   : #Endpoint[P, B, R, E],
	base       : String,
	parameters : P,
	body       : B,
) <- (client : #Http) -> R {
	check_names(endpoint.method, endpoint.path, endpoint.parameters.shape)
	written = data.encode(endpoint.parameters, parameters)
		|> (found : #Map[String, Json]) { found }
		 & (_) { maps.empty() }
	parts = pattern(endpoint.path)
	value_of = (part : String) -> String { as_text(maps.get(written, named(part))) }
	path = arrays.map(parts, (part : String) -> String { @if(is_name(part), encoding.to_url(value_of(part)), part) })
	address = base <> "/" <> strings.join(path, "/")
	// No encoding keeps these from leading to another address, such as that of all books instead of one.
	arrays.exists(parts, (part : String) -> Bool { is_name(part) && arrays.contains(arrays.of("", ".", ".."), value_of(part)) })
	|> (#True()) { raise(http.#InvalidUrl(url = address)) }
	 & (#False()) { () }
	in_path = arrays.map(arrays.filter(parts, is_name), named)
	rest = arrays.filter(maps.to_array(written), (pair : (String, Json)) -> Bool {
		not(arrays.contains(in_path, pair.0)) && pair.1 != #Null()
	})
	query = arrays.flat_map(rest, (pair : (String, Json)) -> Array[(String, String)] {
		pair.1
		|> (items : Array[Json]) {
			arrays.map(items, (item : Json) -> (String, String) { (pair.0, as_text(#Some(item))) })
		}
		 & (other) { arrays.of((pair.0, as_text(#Some(other)))) }
	})
	url = http.with_query(address, query)
	sent = is_nothing(endpoint.body.shape)
		|> (#True()) { http.request(endpoint.method, url) }
		 & (#False()) {
			http.request(
				endpoint.method,
				url,
				body    = json.stringify(data.encode(endpoint.body, body)),
				headers = arrays.of(("Content-Type", "application/json; charset=utf-8")),
			)
		 }
	answer = client.send(sent)
	answer.status == endpoint.status
	|> (#True()) {
		value = @if(is_nothing(endpoint.response.shape), json.object(), json.parse(http.body_text(answer)))
		data.decode(endpoint.response, value)
	}
	 & (#False()) { raise_answer(endpoint.failure, answer) }
}

// The text of a value in a path or in a query.
as_text = (value : Option[Json]) -> String {
	value
	|> (#Some(text : String)) { text }
	 & (#Some(items : Array[Json])) {
		arrays.map(items, (item : Json) -> String { as_text(#Some(item)) }) |> strings.join(",")
	 }
	 & (#Some(#Null())) { "" }
	 & (#Some(other)) { json.stringify(other) }
	 & (#None()) { "" }
}

// Raises the error that the response describes.
raise_answer = [A, E](failure : Option[#Failure[E]], answer : #Response) -> A {
	unknown = () { raise(http.#Status(status = answer.status, body = http.body_text(answer))) }
	failure
	|> (#Some(described)) {
		// An error that has no members can be read from any object, so the status decides as well.
		catch(() { data.parse(described.schema, http.body_text(answer)) })
		|> (#Ok(error)) { @if(status_of(described, error) == answer.status, raise(error), unknown()) }
		 & (#Error(_)) { unknown() }
	}
	 & (#None()) { unknown() }
}

// ---- Documentation ----

// The OpenAPI 3.1 document of these routes. The schemas of named data are under 'components'.
openapi = [N](title : String, version : String, ..routes : #Route[(..N)]) -> Json {
	documents = arrays.map(arrays.of(..routes), (route : #Route[(..N)]) -> #Documented { route.document })
	shapes = arrays.flat_map(documents, shapes_of)
	(schemas, definitions) = data.json_schemas(shapes, "#/components/schemas/")
	(paths, _) = arrays.fold(
		documents,
		(maps.empty(), 0),
		(state : (#Map[String, Json], Int), route : #Documented) -> (#Map[String, Json], Int) {
			used = arrays.slice(schemas, state.1, arrays.length(shapes_of(route)))
			before = maps.get(state.0, route.path) |> (#Some(found : #Map[String, Json])) { found } & (_) { maps.empty() }
			entry = maps.insert(before, strings.to_lower(route.method), operation(route, used))
			(maps.insert(state.0, route.path, entry), state.1 + arrays.length(used))
		},
	)
	json.object(
		("openapi", "3.1.0"),
		("info", json.object(("title", title), ("version", version))),
		("paths", paths),
		("components", json.object(("schemas", definitions))),
	)
}

// A route that answers 'GET /openapi.json' with the document of these routes.
described = [N, M](title : String, version : String, ..routes : #Route[(..N)]) -> #Route[(..M)] {
	document = openapi(title, version, ..routes)
	handle(get("/openapi.json", data.anything), (_ : (), _ : ()) -> Json { document })
}

// The errors of a route by status, each as the shape of its cases.
cases_by_status = (route : #Documented) -> Array[(Int, data.Shape)] {
	route.failure
	|> (#None()) { arrays.of() }
	 & (#Some((shape, statuses, fallback))) {
		code_of = (name : String) -> Int {
			arrays.find(statuses, (pair : (String, Int)) -> Bool { pair.0 == name })
			|> (#Some(pair)) { pair.1 }
			 & (#None()) { fallback }
		}
		data.plain(shape)
		|> (data.#Union(cases)) {
			codes = arrays.distinct(arrays.sort(arrays.map(cases, (entry : (String, data.Shape)) -> Int {
				code_of(entry.0)
			})))
			arrays.map(codes, (code : Int) -> (Int, data.Shape) {
				(code, data.#Union(arrays.filter(cases, (entry : (String, data.Shape)) -> Bool { code_of(entry.0) == code })))
			})
		}
		 & (_) { arrays.of((code_of(shape_name(shape)), shape)) }
	 }
}

// The shapes that the document of a route needs, in the order in which 'operation' takes their schemas.
shapes_of = (route : #Documented) -> Array[data.Shape] {
	arrays.concat(arrays.of(
		arrays.map(members(route.parameters), (member : (String, data.Shape)) -> data.Shape { member.1 }),
		arrays.of(route.body, route.response),
		arrays.map(cases_by_status(route), (entry : (Int, data.Shape)) -> data.Shape { entry.1 }),
	))
}

content = (schema : Json) -> Json { json.object(("application/json", json.object(("schema", schema)))) }

operation = (route : #Documented, schemas : Array[Json]) -> Json {
	names = arrays.map(arrays.filter(pattern(route.path), is_name), named)
	listed = members(route.parameters)
	count = arrays.length(listed)
	parameters = arrays.map(arrays.indexed(listed), (entry : (Int, (String, data.Shape))) -> Json {
		name = entry.1.0
		in_path = arrays.contains(names, name)
		json.object(
			("name", name),
			("in", @if(in_path, "path", "query")),
			// No element of a sequence in a query is the empty one, so a request does not have to give it.
			("required", in_path || not(is_optional(entry.1.1) || is_sequence(entry.1.1))),
			("schema", arrays.at(schemas, entry.0)),
		)
	})
	answered = is_nothing(route.response)
		|> (#True()) { json.object(("description", "Success.")) }
		 & (#False()) { json.object(("description", "Success."), ("content", content(arrays.at(schemas, count + 1)))) }
	refused = arrays.map(arrays.indexed(cases_by_status(route)), (entry : (Int, (Int, data.Shape))) -> (String, Json) {
		body = arrays.at(schemas, count + 2 + entry.0)
		(show(entry.1.0), json.object(("description", "An error."), ("content", content(body))))
	})
	checked = @if(
		count == 0 && is_nothing(route.body),
		arrays.of(),
		arrays.of(("400", json.object(("description", "The request is not valid.")))),
	)
	responses = maps.of_array(arrays.concat(arrays.of(checked, arrays.of((show(route.status), answered)), refused)))
	base = maps.of_array(arrays.of(("responses", responses)))
	titled = @if(route.summary == "", base, maps.insert(base, "summary", route.summary))
	with_parameters = @if(count == 0, titled, maps.insert(titled, "parameters", parameters))
	@if(
		is_nothing(route.body),
		with_parameters,
		maps.insert(
			with_parameters,
			"requestBody",
			json.object(("required", #True()), ("content", content(arrays.at(schemas, count)))),
		),
	)
}

is_optional = (shape : data.Shape) -> Bool {
	shape
	|> (data.#Nullable(_)) { #True() }
	 & (data.#Noted(_, data.#Default(_))) { #True() }
	 & (data.#Noted(inner, _)) { is_optional(inner) }
	 & (data.#Named(_, _, inner)) { is_optional(inner) }
	 & (_) { #False() }
}

is_sequence = (shape : data.Shape) -> Bool {
	data.plain(shape) |> (data.#Sequence(_)) { #True() } & (_) { #False() }
}
