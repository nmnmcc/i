// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The side of the Model Context Protocol that calls. It can find out what a server offers, and use it, which is what a
// program with a language model does:
//
//     assistant = client.connect("https://example.com/mcp", "my-program", "1.0.0")
//     tools = client.tools(assistant)
//     found = client.call(assistant, arrays.at(tools, 0), json.object(id = 1))
//
// If you have the descriptions of the procedures, 'remote' calls them as 'rpc.call' does, with their types.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/coroutines,
	std/concurrency/scopes,
	std/concurrency/tasks,
	(bound, if) = std/core,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Http) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Remote) = std/rpc,
	std/rpc/json_rpc/peers,
	std/rpc/mcp,
	std/rpc/mcp/contents,
	std/rpc/mcp/mapping,
	std/rpc/mcp/wire,
)

(
	#Respondent(..),
	#Connection(..),
	#Discovered(..),
	#Tool(..),
	#Result(..),
	#Resource(..),
	#Prompt(..),
	#Argument(..),
	nobody,
	connect,
	over,
	request,
	discover,
	tools,
	call,
	resources,
	templates,
	read,
	prompts,
	prompt,
	complete,
	listen,
	remote,
)

// ---- Connections ----

// A #Respondent is what answers the questions of a server, such as by showing a form to a person: what it can do, as
// the protocol writes capabilities, and a function from the method and the parameters of a question to the answer.
#Respondent = (capabilities = #Map[String, Json], answer = (String, Json) -> Json)

// nobody is a program that answers no questions. A server should not ask it any.
nobody = #Respondent(capabilities = maps.empty(), answer = (_ : String, _ : Json) -> Json { json.#Null() })

// A #Connection sends requests to a server. 'send' takes the method, the parameters, the headers that HTTP needs in
// addition, the number of times that the request has been sent before, and what wants to know the progress. It returns
// the message that answers the request.
#Connection = (
	respondent = #Respondent,
	send       = (Sent) <- (#Fail[rpc.#Failed | rpc.RpcError]) -> Json,
)

Sent = (
	method  = String,
	params  = #Map[String, Json],
	headers = Array[(String, String)],
	round   = Int,
	watch   = Option[(peers.#Call) -> ()],
)

// introduced returns the parameters with what each request says about the program that sends it.
introduced = (
	name       : String,
	version    : String,
	respondent : #Respondent,
	sent       : Sent,
	id         : Int,
) -> #Map[String, Json] {
	metadata = json.object(
		(wire.meta("protocolVersion"), wire.revision),
		(wire.meta("clientInfo"), json.object(name = name, version = version)),
		(wire.meta("clientCapabilities"), respondent.capabilities),
	)
	maps.insert(sent.params, "_meta", @if(options.is_some(sent.watch), maps.insert(metadata, "progressToken", id), metadata))
}

ignored = (_ : peers.#Call) { () }

// connect returns a connection to the server at an address of HTTP. 'name' and 'version' are those of this program.
connect = (
	url        : String,
	name       : String,
	version    : String,
	respondent : #Respondent = nobody,
) <- (client : #Http) -> #Connection {
	#Connection(respondent = respondent, send = (sent : Sent) -> Json {
		params = introduced(name, version, respondent, sent, sent.round)
		subject = wire.name_of(sent.method, params)
			|> (#Some(subject)) { arrays.of(("Mcp-Name", wire.header_value(subject))) }
			 & (#None()) { arrays.of() }
		headers = arrays.concat(arrays.of(
			arrays.of(("MCP-Protocol-Version", wire.revision), ("Mcp-Method", sent.method)),
			subject,
			sent.headers,
		))
		message = peers.call(sent.round, sent.method, #Some(params))
		peers.post(url, message, options.default_value(sent.watch, ignored), headers) <- (client)
	})
}

// most_questions is how many requests of a server are answered at the same time.
most_questions = 64

// over runs 'body' with a connection to the server at the other end of a channel, such as a program whose standard
// input and output are one. 'name' and 'version' are those of this program.
over = [A, N](
	channel    : peers.#Channel,
	name       : String,
	version    : String,
	body       : (#Connection) <- (..N) -> A,
	respondent : #Respondent = nobody,
) -> A {
	refuse_calls = (call : peers.#Call, _ : (String, Json) -> ()) -> Option[Json] {
		options.map(call.id, (id : Json) -> Json { peers.error(id, wire.method_not_found, "Method not found") })
	}
	run_body = bound(body)
	nothing_lasts = (_ : String, _ : Json) -> Bool { #False() }
	peers.converse(wire.dialect(nothing_lasts), refuse_calls, channel, most_questions, (peer : peers.#Peer, read : () -> (), _ : () -> ()) -> A {
		scopes.run(() {
			_ = tasks.start(read)
			run_body(#Connection(respondent = respondent, send = (sent : Sent) -> Json {
				params = (id : Int) -> Option[Json] { #Some(introduced(name, version, respondent, sent, id)) }
				peer.request(sent.method, params, options.default_value(sent.watch, ignored))
				|> (#Some(message)) { message }
				 & (#None()) {
					message = "The connection was closed before the answer to '" <> sent.method <> "' came."
					raise(rpc.#Unreachable(message = message))
				 }
			}))
		})
	})
}

// request sends a request and returns its result. What the server asks for meanwhile, the respondent of the connection
// answers. 'watch' receives the messages about the progress of the request.
request = (
	connection : #Connection,
	method     : String,
	params     : #Map[String, Json] = maps.empty(),
	headers    : Array[(String, String)] = arrays.of(),
	watch      : Option[(peers.#Call) -> ()] = #None(),
) -> Json {
	send = (params : #Map[String, Json], round : Int) -> Json {
		message = connection.send((method = method, params = params, headers = headers, round = round, watch = watch))
		json.get(message, "error") |> (#Some(error)) { raise(refusal(error)) } & (#None()) { () }
		result = json.get(message, "result") |> options.default_value(json.#Null())
		@if(wire.text(result, "resultType") != #Some("input_required"), result, {
			asked = json.get(result, "inputRequests") |> (#Some(object : #Map[String, Json])) { object } & (_) { maps.empty() }
			answers = maps.map(asked, (question : Json) -> Json { answer(connection.respondent, question) })
			state = json.get(result, "requestState")
			answered = maps.insert(params, "inputResponses", answers)
			next = state
				|> (#Some(state)) { maps.insert(answered, "requestState", state) }
				 & (#None()) { maps.remove(answered, "requestState") }
			send(next, round + 1)
		})
	}
	send(params, round = 1)
}

// refusal returns the error of a call. Where the protocol has only a general code, a server of 'std/rpc/mcp' adds the
// error of the procedure.
refusal = (error : Json) -> rpc.#Failed | rpc.RpcError {
	detail = json.get(error, "data") |> options.default_value(json.#Null())
	json.get(detail, "error")
	|> (#Some(procedure_error)) { peers.refusal(procedure_error) }
	 & (#None()) {
		@if(
			json.get(error, "code") == #Some(wire.invalid_params) && options.is_some(json.get(detail, "uri")),
			rpc.#Unexpected(status = 404, message = text_in(error, "message")),
			peers.refusal(error),
		)
	 }
}

answer = (respondent : #Respondent, question : Json) -> Json {
	method = text_in(question, "method")
	@if(
		maps.is_empty(respondent.capabilities),
		raise(rpc.#Unexpected(status = 400, message = "The server asks for '" <> method <> "', which this program cannot do.")),
		respondent.answer(method, json.get(question, "params") |> options.default_value(json.object())),
	)
}

// ---- What a server offers ----

// A #Discovered is what a server says about itself. 'instructions' are for the model.
#Discovered = (
	name         = String,
	version      = String,
	instructions = String,
	versions     = Array[String],
	capabilities = Json,
)

// text_in returns a member of an object that is a text, or an empty text.
text_in = (value : Json, name : String) -> String { options.default_value(wire.text(value, name), "") }

// discover returns what a server says about itself.
discover = (connection : #Connection) -> #Discovered {
	result = request(connection, "server/discover")
	server = options.flat_map(json.get(result, "_meta"), (metadata : Json) -> Option[Json] { json.get(metadata, wire.meta("serverInfo")) })
		|> options.default_value(json.#Null())
	versions = json.get(result, "supportedVersions") |> (#Some(items : Array[Json])) { items } & (_) { arrays.of() }
	#Discovered(
		name         = text_in(server, "name"),
		version      = text_in(server, "version"),
		instructions = text_in(result, "instructions"),
		versions     = arrays.map(versions, schemas.to_text),
		capabilities = json.get(result, "capabilities") |> options.default_value(json.object()),
	)
}

// listed returns the items of all pages of a list.
listed = (connection : #Connection, method : String, member : String) -> Array[Json] {
	coroutines.collect((emit : (Json) -> ()) {
		pages = (cursor : Option[Json]) -> () {
			params = cursor |> (#Some(cursor)) { maps.of(cursor = cursor) } & (#None()) { maps.empty() }
			page = request(connection, method, params)
			json.get(page, member) |> (#Some(items : Array[Json])) { arrays.each(items, emit) } & (_) { () }
			json.get(page, "nextCursor") |> (#Some(next)) { pages(#Some(next)) } & (#None()) { () }
		}
		pages(#None())
	})
}

// A #Tool is a tool of a server. 'input' is the JSON Schema of its arguments, and 'output' that of its data. 'hints'
// has what the server says about its effects, which is no promise, such as '"readOnlyHint"'.
#Tool = (
	name        = String,
	title       = String,
	description = String,
	input       = Json,
	output      = Option[Json],
	hints       = Json,
)

// tools returns the tools that a server offers.
tools = (connection : #Connection) -> Array[#Tool] {
	arrays.map(listed(connection, "tools/list", "tools"), (item : Json) -> #Tool {
		#Tool(
			name        = text_in(item, "name"),
			title       = text_in(item, "title"),
			description = text_in(item, "description"),
			input       = json.get(item, "inputSchema") |> options.default_value(json.object()),
			output      = json.get(item, "outputSchema"),
			hints       = json.get(item, "annotations") |> options.default_value(json.object()),
		)
	})
}

// A #Result is what a tool answered: blocks for a model, and data if it has a schema for that. 'failed' says that the
// tool could not do its work, which the blocks explain. 'about' has what else the server says.
#Result = (contents = Array[mcp.Content], data = Option[Json], failed = Bool, about = Json)

// repeated returns the headers that repeat arguments, as the schema of a tool says.
repeated = (input : Json, arguments : Json) -> Array[(String, String)] {
	arrays.choose(wire.repeated(input, arguments), ((name : String, value : Option[Json])) -> Option[(String, String)] {
		options.map(value, (value : Json) -> (String, String) { (name, wire.header_value(schemas.to_text(value))) })
	})
}

// call calls a tool. 'watch' receives the parameters of each message about its progress: 'progress', and perhaps
// 'total' and 'message'.
call = [N](
	connection : #Connection,
	tool       : #Tool,
	arguments  : Json = json.object(),
	watch      : Option[(Json) <- (..N) -> ()] = #None(),
) -> #Result {
	watch_messages = options.map(watch, (watch : (Json) <- (..N) -> ()) -> { (peers.#Call) -> () } {
		tell = bound(watch)
		(note : peers.#Call) {
			@if(note.method == "notifications/progress", tell(options.default_value(note.params, json.#Null())), ())
		}
	})
	params = json.object(name = tool.name, arguments = arguments)
	send = (input : Json) -> Json {
		request(connection, "tools/call", params, repeated(input, arguments), watch_messages)
	}
	// The server refuses headers that do not fit its schema, which can be another one than that of the tool here.
	result = catch(() { send(tool.input) })
		|> (#Ok(result)) { result }
		 & (#Error(problem)) {
			is_stale = problem |> (failed : rpc.#Failed) { failed.status == wire.header_mismatch } & (_) { #False() }
			wanted = (present : #Tool) -> Bool { present.name == tool.name }
			@if(is_stale, arrays.find(tools(connection), wanted), #None())
			|> (#Some(present)) { send(present.input) }
			 & (#None()) { raise(problem) }
		 }
	blocks = json.get(result, "content") |> (#Some(items : Array[Json])) { items } & (_) { arrays.of() }
	#Result(
		contents = arrays.choose(blocks, contents.read),
		data     = json.get(result, "structuredContent"),
		failed   = json.get(result, "isError") == #Some(#True()),
		about    = json.get(result, "_meta") |> options.default_value(json.object()),
	)
}

// A #Resource is a resource, or, if its address has names in braces, one for each value of these names.
#Resource = (uri = String, name = String, title = String, description = String, media_type = String)

// resources returns the resources that a server offers.
resources = (connection : #Connection) -> Array[#Resource] {
	resources_in(listed(connection, "resources/list", "resources"), "uri")
}

// templates returns the resources that a server offers whose address has names in braces.
templates = (connection : #Connection) -> Array[#Resource] {
	resources_in(listed(connection, "resources/templates/list", "resourceTemplates"), "uriTemplate")
}

resources_in = (items : Array[Json], address : String) -> Array[#Resource] {
	arrays.map(items, (item : Json) -> #Resource {
		#Resource(
			uri         = text_in(item, address),
			name        = text_in(item, "name"),
			title       = text_in(item, "title"),
			description = text_in(item, "description"),
			media_type  = text_in(item, "mimeType"),
		)
	})
}

// read returns what is at an address: files and blobs.
read = (connection : #Connection, uri : String) -> Array[mcp.Content] {
	result = request(connection, "resources/read", json.object(uri = uri))
	json.get(result, "contents") |> (#Some(items : Array[Json])) { arrays.choose(items, contents.read) } & (_) { arrays.of() }
}

// A #Prompt is a prompt of a server.
#Prompt = (name = String, title = String, description = String, arguments = Array[#Argument])

// An #Argument is an argument of a prompt.
#Argument = (name = String, description = String, required = Bool)

// prompts returns the prompts that a server offers.
prompts = (connection : #Connection) -> Array[#Prompt] {
	arrays.map(listed(connection, "prompts/list", "prompts"), (item : Json) -> #Prompt {
		arguments = json.get(item, "arguments") |> (#Some(arguments : Array[Json])) { arguments } & (_) { arrays.of() }
		#Prompt(
			name        = text_in(item, "name"),
			title       = text_in(item, "title"),
			description = text_in(item, "description"),
			arguments = arrays.map(arguments, (argument : Json) -> #Argument {
				#Argument(
					name        = text_in(argument, "name"),
					description = text_in(argument, "description"),
					required    = json.get(argument, "required") == #Some(#True()),
				)
			}),
		)
	})
}

// prompt returns the messages of a prompt for these arguments.
prompt = (connection : #Connection, name : String, arguments : #Map[String, String] = maps.empty()) -> Array[mcp.#Message] {
	texts = maps.map(arguments, (text : String) -> Json { text })
	result = request(connection, "prompts/get", json.object(name = name, arguments = texts))
	messages = json.get(result, "messages") |> (#Some(items : Array[Json])) { items } & (_) { arrays.of() }
	arrays.choose(messages, (item : Json) -> Option[mcp.#Message] {
		role = @if(wire.text(item, "role") == #Some("assistant"), "assistant", "user")
		options.flat_map(json.get(item, "content"), contents.read)
		|> options.map((block : mcp.Content) -> mcp.#Message { mcp.#Message(role = role, content = block) })
	})
}

// complete returns suggestions for an argument of a prompt, or for a name in the address of a resource, that begin with
// 'start'. 'known' has the arguments that have a value already.
complete = (
	connection : #Connection,
	feature    : #Prompt | #Resource,
	argument   : String,
	start      : String,
	known      : #Map[String, String] = maps.empty(),
) -> Array[String] {
	reference = feature
		|> (prompt : #Prompt) { json.object(type = "ref/prompt", name = prompt.name) }
		 & (resource : #Resource) { json.object(type = "ref/resource", uri = resource.uri) }
	texts = maps.map(known, (text : String) -> Json { text })
	result = request(connection, "completion/complete", json.object(
		ref      = reference,
		argument = json.object(name = argument, value = start),
		context  = json.object(arguments = texts),
	))
	options.flat_map(json.get(result, "completion"), (completion : Json) -> Option[Json] { json.get(completion, "values") })
	|> (#Some(values : Array[Json])) { arrays.map(values, schemas.to_text) }
	 & (_) { arrays.of() }
}

// listen calls 'changed' with the address of each of these resources whose content changes, and with '#None' when
// there are other resources than before. It returns when the server ends.
listen = [N](connection : #Connection, uris : Array[String], changed : (Option[String]) <- (..N) -> ()) -> () {
	tell = bound(changed)
	notifications = json.object(("resourcesListChanged", #True()), ("resourceSubscriptions", uris))
	_ = request(connection, "subscriptions/listen", json.object(notifications = notifications), watch = #Some((note : peers.#Call) {
		note.method
		|> ("notifications/resources/updated") {
			tell(#Some(text_in(options.default_value(note.params, json.#Null()), "uri")))
		}
		 & ("notifications/resources/list_changed") { tell(#None()) }
		 & (_) { () }
	}))
	()
}

// ---- Procedures ----

// remote returns what calls the procedures of a server that 'std/rpc/mcp' describes. 'features' has those that are not
// tools, as the server has them.
remote = (connection : #Connection, features : Array[mcp.Feature] = arrays.of()) -> #Remote {
	#Remote(ask = (about : rpc.#About, input : Json, action : (Json) -> ()) {
		is_described = (_ : mcp.#Tool) -> Bool { #False() } & (feature : mcp.#Resource | mcp.#Prompt) -> Bool { feature.about.name == about.name }
		arrays.find(features, is_described)
		|> (#Some(resource : mcp.#Resource)) { action(read_output(connection, resource, input)) }
		 & (#Some(_ : mcp.#Prompt)) { action(prompt_output(connection, about, input)) }
		 & (_) { call_procedure(connection, about, input, action) }
	})
}

// call_procedure calls the tool that a procedure is. Each item of a subscription comes as a message about its progress.
call_procedure = (connection : #Connection, about : rpc.#About, input : Json, action : (Json) -> ()) -> () {
	streams = about.kind == "subscription"
	(kind, many) = mapping.kind_of(about.output)
	arrived = bound((progress : Json) {
		text = text_in(progress, "message")
		action(@if(kind == "text", text, parsed(text)))
	})
	tool = #Tool(
		name        = about.name,
		title       = "",
		description = about.summary,
		input       = mapping.arguments_schema(about),
		output      = #None(),
		hints       = json.object(),
	)
	result = call(connection, tool, mapping.arguments_of(about, input), @if(streams, #Some(arrived), #None()))
	@if(result.failed, raise(failure_of(result)), ())
	@if(streams, (), action(output_of(kind, many, result.contents, result.data)))
}

// failure_of returns the error of a tool, which is data if the server is one of 'std/rpc/mcp'.
failure_of = (result : #Result) -> rpc.#Failed | rpc.RpcError {
	json.get(result.about, wire.error_member)
	|> (#Some(error)) { peers.refusal(error) }
	 & (#None()) { rpc.#Unexpected(status = 500, message = text_of(result.contents)) }
}

text_of = (blocks : Array[mcp.Content]) -> String {
	arrays.choose(blocks, (mcp.#Text(text)) { #Some(text) } & (mcp.#File(text, ..)) { #Some(text) } & (_) { #None() })
	|> strings.join("\n")
}

parsed = (text : String) -> Json {
	catch(() { json.parse(text) })
	|> (#Ok(value)) { value }
	 & (#Error(json.#InvalidJson(..))) { raise(rpc.#Unexpected(status = 200, message = "The answer is not JSON: '" <> text <> "'.")) }
}

// output_of returns the output that the blocks of an answer of this kind stand for.
output_of = (kind : mapping.Kind, many : Bool, blocks : Array[mcp.Content], data : Option[Json]) -> Json {
	encoded = (block : mcp.Content) -> Json { schemas.encode(mcp.content, block) }
	(kind, data)
	|> (("nothing", _)) -> Json { json.object() }
	 & (("text", _)) -> Json { text_of(blocks) }
	 & (("contents", _)) -> Json {
		@if(many, arrays.map(blocks, encoded), arrays.get(blocks, 0) |> options.map(encoded) |> options.default_value(json.#Null()))
	 }
	 & ((_, #Some(value))) -> Json { value }
	 & ((_, #None())) -> Json { parsed(text_of(blocks)) }
}

read_output = (connection : #Connection, resource : mcp.#Resource, input : Json) -> Json {
	about = resource.about
	blocks = read(connection, mapping.address_of(resource.uri, input))
	(kind, many) = mapping.kind_of(about.output)
	@if(kind == "bytes", arrays.get(blocks, 0) |> (#Some(mcp.#Blob(data, ..))) { encoding.to_base64(data) } & (_) { "" }, output_of(kind, many, blocks, #None()))
}

prompt_output = (connection : #Connection, about : rpc.#About, input : Json) -> Json {
	members = input |> (object : #Map[String, Json]) { object } & (_) { maps.empty() }
	present = maps.filter(members, (_ : String, value : Json) -> Bool { value != json.#Null() })
	messages = prompt(connection, about.name, maps.map(present, schemas.to_text))
	(kind, many) = mapping.kind_of(about.output)
	encoded = (message : mcp.#Message) -> Json { schemas.encode(mcp.message, message) }
	@if(
		kind == "text",
		text_of(arrays.map(messages, (message : mcp.#Message) -> mcp.Content { message.content })),
		@if(many, arrays.map(messages, encoded), arrays.get(messages, 0) |> options.map(encoded) |> options.default_value(json.#Null())),
	)
}
