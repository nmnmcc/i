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
	std/concurrency/scopes,
	std/concurrency/tasks,
	(bound, if) = std/core,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Http) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Failed, #Remote, RpcError) = std/rpc,
	(#Call, #Channel, #Peer) = std/rpc/json_rpc/peers,
	(Feature) = std/rpc/mcp,
	(#File, #Message, #Text, Content) = std/rpc/mcp/contents,
	std/rpc/mcp/mapping,
	std/rpc/mcp/wire,
)

(
	#Connection(..),
	connect,
	over,
	#Respondent(..),
	nobody,
	#Discovered(..),
	discover,
	#Tool(..),
	tools,
	#Result(..),
	call,
	#Resource(..),
	resources,
	templates,
	read,
	#Prompt(..),
	#Argument(..),
	prompts,
	prompt,
	complete,
	listen,
	request,
	remote,
)

// ---- Connections ----

// What answers the questions of a server, such as by showing a form to a person: what it can do, as the protocol writes
// capabilities, and a function from the method and the parameters of a question to the answer.
#Respondent = (capabilities = #Map[String, Json], answer = (String, Json) -> Json)

// A program that answers no questions. A server should not ask it any.
nobody = #Respondent(capabilities = maps.empty(), answer = (_ : String, _ : Json) -> Json { #Null() })

// What sends requests to a server. 'send' takes the method, the parameters, the headers that HTTP needs in addition, the
// number of times that the request has been sent before, and what wants to know the progress. It returns the message that
// answers the request.
#Connection = (
	respondent = #Respondent,
	send       = (Sent) <- (#Fail[#Failed | RpcError]) -> Json,
)

Sent = (
	method  = String,
	params  = #Map[String, Json],
	headers = Array[(String, String)],
	round   = Int,
	watch   = Option[(#Call) -> ()],
)

// The parameters with what each request says about the program that sends it.
introduced = (
	name       : String,
	version    : String,
	respondent : #Respondent,
	sent       : Sent,
	id         : Int,
) -> #Map[String, Json] {
	said = json.object(
		(wire.meta("protocolVersion"), wire.revision),
		(wire.meta("clientInfo"), json.object(name = name, version = version)),
		(wire.meta("clientCapabilities"), respondent.capabilities),
	)
	maps.insert(sent.params, "_meta", @if(options.is_some(sent.watch), maps.insert(said, "progressToken", id), said))
}

ignored = (_ : #Call) { () }

// A server at an address of HTTP. 'name' and 'version' are those of this program.
connect = (
	url        : String,
	name       : String,
	version    : String,
	respondent : #Respondent = nobody,
) <- (network : #Http) -> #Connection {
	#Connection(respondent = respondent, send = (sent : Sent) -> Json {
		params = introduced(name, version, respondent, sent, sent.round)
		subject = wire.name_of(sent.method, params)
			|> (#Some(found)) { arrays.of(("Mcp-Name", wire.header_value(found))) }
			 & (#None()) { arrays.of() }
		headers = arrays.concat(arrays.of(
			arrays.of(("MCP-Protocol-Version", wire.revision), ("Mcp-Method", sent.method)),
			subject,
			sent.headers,
		))
		message = peers.call(sent.round, sent.method, #Some(params))
		peers.post(url, message, options.default_value(sent.watch, ignored), headers) <- (network)
	})
}

// Runs 'body' with the server at the other end of a channel, such as a program whose standard input and output are one.
over = [A, N](
	channel    : #Channel,
	name       : String,
	version    : String,
	body       : (#Connection) <- (..N) -> A,
	respondent : #Respondent = nobody,
) -> A {
	unknown = (call : #Call, _ : (String, Json) -> ()) -> Option[Json] {
		options.map(call.id, (id : Json) -> Json { peers.error(id, -32601, "Method not found") })
	}
	talk = bound(body)
	nothing_lasts = (_ : String, _ : Json) -> Bool { #False() }
	peers.converse(wire.dialect(nothing_lasts), unknown, channel, 64, (peer : #Peer, read : () -> (), _ : () -> ()) -> A {
		scopes.run(() {
			_ = tasks.start(read)
			talk(#Connection(respondent = respondent, send = (sent : Sent) -> Json {
				params = (id : Int) -> Option[Json] { #Some(introduced(name, version, respondent, sent, id)) }
				peer.request(sent.method, params, options.default_value(sent.watch, ignored))
				|> (#Some(message)) { message }
				 & (#None()) { raise(rpc.#Unreachable(message = "The connection was closed before the answer to '" <> sent.method <> "' came.")) }
			}))
		})
	})
}

// Sends a request and returns its result. What the server asks for meanwhile, the respondent of the connection answers.
request = (
	connection : #Connection,
	method     : String,
	params     : #Map[String, Json] = maps.empty(),
	headers    : Array[(String, String)] = arrays.of(),
	watch      : Option[(#Call) -> ()] = #None(),
) -> Json {
	send = (params : #Map[String, Json], round : Int) -> Json {
		message = connection.send((method = method, params = params, headers = headers, round = round, watch = watch))
		json.get(message, "error") |> (#Some(error)) { raise(refusal(error)) } & (#None()) { () }
		result = json.get(message, "result") |> options.default_value(#Null())
		@if(wire.text(result, "resultType") != #Some("input_required"), result, {
			asked = json.get(result, "inputRequests") |> (#Some(found : #Map[String, Json])) { found } & (_) { maps.empty() }
			answers = maps.map(asked, (question : Json) -> Json { answer(connection.respondent, question) })
			state = json.get(result, "requestState")
			told = maps.insert(params, "inputResponses", answers)
			send(state |> (#Some(state)) { maps.insert(told, "requestState", state) } & (#None()) { maps.remove(told, "requestState") }, round + 1)
		})
	}
	send(params, 1)
}

// The error of a call. Where the protocol has only a general code, a server of 'std/rpc/mcp' adds the error of the
// procedure.
refusal = (error : Json) -> #Failed | RpcError {
	detail = json.get(error, "data") |> options.default_value(#Null())
	json.get(detail, "error")
	|> (#Some(own)) { peers.refusal(own) }
	 & (#None()) {
		@if(
			json.get(error, "code") == #Some(-32602) && options.is_some(json.get(detail, "uri")),
			rpc.#Unexpected(status = 404, message = said(error, "message")),
			peers.refusal(error),
		)
	 }
}

answer = (respondent : #Respondent, question : Json) -> Json {
	method = wire.text(question, "method") |> options.default_value("")
	@if(
		maps.is_empty(respondent.capabilities),
		raise(rpc.#Unexpected(status = 400, message = "The server asks for '" <> method <> "', which this program cannot do.")),
		respondent.answer(method, json.get(question, "params") |> options.default_value(json.object())),
	)
}

// ---- What a server offers ----

// What a server says about itself. 'instructions' are for the model.
#Discovered = (
	name         = String,
	version      = String,
	instructions = String,
	versions     = Array[String],
	capabilities = Json,
)

said = (value : Json, name : String) -> String { options.default_value(wire.text(value, name), "") }

discover = (connection : #Connection) -> #Discovered {
	found = request(connection, "server/discover")
	server = options.flat_map(json.get(found, "_meta"), (meta : Json) -> Option[Json] { json.get(meta, wire.meta("serverInfo")) })
		|> options.default_value(#Null())
	versions = json.get(found, "supportedVersions") |> (#Some(versions : Array[Json])) { versions } & (_) { arrays.of() }
	#Discovered(
		name         = said(server, "name"),
		version      = said(server, "version"),
		instructions = said(found, "instructions"),
		versions     = arrays.map(versions, schemas.to_text),
		capabilities = json.get(found, "capabilities") |> options.default_value(json.object()),
	)
}

// All pages of a list.
listed = (connection : #Connection, method : String, member : String) -> Array[Json] {
	after = (cursor : Option[Json], before : Array[Json]) -> Array[Json] {
		params = cursor |> (#Some(cursor)) { maps.from_array(arrays.of[(String, Json)](("cursor", cursor))) } & (#None()) { maps.empty() }
		page = request(connection, method, params)
		found = json.get(page, member) |> (#Some(found : Array[Json])) { arrays.append(before, found) } & (_) { before }
		json.get(page, "nextCursor") |> (#Some(next)) { after(#Some(next), found) } & (#None()) { found }
	}
	after(#None(), arrays.of())
}

// A tool. 'input' is the JSON Schema of its arguments, and 'output' that of its data. 'hints' has what the server says
// about its effects, which is no promise, such as '"readOnlyHint"'.
#Tool = (
	name        = String,
	title       = String,
	description = String,
	input       = Json,
	output      = Option[Json],
	hints       = Json,
)

tools = (connection : #Connection) -> Array[#Tool] {
	arrays.map(listed(connection, "tools/list", "tools"), (found : Json) -> #Tool {
		#Tool(
			name        = said(found, "name"),
			title       = said(found, "title"),
			description = said(found, "description"),
			input       = json.get(found, "inputSchema") |> options.default_value(json.object()),
			output      = json.get(found, "outputSchema"),
			hints       = json.get(found, "annotations") |> options.default_value(json.object()),
		)
	})
}

// What a tool answered: contents for a model, and data if it has a schema for that. 'failed' is whether the tool could
// not do its work, which the contents explain. 'about' has what else the server says.
#Result = (contents = Array[Content], data = Option[Json], failed = Bool, about = Json)

// The headers that repeat arguments, as the schema of a tool says.
repeated = (input : Json, arguments : Json) -> Array[(String, String)] {
	arrays.choose(wire.repeated(input, arguments), ((name : String, value : Option[Json])) -> Option[(String, String)] {
		options.map(value, (value : Json) -> (String, String) { (name, wire.header_value(schemas.to_text(value))) })
	})
}

// Calls a tool. 'watch' receives the parameters of each message about its progress: 'progress', and perhaps 'total' and
// 'message'.
call = [N](
	connection : #Connection,
	tool       : #Tool,
	arguments  : Json = json.object(),
	watch      : Option[(Json) <- (..N) -> ()] = #None(),
) -> #Result {
	heard = options.map(watch, (watch : (Json) <- (..N) -> ()) -> { (#Call) -> () } {
		tell = bound(watch)
		(note : #Call) {
			@if(note.method == "notifications/progress", tell(options.default_value(note.params, #Null())), ())
		}
	})
	params = json.object(name = tool.name, arguments = arguments)
	send = (input : Json) -> Json { request(connection, "tools/call", params, repeated(input, arguments), heard) }
	// The server refuses headers that do not fit its schema, which can be another one than that of the tool here.
	found = catch(() { send(tool.input) })
		|> (#Ok(found)) { found }
		 & (#Error(problem)) {
			refused = problem |> (failed : #Failed) { failed.status == wire.header_mismatch } & (_) { #False() }
			same = (now : #Tool) -> Bool { now.name == tool.name }
			@if(refused, arrays.find(tools(connection), same), #None())
			|> (#Some(now)) { send(now.input) }
			 & (#None()) { raise(problem) }
		 }
	blocks = json.get(found, "content") |> (#Some(blocks : Array[Json])) { blocks } & (_) { arrays.of() }
	#Result(
		contents = arrays.choose(blocks, contents.read),
		data     = json.get(found, "structuredContent"),
		failed   = json.get(found, "isError") == #Some(#True()),
		about    = json.get(found, "_meta") |> options.default_value(json.object()),
	)
}

// A resource, or, if its address has names in braces, one for each value of these names.
#Resource = (uri = String, name = String, title = String, description = String, media_type = String)

resources = (connection : #Connection) -> Array[#Resource] {
	resources_in(listed(connection, "resources/list", "resources"), "uri")
}

templates = (connection : #Connection) -> Array[#Resource] {
	resources_in(listed(connection, "resources/templates/list", "resourceTemplates"), "uriTemplate")
}

resources_in = (found : Array[Json], address : String) -> Array[#Resource] {
	arrays.map(found, (one : Json) -> #Resource {
		#Resource(
			uri         = said(one, address),
			name        = said(one, "name"),
			title       = said(one, "title"),
			description = said(one, "description"),
			media_type  = said(one, "mimeType"),
		)
	})
}

// What is at an address: files and blobs.
read = (connection : #Connection, uri : String) -> Array[Content] {
	found = request(connection, "resources/read", json.object(uri = uri))
	json.get(found, "contents") |> (#Some(items : Array[Json])) { arrays.choose(items, contents.read) } & (_) { arrays.of() }
}

#Prompt = (name = String, title = String, description = String, arguments = Array[#Argument])

#Argument = (name = String, description = String, required = Bool)

prompts = (connection : #Connection) -> Array[#Prompt] {
	arrays.map(listed(connection, "prompts/list", "prompts"), (found : Json) -> #Prompt {
		arguments = json.get(found, "arguments") |> (#Some(items : Array[Json])) { items } & (_) { arrays.of() }
		#Prompt(
			name        = said(found, "name"),
			title       = said(found, "title"),
			description = said(found, "description"),
			arguments = arrays.map(arguments, (one : Json) -> #Argument {
				#Argument(
					name        = said(one, "name"),
					description = said(one, "description"),
					required    = json.get(one, "required") == #Some(#True()),
				)
			}),
		)
	})
}

// The messages of a prompt for these arguments.
prompt = (connection : #Connection, name : String, arguments : #Map[String, String] = maps.empty()) -> Array[#Message] {
	given = maps.map(arguments, (text : String) -> Json { text })
	found = request(connection, "prompts/get", json.object(name = name, arguments = given))
	messages = json.get(found, "messages") |> (#Some(items : Array[Json])) { items } & (_) { arrays.of() }
	arrays.choose(messages, (one : Json) -> Option[#Message] {
		role = @if(wire.text(one, "role") == #Some("assistant"), "assistant", "user")
		options.flat_map(json.get(one, "content"), contents.read)
		|> options.map((content : Content) -> #Message { #Message(role = role, content = content) })
	})
}

// Suggestions for an argument of a prompt, or for a name in the address of a resource, that begins with a text. 'known'
// has the arguments that have a value already.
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
	given = maps.map(known, (text : String) -> Json { text })
	found = request(connection, "completion/complete", json.object(
		ref      = reference,
		argument = json.object(name = argument, value = start),
		context  = json.object(arguments = given),
	))
	options.flat_map(json.get(found, "completion"), (completion : Json) -> Option[Json] { json.get(completion, "values") })
	|> (#Some(values : Array[Json])) { arrays.map(values, schemas.to_text) }
	 & (_) { arrays.of() }
}

// Calls 'changed' with the address of each of these resources whose content changes, and with an empty text when there
// are other resources than before. It returns when the server ends.
listen = [N](connection : #Connection, uris : Array[String], changed : (String) <- (..N) -> ()) -> () {
	tell = bound(changed)
	wanted = json.object(("resourcesListChanged", #True()), ("resourceSubscriptions", uris))
	_ = request(connection, "subscriptions/listen", json.object(notifications = wanted), watch = #Some((note : #Call) {
		note.method
		|> ("notifications/resources/updated") { tell(said(options.default_value(note.params, #Null()), "uri")) }
		 & ("notifications/resources/list_changed") { tell("") }
		 & (_) { () }
	}))
	()
}

// ---- Procedures ----

// What calls the procedures of a server that 'std/rpc/mcp' describes. 'features' has those that are not tools, as the server
// has them.
remote = (connection : #Connection, features : Array[Feature] = arrays.of()) -> #Remote {
	#Remote(ask = (about : #About, input : Json, action : (Json) -> ()) {
		others = arrays.filter(features, (_ : mcp.#Tool) -> Bool { #False() } & (feature : mcp.#Resource | mcp.#Prompt) -> Bool { feature.about.name == about.name })
		arrays.get(others, 0)
		|> (#Some(resource : mcp.#Resource)) { action(read_output(connection, resource, input)) }
		 & (#Some(_ : mcp.#Prompt)) { action(prompt_output(connection, about, input)) }
		 & (_) { use(connection, about, input, action) }
	})
}

// Calls a tool. Each item of a subscription comes as a message about its progress.
use = (connection : #Connection, about : #About, input : Json, action : (Json) -> ()) -> () {
	streams = about.kind == "subscription"
	(kind, many) = mapping.kind_of(about.output)
	arrived = bound((progress : Json) {
		text = said(progress, "message")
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
	found = call(connection, tool, mapping.arguments_of(about, input), @if(streams, #Some(arrived), #None()))
	@if(found.failed, raise(failure_of(found)), ())
	@if(streams, (), action(output_of(kind, many, found.contents, found.data)))
}

// The error of a tool, which is data if the server is one of 'std/rpc/mcp'.
failure_of = (found : #Result) -> #Failed | RpcError {
	json.get(found.about, wire.error_member)
	|> (#Some(error)) { peers.refusal(error) }
	 & (#None()) { rpc.#Unexpected(status = 500, message = text_of(found.contents)) }
}

text_of = (contents : Array[Content]) -> String {
	arrays.choose(contents, (#Text(text)) { #Some(text) } & (#File(text, ..)) { #Some(text) } & (_) { #None() })
	|> strings.join("\n")
}

parsed = (text : String) -> Json {
	catch(() { json.parse(text) })
	|> (#Ok(found)) { found }
	 & (#Error(_)) { raise(rpc.#Unexpected(status = 200, message = "The answer is not JSON: " <> text)) }
}

// The output that contents of a kind stand for.
output_of = (kind : mapping.Kind, many : Bool, contents : Array[Content], found : Option[Json]) -> Json {
	encoded = (content : Content) -> Json { schemas.encode(mcp.content, content) }
	(kind, found)
	|> (("nothing", _)) -> Json { json.object() }
	 & (("text", _)) -> Json { text_of(contents) }
	 & (("contents", _)) -> Json {
		@if(many, arrays.map(contents, encoded), arrays.get(contents, 0) |> options.map(encoded) |> options.default_value(#Null()))
	 }
	 & ((_, #Some(value))) -> Json { value }
	 & ((_, #None())) -> Json { parsed(text_of(contents)) }
}

read_output = (connection : #Connection, resource : mcp.#Resource, input : Json) -> Json {
	about = resource.about
	found = read(connection, mapping.address_of(resource.uri, input))
	(kind, many) = mapping.kind_of(about.output)
	@if(kind == "bytes", arrays.get(found, 0) |> (#Some(mcp.#Blob(data, ..))) { encoding.to_base64(data) } & (_) { "" }, output_of(kind, many, found, #None()))
}

prompt_output = (connection : #Connection, about : #About, input : Json) -> Json {
	members = input |> (found : #Map[String, Json]) { found } & (_) { maps.empty() }
	given = maps.filter(members, (_ : String, value : Json) -> Bool { value != #Null() })
	found = prompt(connection, about.name, maps.map(given, schemas.to_text))
	(kind, many) = mapping.kind_of(about.output)
	encoded = (message : #Message) -> Json { schemas.encode(mcp.message, message) }
	@if(
		kind == "text",
		text_of(arrays.map(found, (message : #Message) -> Content { message.content })),
		@if(many, arrays.map(found, encoded), arrays.get(found, 0) |> options.map(encoded) |> options.default_value(#Null())),
	)
}
