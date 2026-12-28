// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The Model Context Protocol, with which a program that has a language model calls the procedures of another one. It
// carries the procedures that 'rpc' describes, so a program that has them for HTTP has them for a model as well:
//
//     assistant = mcp.server("library", "1.0.0", handlers)
//     server.serve(mcp.handler(assistant), ...)       // over HTTP
//     mcp.stdio(assistant)                            // over standard input and output
//
// A procedure is a tool, which the model can call, unless a feature says that it is something else:
//
//     features = arrays.of(
//         mcp.resource("books://{id}", find_book),     // what a program can read, at an address
//         mcp.prompt(review_book),                     // how a conversation begins, which a person chooses
//     )
//
// A tool answers with a text if the output of the procedure is one, with images and other contents if it is
// 'mcp.content' or an array of them, and otherwise with data and its schema. A handler that uses '#Client' can ask the
// person at the other end, and tell how far it is.
//
// This is the revision 2026-07-28, in which each request is complete in itself, so that any copy of a server can answer
// it. Clients of the revisions from 2025, which begin with 'initialize', can use tools, resources, and prompts as well.
// 'std/rpc/mcp/client' is the other side.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/queues,
	std/concurrency/scopes,
	std/concurrency/states,
	(#Topic) = std/concurrency/topics,
	(if, not, to_float) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/hashes,
	(#Null, Json) = std/data/json,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Caller, #Failed, #Handler, #Procedure) = std/rpc,
	(#Call, #Channel, #Peer) = std/rpc/json_rpc/peers,
	(#Audio, #Blob, #File, #Image, #Link, #Message, #Text, Content, content, message) = std/rpc/mcp/contents,
	std/rpc/mcp/mapping,
	std/rpc/mcp/wire,
	(#Clock) = std/system/clock,
	(#Console) = std/system/console,
	(#Random) = std/system/random,
	(#Duration) = std/system/time,
)

(
	#Server(..),
	server,
	Feature,
	#Tool(..),
	tool,
	#Resource(..),
	resource,
	#Prompt(..),
	prompt,
	#Completion(..),
	completion,
	Change,
	#ResourceUpdated(..),
	#ResourcesChanged(..),
	handler,
	serve,
	stdio,
	#Client(..),
	no_client,
	progress,
	#Question(..),
	question,
	form,
	visit,
	Answer,
	#Accepted(..),
	#Declined(..),
	#Cancelled(..),
	can_ask,
	ask,
	ask_all,
	#Text(..),
	#Image(..),
	#Audio(..),
	#Link(..),
	#File(..),
	#Blob(..),
	Content,
	content,
	#Message(..),
	message,
)

// ---- What a server offers ----

// A procedure that the model can call. The hints say what a program can let it do without asking a person: whether a call
// changes anything ('reads_only'), whether that can lose something ('destructive'), whether calling twice is as good as
// calling once ('idempotent'), and whether it reaches beyond what the server has, such as the web ('open_world').
#Tool = (
	about       = #About,
	title       = String,
	reads_only  = Bool,
	destructive = Bool,
	idempotent  = Bool,
	open_world  = Bool,
)

// A query whose output is the content at an address. An address with names in braces is one for each value of the members
// with these names: "books://{id}". A value in it is percent-encoded; that of "{+path}" can have slashes. 'fresh_for' is
// how long a client can keep what it has read.
#Resource = (
	about      = #About,
	uri        = String,
	title      = String,
	media_type = String,
	fresh_for  = #Duration,
)

// A query whose output is the beginning of a conversation: a text, or messages.
#Prompt = (about = #About, title = String)

Feature = #Tool | #Resource | #Prompt

// The tool that a procedure is. Without a title, a program shows its name.
tool = [I, O, E, K](
	procedure   : #Procedure[I, O, E, K],
	title       : String = "",
	destructive : Bool = procedure.about.kind == "mutation",
	idempotent  : Bool = procedure.about.kind == "query",
	open_world  : Bool = #True(),
) -> #Tool {
	#Tool(
		..usual_tool(procedure.about),
		title       = title,
		destructive = destructive,
		idempotent  = idempotent,
		open_world  = open_world,
	)
}

usual_tool = (about : #About) -> #Tool {
	#Tool(
		about       = about,
		title       = "",
		reads_only  = about.kind != "mutation",
		destructive = about.kind == "mutation",
		idempotent  = about.kind == "query",
		open_world  = #True(),
	)
}

// The resource that a query is. Unless you name a media type, that of a text is "text/plain", that of bytes is
// "application/octet-stream", and that of other data is "application/json".
resource = [I, O, E](
	uri        : String,
	procedure  : #Procedure[I, O, E, "query"],
	title      : String = "",
	media_type : String = "",
	fresh_for  : #Duration = time.milliseconds(0),
) -> #Resource {
	#Resource(about = procedure.about, uri = uri, title = title, media_type = media_type, fresh_for = fresh_for)
}

// The prompt that a query is. Its arguments are the members of the input, which a person writes as texts.
prompt = [I, O, E](procedure : #Procedure[I, O, E, "query"], title : String = "") -> #Prompt {
	#Prompt(about = procedure.about, title = title)
}

// What helps a person to write the member of an input of a prompt, or of the address of a resource. 'suggest' receives
// what has been written so far, and the members that are known already.
#Completion = [N](
	procedure = String,
	member    = String,
	suggest   = (String, #Map[String, String]) <- (..N) -> Array[String],
)

completion = [I, O, E, N](
	procedure : #Procedure[I, O, E, "query"],
	member    : String,
	suggest   : (String, #Map[String, String]) <- (..N) -> Array[String],
) -> #Completion[(..N)] {
	#Completion(procedure = procedure.about.name, member = member, suggest = suggest)
}

// What clients that listen want to know: that a resource has another content, or that there are other resources.
#ResourceUpdated = (uri = String)

#ResourcesChanged = ()

Change = #ResourceUpdated | #ResourcesChanged

// All that a server says about itself, with what answers. See 'server'.
#Server = [N](
	name         = String,
	version      = String,
	instructions = String,
	handlers     = Array[#Handler[(..N)]],
	features     = Array[Feature],
	completions  = Array[#Completion[(..N)]],
	changes      = Option[#Topic[Change]],
	fresh_for    = #Duration,
	secret       = String,
)

// A server of these procedures. 'instructions' tell the model what they are good for together. A program that publishes
// to 'changes' tells the clients that listen. 'fresh_for' is how long a client can keep the lists of what the server
// offers.
//
// Between the questions of a handler, the client keeps the answers that it has given, signed with 'secret'. Without one,
// a program chooses its own when it starts, so give the same to all copies of a server that answer the same clients.
server = [N](
	name         : String,
	version      : String,
	handlers     : Array[#Handler[(..N)]],
	features     : Array[Feature] = arrays.of(),
	completions  : Array[#Completion[(..N)]] = arrays.of(),
	instructions : String = "",
	changes      : Option[#Topic[Change]] = #None(),
	fresh_for    : #Duration = time.milliseconds(0),
	secret       : String = "",
) -> #Server[(..N)] {
	#Server(
		name         = name,
		version      = version,
		instructions = instructions,
		handlers     = handlers,
		features     = features,
		completions  = completions,
		changes      = changes,
		fresh_for    = fresh_for,
		secret       = secret,
	)
}

// ---- The program at the other end ----

// What a handler can use of the program that calls it. 'mcp.handler', 'mcp.serve', and 'mcp.stdio' provide it. Where the
// same handlers answer another protocol, 'no_client' takes its place.
#Client = (
	// What the program can be asked for.
	capabilities = #Map[String, Json],
	// The answers to questions, all of which the program gets at the same time.
	answers = (Array[Asked]) -> Array[Json],
	// Tells how far the work is. See 'progress'.
	report = (#Map[String, Json]) -> (),
)

// A question as the protocol sends it. 'needs' is the capability of the program that can answer it, with the member that
// it has to have, or an empty text. 'accepts' is whether an answer is one to this question.
Asked = (key = String, method = String, params = Json, needs = (String, String), accepts = (Json) -> Bool)

// A question whose answer is an 'A'. The key tells it from the other questions of the same handler.
#Question = [A](asked = Asked, read = (Json) -> Option[A])

// A program that can answer nothing.
no_client = #Client(
	capabilities = maps.empty(),
	answers      = (_ : Array[Asked]) -> Array[Json] { panic("mcp: nobody can be asked. See 'mcp.can_ask'.") },
	report       = (_ : #Map[String, Json]) { () },
)

// Tells the program how far the work is, if it wants to know. 'done' has to grow from call to call. If the total is not
// known, leave it out.
progress = (done : Float, total : Float = 0.0, message : String = "") <- (client : #Client) -> () {
	counted = json.object(progress = done)
	bounded = @if(total > 0.0, maps.insert(counted, "total", total), counted)
	client.report(@if(message == "", bounded, maps.insert(bounded, "message", message)))
}

// What a person did with a form: filled it in, said no, or closed it.
#Accepted = [A](A)

#Declined = ()

#Cancelled = ()

Answer = [A] #Accepted[A] | #Declined | #Cancelled

// A question to a person, whose answer is a record of texts, numbers, and choices.
form = [A](key : String, message : String, schema : schemas.#Schema[A]) -> #Question[Answer[A]] {
	answered(
		key,
		json.object(("mode", "form"), ("message", message), ("requestedSchema", form_schema(key, schema.shape))),
		"form",
		(answer : Json) -> Option[A] {
			schemas.validate(schema, json.get(answer, "content") |> options.default_value(json.object()))
			|> (#Ok(value)) { #Some(value) }
			 & (#Error(_)) { #None() }
		},
	)
}

// Asks a person to open an address, such as to sign in or to pay, which no model should see. The answer says whether they
// did, and not whether they have finished.
visit = (key : String, message : String, url : String) -> #Question[Answer[()]] {
	answered(
		key,
		json.object(mode = "url", message = message, url = url),
		"url",
		(_ : Json) -> Option[()] { #Some(()) },
	)
}

answered = [A](key : String, params : Json, mode : String, accepted : (Json) -> Option[A]) -> #Question[Answer[A]] {
	question(key, "elicitation/create", params, ("elicitation", mode), (answer : Json) -> Option[Answer[A]] {
		json.get(answer, "action")
		|> (#Some("accept")) { options.map(accepted(answer), (value : A) -> Answer[A] { #Accepted(value) }) }
		 & (#Some("decline")) { #Some(#Declined()) }
		 & (#Some("cancel")) { #Some(#Cancelled()) }
		 & (_) { #None() }
	})
}

// Any other question that the protocol has. 'needs' is the capability for it. 'read' is '#None' for what is no answer,
// after which the question is asked again. The protocol has two more, 'sampling/createMessage' and 'roots/list', and
// advises against both.
question = [A](
	key    : String,
	method : String,
	params : Json,
	needs  : (String, String),
	read   : (Json) -> Option[A],
) -> #Question[A] {
	#Question(
		asked = (
			key     = key,
			method  = method,
			params  = params,
			needs   = needs,
			accepts = (answer : Json) -> Bool { options.is_some(read(answer)) },
		),
		read = read,
	)
}

// Whether the program can be asked this.
can_ask = [A](question : #Question[A]) <- (client : #Client) -> Bool { is_able(client.capabilities, question.asked.needs) }

// The answer to a question. The protocol ends the request to ask, and the program repeats it with the answer. So the
// handler runs from its beginning again: ask before you change anything.
ask = [A](question : #Question[A]) <- (client : #Client) -> A {
	read_answer(question, arrays.at(client.answers(arrays.of(question.asked)), 0))
}

// The answers to several questions, which the program asks at the same time. 'ask' for one of them returns its answer
// without asking again, which helps if they are of different types.
ask_all = [A](questions : Array[#Question[A]]) <- (client : #Client) -> Array[A] {
	found = client.answers(arrays.map(questions, (question : #Question[A]) -> Asked { question.asked }))
	arrays.map(arrays.zip(questions, found), ((question : #Question[A], answer : Json)) -> A { read_answer(question, answer) })
}

read_answer = [A](question : #Question[A], answer : Json) -> A {
	question.read(answer)
	|> (#Some(value)) { value }
	 & (#None()) { panic("mcp: '" <> question.asked.key <> "' has an answer that it does not accept.") }
}

// Whether a program with these capabilities has one. An empty 'elicitation' is one with forms only.
is_able = (capabilities : #Map[String, Json], needs : (String, String)) -> Bool {
	maps.get(capabilities, needs.0)
	|> (#None()) { #False() }
	 & (#Some(found)) {
		needs.1
		|> ("") { #True() }
		 & ("form") { options.is_some(json.get(found, "form")) || found == json.object() }
		 & (member) { options.is_some(json.get(found, member)) }
	 }
}

// The schema of a form, which is simpler than that of other data: a program has to be able to show it.
form_schema = (key : String, shape : schemas.Shape) -> Json {
	members = schemas.members(shape)
		|> (#Some(found)) { found }
		 & (#None()) { panic("mcp: the form '" <> key <> "' has to be a record.") }
	written = arrays.map(members, ((name : String, shape : schemas.Shape)) -> (String, Json) {
		(name, field_schema("'" <> name <> "' of the form '" <> key <> "'", shape))
	})
	required = arrays.filter(members, (member : (String, schemas.Shape)) -> Bool { not(schemas.omissible(member.1)) })
	json.object(
		type       = "object",
		properties = maps.from_array(written),
		required   = arrays.map(required, (member : (String, schemas.Shape)) -> Json { member.0 }),
	)
}

field_schema = (place : String, shape : schemas.Shape) -> Json {
	wrong = () { panic("mcp: " <> place <> " has to be a text, a number, a boolean, a choice, or an array of choices.") }
	shape
	|> (schemas.#Named(_, _, inner)) { field_schema(place, inner) }
	 // A member that can be absent is one that is not required.
	 & (schemas.#Nullable(inner)) { field_schema(place, inner) }
	 & (schemas.#Noted(inner, note)) {
		field_schema(place, inner)
		|> (members : #Map[String, Json]) { maps.union(members, notes_of(note)) }
		 & (_) { wrong() }
	 }
	 & (schemas.#Choice(values)) {
		@if(
			arrays.all(values, (_ : String) -> Bool { #True() } & (_) -> Bool { #False() }),
			json.object(type = "string", enum = values),
			wrong(),
		)
	 }
	 & (schemas.#Sequence(element)) {
		schemas.plain(element)
		|> (schemas.#Choice(_)) { json.object(type = "array", items = field_schema(place, element)) }
		 & (_) { wrong() }
	 }
	 & (_ : schemas.#Text | schemas.#Integer | schemas.#Number | schemas.#Boolean) { mapping.schema_of(shape) }
	 & (_) { wrong() }
}

notes_of = (note : schemas.Note) -> #Map[String, Json] {
	mapping.schema_of(schemas.#Noted(schemas.#Anything(), note)) |> (found : #Map[String, Json]) { found } & (_) { maps.empty() }
}

// ---- What the lists say ----

named = (name : String, title : String, about : #About) -> #Map[String, Json] {
	base = json.object(name = name)
	titled = @if(title == "", base, maps.insert(base, "title", title))
	@if(about.summary == "", titled, maps.insert(titled, "description", about.summary))
}

tool_entry = (tool : #Tool, input : Json) -> #Map[String, Json] {
	about = tool.about
	output = @if(about.kind == "subscription", schemas.#Sequence(about.output), about.output)
	entry = named(about.name, tool.title, about)
		|> maps.insert("inputSchema", input)
		|> maps.insert("annotations", json.object(
			("readOnlyHint", tool.reads_only),
			("destructiveHint", tool.destructive),
			("idempotentHint", tool.idempotent),
			("openWorldHint", tool.open_world),
		))
	@if(mapping.is_data(about), maps.insert(entry, "outputSchema", mapping.schema_of(mapping.unnamed(output))), entry)
}

resource_entry = (resource : #Resource) -> #Map[String, Json] {
	entry = named(resource.about.name, resource.title, resource.about)
		|> maps.insert("mimeType", media_type_of(resource))
	maps.insert(entry, @if(arrays.is_empty(mapping.names_in(resource.uri)), "uri", "uriTemplate"), resource.uri)
}

media_type_of = (resource : #Resource) -> String {
	usual = mapping.kind_of(resource.about.output).0
		|> ("text") { "text/plain" }
		 & (_ : "bytes" | "contents") { "application/octet-stream" }
		 & (_) { "application/json" }
	@if(resource.media_type == "", usual, resource.media_type)
}

prompt_entry = (prompt : #Prompt) -> #Map[String, Json] {
	members = schemas.members(prompt.about.input) |> options.default_value(arrays.of())
	entry = named(prompt.about.name, prompt.title, prompt.about)
	arguments = arrays.map(members, ((name : String, shape : schemas.Shape)) -> Json {
		base = json.object(name = name, required = not(schemas.omissible(shape)))
		json.get(mapping.schema_of(shape), "description")
		|> (#Some(description)) { maps.insert(base, "description", description) }
		 & (#None()) { base }
	})
	@if(arrays.is_empty(members), entry, maps.insert(entry, "arguments", arguments))
}

// An input whose members were written as texts.
input_from = (shape : schemas.Shape, texts : #Map[String, String]) -> Json {
	shapes = schemas.members(shape) |> options.default_value(arrays.of())
	maps.from_array(arrays.map(maps.to_array(texts), ((name : String, text : String)) -> (String, Json) {
		found = arrays.find(shapes, (member : (String, schemas.Shape)) -> Bool { member.0 == name })
		(name, found |> (#Some(member)) { schemas.from_text(member.1, text) } & (#None()) { text })
	}))
}

// ---- What a server has prepared ----

// A feature with what answers it.
Offered = [N, F](feature = F, entry = #Map[String, Json], handler = #Handler[(..N)])

Offer = [N](
	server    = #Server[(..N)],
	tools     = Array[Offered[(..N), #Tool]],
	resources = Array[Offered[(..N), #Resource]],
	templates = Array[Offered[(..N), #Resource]],
	prompts   = Array[Offered[(..N), #Prompt]],
	secret    = Bytes | String,
)

// Joins the features with their handlers. A description that cannot be right stops the program.
prepared = [N](server : #Server[(..N)]) <- (_ : #Random) -> Offer[(..N)] {
	known = rpc.by_name(server.handlers)
	wrong = (message : String) { panic("mcp: " <> message) }
	handler_of = (about : #About) -> #Handler[(..N)] {
		maps.get(known, about.name)
		|> (#Some(handler)) { handler }
		 & (#None()) { wrong("nothing handles '" <> about.name <> "'.") }
	}
	about_of = (feature : Feature) -> #About { feature.about }
	mapped = arrays.map(server.features, (feature : Feature) -> String { about_of(feature).name })
	others = arrays.filter(server.handlers, (handler : #Handler[(..N)]) -> Bool { not(arrays.contains(mapped, handler.about.name)) })
	features = arrays.append(server.features, arrays.map(others, (handler : #Handler[(..N)]) -> Feature { usual_tool(handler.about) }))
	tools = arrays.choose(features, (tool : #Tool) -> Option[Offered[(..N), #Tool]] {
		about = tool.about
		@if(
			regex.is_match(about.name, "^[A-Za-z0-9_.-]{1,128}$"),
			(),
			wrong("'" <> about.name <> "' cannot be the name of a tool, which has at most 128 letters, digits, '_', '-', and '.'."),
		)
		#Some((feature = tool, entry = tool_entry(tool, mapping.arguments_schema(about)), handler = handler_of(about)))
	} & (_) { #None() })
	resources = arrays.choose(features, (resource : #Resource) -> Option[Offered[(..N), #Resource]] {
		about = resource.about
		members = schemas.members(about.input)
			|> (#Some(found)) { arrays.map(found, (member : (String, schemas.Shape)) -> String { member.0 }) }
			 & (#None()) { wrong("the input of the resource '" <> about.name <> "' has to be a record, whose members are in its address.") }
		names = mapping.names_in(resource.uri)
		@if(mapping.is_address(resource.uri), (), wrong("'" <> resource.uri <> "' has a brace that is not around a name."))
		@if(
			arrays.sort(names) == arrays.sort(members),
			(),
			wrong("the names in '" <> resource.uri <> "' have to be the members of the input of '" <> about.name <> "'."),
		)
		#Some((feature = resource, entry = resource_entry(resource), handler = handler_of(about)))
	} & (_) { #None() })
	prompts = arrays.choose(features, (prompt : #Prompt) -> Option[Offered[(..N), #Prompt]] {
		about = prompt.about
		@if(options.is_some(schemas.members(about.input)), (), wrong("the input of the prompt '" <> about.name <> "' has to be a record."))
		@if(
			arrays.contains(arrays.of("text", "messages"), mapping.kind_of(about.output).0),
			(),
			wrong("the output of the prompt '" <> about.name <> "' has to be a text, or messages."),
		)
		#Some((feature = prompt, entry = prompt_entry(prompt), handler = handler_of(about)))
	} & (_) { #None() })
	has_names = (one : Offered[(..N), #Resource]) -> Bool { arrays.length(mapping.names_in(one.feature.uri)) > 0 }
	(
		server    = server,
		tools     = tools,
		resources = arrays.filter(resources, (one : Offered[(..N), #Resource]) -> Bool { not(has_names(one)) }),
		templates = arrays.filter(resources, has_names),
		prompts   = prompts,
		secret    = @if(server.secret == "", random.bytes(32), server.secret),
	)
}

entries = [N, F](offered : Array[Offered[(..N), F]]) -> Json {
	arrays.map(offered, (one : Offered[(..N), F]) -> Json { one.entry })
}

by_name = [N, F](offered : Array[Offered[(..N), F]], name : Option[String]) -> Option[Offered[(..N), F]] {
	arrays.find(offered, (one : Offered[(..N), F]) -> Bool { options.map(name, (name : String) -> Json { name }) == maps.get(one.entry, "name") })
}

// What the server can do, which follows from what it offers.
capabilities = [N](offer : Offer[(..N)], old : Bool) -> Json {
	listens = @if(options.is_some(offer.server.changes) && not(old), json.object(("subscribe", #True()), ("listChanged", #True())), json.object())
	has_resources = arrays.length(offer.resources) + arrays.length(offer.templates) > 0
	declared = arrays.of(
		("tools", arrays.length(offer.tools) > 0, json.object()),
		("resources", has_resources, listens),
		("prompts", arrays.length(offer.prompts) > 0, json.object()),
		("completions", arrays.length(offer.prompts) + arrays.length(offer.templates) > 0, json.object()),
	)
	arrays.filter(declared, (one : (String, Bool, Json)) -> Bool { one.1 })
	|> arrays.map((one : (String, Bool, Json)) -> (String, Json) { (one.0, one.2) })
	|> maps.from_array
}

// ---- Answers ----

// An answer that is an error: the code and the text of the protocol, with data, and the status that HTTP has for it.
#Refused = (code = Int, message = String, detail = Option[Json], status = Int)

refuse = (code : Int, message : String, detail : Option[Json] = #None(), status : Int = 200) {
	raise(#Refused(code = code, message = message, detail = detail, status = status))
}

// Refuses a request for what is not here. The protocol has no code of its own for that, so the data has the error that
// other protocols send.
unknown = (what : String, name : Option[String]) {
	message = "Unknown " <> what <> ": " <> options.default_value(name, "")
	refuse(-32602, message, #Some(json.object(error = peers.error_object(-32601, message))))
}

refused_message = (id : Json, #Refused(code, message, detail, ..)) -> Json { peers.error(id, code, message, detail) }

// Questions without an answer, and the answers that the handler has used until it asked them.
#Unanswered = (questions = Array[Asked], used = #Map[String, Json])

// A request, after what each one has to say has been checked. 'token' is where its progress goes, 'old' is whether it
// follows a revision that begins with 'initialize', and 'now' is when it came.
Asking = (
	id           = Json,
	method       = String,
	params       = Json,
	capabilities = #Map[String, Json],
	token        = Option[Json],
	old          = Bool,
	now          = Int,
)

// What a request does once it has been found to be right. It passes notifications to its argument, and returns the
// result.
Work = [N]((String, Json) -> ()) <- (..N, #Fail[#Refused]) -> Json

// The version of the protocol that a request names, which those of the older revisions do not.
version_of = (call : #Call) -> Option[String] {
	options.flat_map(call.params, (params : Json) -> Option[Json] { json.get(params, "_meta") })
	|> options.flat_map((found : Json) -> Option[String] { wire.text(found, wire.meta("protocolVersion")) })
}

// What a call says about itself. One that lacks something is refused.
read_call = (call : #Call, old : Bool, now : Int) -> Asking {
	bad = (message : String) { refuse(-32602, message, status = 400) }
	id = call.id
		|> (#Some(found : String | Int)) -> Json { found }
		 & (_) -> Json { refuse(-32600, "The id has to be a string or an integer.", status = 400) }
	params = options.default_value(call.params, json.object())
	given = json.get(params, "_meta") |> options.default_value(json.object())
	capabilities = json.get(given, wire.meta("clientCapabilities"))
		|> (#Some(found : #Map[String, Json])) { found }
		 & (_) { @if(old, maps.empty(), bad("'_meta' has to have '" <> wire.meta("clientCapabilities") <> "'.")) }
	version = version_of(call)
		|> (#Some(found)) { found }
		 & (#None()) { @if(old, wire.revision, bad("'_meta' has to have '" <> wire.meta("protocolVersion") <> "'.")) }
	@if(version == wire.revision, (), refuse(
		-32022,
		"Unsupported protocol version",
		#Some(json.object(supported = arrays.of(wire.revision), requested = version)),
		400,
	))
	(
		id           = id,
		method       = call.method,
		params       = params,
		capabilities = capabilities,
		token        = json.get(given, "progressToken"),
		old          = old,
		now          = now,
	)
}

// A result with what every result says.
complete = [N](offer : Offer[(..N)], members : Json) -> Json {
	server = offer.server
	usual = json.object(
		("resultType", "complete"),
		("_meta", json.object((wire.meta("serverInfo"), json.object(name = server.name, version = server.version)))),
	)
	members |> (found : #Map[String, Json]) { maps.union(usual, found) } & (other) { other }
}

// A result that a client can keep, for itself only.
kept = [N](offer : Offer[(..N)], members : Json, fresh_for : #Duration) -> Json {
	hints = json.object(("ttlMs", fresh_for.milliseconds), ("cacheScope", "private"))
	complete(offer, members |> (found : #Map[String, Json]) { maps.union(hints, found) } & (other) { other })
}

// Finds out what a request asks for, and refuses one that asks for nothing that is here. 'check' looks at the arguments
// of a tool, whose schema is its first argument.
begin = [N](
	offer  : Offer[(..N, #Client)],
	asking : Asking,
	check  : (Json, Json) <- (#Fail[#Refused]) -> (),
) -> Work[(..N)] {
	unknown = () { refuse(-32601, "Method not found", status = @if(asking.old, 200, 404)) }
	able = (name : String) { @if(options.is_some(json.get(capabilities(offer, asking.old), name)), (), unknown()) }
	ready = (result : Json) -> Work[(..N)] { (_ : (String, Json) -> ()) -> Json { result } }
	listed = (feature : String, name : String, offered : Json) -> Work[(..N)] {
		able(feature)
		// All of a list is one page, so no page has a cursor to another.
		@if(options.is_some(json.get(asking.params, "cursor")), refuse(-32602, "There is no such cursor."), ())
		ready(kept(offer, json.object((name, offered)), offer.server.fresh_for))
	}
	asking.method
	|> ("tools/list") { listed("tools", "tools", entries(offer.tools)) }
	 & ("resources/list") { listed("resources", "resources", entries(offer.resources)) }
	 & ("resources/templates/list") { listed("resources", "resourceTemplates", entries(offer.templates)) }
	 & ("prompts/list") { listed("prompts", "prompts", entries(offer.prompts)) }
	 & ("tools/call") {
		able("tools")
		call_tool(offer, asking, check)
	 }
	 & ("resources/read") {
		able("resources")
		read_resource(offer, asking)
	 }
	 & ("prompts/get") {
		able("prompts")
		get_prompt(offer, asking)
	 }
	 & ("completion/complete") {
		able("completions")
		suggest(offer, asking)
	 }
	 & ("server/discover") { @if(asking.old, unknown(), ready(discovered(offer))) }
	 & ("subscriptions/listen") {
		offer.server.changes
		|> (#Some(changes)) { @if(asking.old, unknown(), listen(offer, asking, changes)) }
		 & (#None()) { unknown() }
	 }
	 & ("ping") { @if(asking.old, ready(json.object()), unknown()) }
	 & ("initialize") { @if(asking.old, ready(initialized(offer, asking.params)), unknown()) }
	 & (_) { unknown() }
}

discovered = [N](offer : Offer[(..N)]) -> Json {
	found = json.object(("supportedVersions", arrays.of(wire.revision)), ("capabilities", capabilities(offer, #False())))
	kept(offer, instructed(offer, found), offer.server.fresh_for)
}

// The answer to a client of an older revision, which begins with 'initialize'.
initialized = [N](offer : Offer[(..N)], params : Json) -> Json {
	server = offer.server
	version = wire.text(params, "protocolVersion")
		|> options.filter((version : String) -> Bool { arrays.contains(wire.older_revisions, version) })
		|> options.default_value(arrays.at(wire.older_revisions, 0))
	instructed(offer, json.object(
		("protocolVersion", version),
		("capabilities", capabilities(offer, #True())),
		("serverInfo", json.object(name = server.name, version = server.version)),
	))
}

instructed = [N](offer : Offer[(..N)], members : #Map[String, Json]) -> Json {
	@if(offer.server.instructions == "", members, maps.insert(members, "instructions", offer.server.instructions))
}

// ---- Tools ----

text_block = (text : String) -> Json { json.object(type = "text", text = text) }

// What an output is to a reader, as the blocks of a result.
blocks = (shape : schemas.Shape, output : Json) -> Array[Json] {
	mapping.kind_of(shape)
	|> (("nothing", _)) { arrays.of() }
	 & (("contents", many)) { arrays.map(mapping.contents_in(output, many), contents.write) }
	 & (("text", _)) { arrays.of(text_block(schemas.to_text(output))) }
	 & (_) { arrays.of(text_block(json.stringify(output))) }
}

call_tool = [N](
	offer  : Offer[(..N, #Client)],
	asking : Asking,
	check  : (Json, Json) <- (#Fail[#Refused]) -> (),
) -> Work[(..N)] {
	name = wire.text(asking.params, "name")
	one = by_name(offer.tools, name)
		|> (#Some(found)) { found }
		 & (#None()) { unknown("tool", name) }
	about = one.feature.about
	arguments = json.get(asking.params, "arguments") |> options.default_value(json.object())
	check(maps.get(one.entry, "inputSchema") |> options.default_value(#Null()), arguments)
	input = mapping.input_of(about, arguments)
	streams = about.kind == "subscription"
	(notify : (String, Json) -> ()) -> Json {
		// A model can correct what it has asked for if it reads what is wrong with it.
		failure = (text : String, error : Json) -> Json {
			result = complete(offer, json.object(("content", arrays.of(text_block(text))), ("isError", #True())))
			with_error(result, error)
		}
		catch(() { one.handler.accept(input) })
		|> (#Error(schemas.#Invalid(issues))) { failure(schemas.report(issues), peers.invalid(issues)) }
		 & (#Ok(work)) {
			items = queues.unbounded[Json]()
			states.cell(0, (_ : () -> Int, _ : (Int) -> (), change : ((Int) -> Int) -> Int) -> Json {
				received = (item : Json) {
					items.offer(item)
					@if(streams, told(asking, notify, json.object(
						progress = change((count : Int) -> Int { count + 1 }),
						message  = @if(mapping.kind_of(about.output).0 == "text", schemas.to_text(item), json.stringify(item)),
					)), ())
				}
				failed = (#Failed(error, status, message)) -> Json {
					failure(message, peers.error_object(status, message, #Some(error)))
				}
				perform(offer, asking, notify, work, received, failed, () -> Json {
					items.close()
					found = queues.drain(items)
					shown = json.object(content = arrays.flat_map(found, (item : Json) -> Array[Json] { blocks(about.output, item) }))
					result = @if(streams, found, arrays.get(found, 0) |> options.default_value(#Null()))
					// The older revisions have no data but objects.
					fits = result |> (_ : #Map[String, Json]) { #True() } & (_) { not(asking.old) }
					complete(offer, @if(mapping.is_data(about) && fits, maps.insert(shown, "structuredContent", result), shown))
				})
			})
		 }
	}
}

with_error = (result : Json, error : Json) -> Json {
	result
	|> (members : #Map[String, Json]) {
		meta = maps.get(members, "_meta") |> (#Some(found : #Map[String, Json])) { found } & (_) { maps.empty() }
		maps.insert(members, "_meta", maps.insert(meta, wire.error_member, error))
	}
	 & (other) { other }
}

told = (asking : Asking, notify : (String, Json) -> (), progress : #Map[String, Json]) -> () {
	asking.token
	|> (#Some(token)) { notify("notifications/progress", maps.insert(progress, "progressToken", token)) }
	 & (#None()) { () }
}

// ---- Questions ----

// How long a person can take to answer.
patience = time.hours(1)

// Runs what answers a request, with the program at the other end as '#Client'. The result is what 'done' or 'failed'
// makes, or, if there is a question without an answer, a request for it.
perform = [N](
	offer  : Offer[(..N, #Client)],
	asking : Asking,
	notify : (String, Json) -> (),
	work   : ((Json) -> ()) <- (..N, #Client, #Fail[#Failed]) -> (),
	action : (Json) -> (),
	failed : (#Failed) <- (#Fail[#Refused]) -> Json,
	done   : () -> Json,
) -> Json {
	known = answers_of(offer, asking)
	ended = catch(() <- (stop : #Fail[#Unanswered | #Refused]) {
		states.cell(maps.empty(), (_ : () -> #Map[String, Json], _ : (#Map[String, Json]) -> (), change : ((#Map[String, Json]) -> #Map[String, Json]) -> #Map[String, Json]) {
			client = #Client(
				capabilities = asking.capabilities,
				answers = (questions : Array[Asked]) -> Array[Json] {
					lacking = arrays.filter(questions, (question : Asked) -> Bool { not(is_able(asking.capabilities, question.needs)) })
					@if(arrays.is_empty(lacking), (), stop.raise(incapable(lacking)))
					found = arrays.map(questions, (question : Asked) -> (Asked, Option[Json]) {
						(question, options.filter(maps.get(known, question.key), question.accepts))
					})
					used = change((before : #Map[String, Json]) -> #Map[String, Json] {
						arrays.fold(found, before, (used : #Map[String, Json], (question : Asked, answer : Option[Json])) -> #Map[String, Json] {
							answer |> (#Some(value)) { maps.insert(used, question.key, value) } & (#None()) { used }
						})
					})
					open = arrays.filter(found, (one : (Asked, Option[Json])) -> Bool { options.is_none(one.1) })
					@if(arrays.is_empty(open), (), stop.raise(#Unanswered(
						questions = arrays.map(open, (one : (Asked, Option[Json])) -> Asked { one.0 }),
						used      = used,
					)))
					arrays.choose(found, (one : (Asked, Option[Json])) -> Option[Json] { one.1 })
				},
				report = (progress : #Map[String, Json]) { told(asking, notify, progress) },
			)
			catch(() { work(action) <- (client) })
		})
	})
	ended
	|> (#Ok(#Ok(_))) { done() }
	 & (#Ok(#Error(error))) { failed(error) }
	 & (#Error(refused : #Refused)) { raise(refused) }
	 & (#Error(#Unanswered(questions, used))) {
		complete(offer, json.object(
			("resultType", "input_required"),
			("inputRequests", maps.from_array(arrays.map(questions, (question : Asked) -> (String, Json) {
				(question.key, json.object(method = question.method, params = question.params))
			}))),
			("requestState", sealed(offer, asking, used)),
		))
	 }
}

incapable = (lacking : Array[Asked]) -> #Refused {
	required = arrays.fold(lacking, maps.empty(), (found : #Map[String, Json], question : Asked) -> #Map[String, Json] {
		(name, member) = question.needs
		members = maps.get(found, name) |> (#Some(known : #Map[String, Json])) { known } & (_) { maps.empty() }
		maps.insert(found, name, @if(member == "", members, maps.insert(members, member, json.object())))
	})
	names = strings.join(maps.keys(required), ", ")
	#Refused(
		code    = -32021,
		message = "This needs what the client cannot do: " <> names <> ".",
		detail  = #Some(json.object(("requiredCapabilities", required))),
		status  = 400,
	)
}

// The answers that a request brings: those that it has just been asked for, and those from before.
answers_of = [N](offer : Offer[(..N)], asking : Asking) -> #Map[String, Json] {
	earlier = json.get(asking.params, "requestState")
		|> (#None()) { maps.empty() }
		 & (#Some(state : String)) { opened(offer, asking, state) }
		 & (_) { refuse(-32602, "'requestState' has to be a string.", status = 400) }
	json.get(asking.params, "inputResponses")
	|> (#None()) { earlier }
	 & (#Some(responses : #Map[String, Json])) { maps.union(earlier, responses) }
	 & (_) { refuse(-32602, "'inputResponses' has to be an object.", status = 400) }
}

// Answers as a text that only this server can make, for this request and for as long as a person can take.
sealed = [N](offer : Offer[(..N)], asking : Asking, used : #Map[String, Json]) -> String {
	content = json.stringify(json.object(
		answers = used,
		expires = asking.now + patience.milliseconds,
		request = digest_of(asking),
	))
	encoded = encoding.to_base64_url(encoding.to_utf8(content))
	encoded <> "." <> encoding.to_base64_url(hashes.hmac_sha256(encoded, offer.secret))
}

opened = [N](offer : Offer[(..N)], asking : Asking, state : String) -> #Map[String, Json] {
	wrong = (message : String) { refuse(-32602, message, status = 400) }
	parts = strings.split(state, ".")
	encoded = arrays.at(parts, 0)
	signature = options.flat_map(arrays.get(parts, 1), encoding.from_base64_url) |> options.default_value(bytes.empty())
	@if(
		arrays.length(parts) == 2 && hashes.is_same(signature, hashes.hmac_sha256(encoded, offer.secret)),
		(),
		wrong("The requestState is not one of this server."),
	)
	content = options.flat_map(encoding.from_base64_url(encoded), encoding.from_utf8)
		|> (#Some(text)) { catch(() { json.parse(text) }) |> (#Ok(found)) { found } & (#Error(_)) { wrong("The requestState cannot be read.") } }
		 & (#None()) { wrong("The requestState cannot be read.") }
	@if(json.get(content, "request") == #Some(digest_of(asking)), (), wrong("The requestState is one of another request."))
	json.get(content, "expires")
	|> (#Some(end : Int)) { @if(asking.now <= end, (), wrong("The requestState has expired.")) }
	 & (_) { wrong("The requestState cannot be read.") }
	json.get(content, "answers") |> (#Some(found : #Map[String, Json])) { found } & (_) { maps.empty() }
}

// What tells a request from others: all of it but what changes when it is repeated.
digest_of = (asking : Asking) -> String {
	own = asking.params
		|> (params : #Map[String, Json]) { arrays.fold(arrays.of("_meta", "inputResponses", "requestState"), params, maps.remove) }
		 & (_) { maps.empty() }
	encoding.to_hex(hashes.sha256(json.stringify(json.object(method = asking.method, params = own))))
}

// ---- Resources ----

read_resource = [N](offer : Offer[(..N, #Client)], asking : Asking) -> Work[(..N)] {
	uri = wire.text(asking.params, "uri")
		|> (#Some(found)) { found }
		 & (#None()) { refuse(-32602, "'uri' has to be a string.", status = 400) }
	missing = (message : String, more : Array[(String, Json)]) {
		refuse(-32602, message, #Some(maps.from_array(arrays.append(arrays.of[(String, Json)](("uri", uri)), more))))
	}
	fitting = arrays.choose(arrays.append(offer.resources, offer.templates), (one : Offered[(..N, #Client), #Resource]) -> Option[(Offered[(..N, #Client), #Resource], #Map[String, String])] {
		options.map(mapping.members_in(one.feature.uri, uri), (texts : #Map[String, String]) -> (Offered[(..N, #Client), #Resource], #Map[String, String]) { (one, texts) })
	})
	(one, texts) = arrays.get(fitting, 0) |> (#Some(found)) { found } & (#None()) { missing("Resource not found", arrays.of()) }
	resource = one.feature
	work = catch(() { one.handler.accept(input_from(resource.about.input, texts)) })
		|> (#Ok(work)) { work }
		 & (#Error(schemas.#Invalid(issues))) { missing("Resource not found: " <> schemas.report(issues), arrays.of()) }
	(notify : (String, Json) -> ()) -> Json {
		states.cell(#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> Json {
			failed = (#Failed(error, status, message)) -> Json {
				@if(
					status == 404,
					missing(message, arrays.of(("error", peers.error_object(status, message, #Some(error))))),
					refuse(status, message, #Some(error)),
				)
			}
			perform(offer, asking, notify, work, write, failed, () -> Json {
				kept(offer, json.object(contents = resource_contents(resource, uri, read())), resource.fresh_for)
			})
		})
	}
}

resource_contents = (resource : #Resource, uri : String, output : Json) -> Array[Json] {
	media_type = media_type_of(resource)
	file = (text : String) -> Array[Json] { arrays.of(contents.written_resource(#File(uri = uri, text = text, media_type = media_type))) }
	mapping.kind_of(resource.about.output)
	|> (("text", _)) { file(schemas.to_text(output)) }
	 & (("bytes", _)) { arrays.of(json.object(("uri", uri), ("mimeType", media_type), ("blob", output))) }
	 & (("contents", many)) {
		arrays.map(mapping.contents_in(output, many), (found : Content) -> Json {
			found
			|> (own : #File | #Blob) { contents.written_resource(own) }
			 & (#Text(text)) { contents.written_resource(#File(uri = uri, text = text, media_type = "text/plain")) }
			 & (#Image(data, media_type)) { contents.written_resource(#Blob(uri = uri, data = data, media_type = media_type)) }
			 & (#Audio(data, media_type)) { contents.written_resource(#Blob(uri = uri, data = data, media_type = media_type)) }
			 & (_ : #Link) { panic("mcp: the content of a resource cannot be a link.") }
		})
	 }
	 & (_) { file(json.stringify(output)) }
}

// ---- Prompts ----

texts_in = (value : Option[Json]) -> #Map[String, String] {
	wrong = () { refuse(-32602, "The arguments have to be an object of strings.", status = 400) }
	value
	|> (#None()) { maps.empty() }
	 & (#Some(members : #Map[String, Json])) {
		maps.map(members, (member : Json) -> String { member |> (text : String) { text } & (_) { wrong() } })
	 }
	 & (_) { wrong() }
}

get_prompt = [N](offer : Offer[(..N, #Client)], asking : Asking) -> Work[(..N)] {
	name = wire.text(asking.params, "name")
	one = by_name(offer.prompts, name)
		|> (#Some(found)) { found }
		 & (#None()) { unknown("prompt", name) }
	about = one.feature.about
	texts = texts_in(json.get(asking.params, "arguments"))
	work = catch(() { one.handler.accept(input_from(about.input, texts)) })
		|> (#Ok(work)) { work }
		 & (#Error(schemas.#Invalid(issues))) { refuse(-32602, schemas.report(issues), #Some(peers.issues_data(issues))) }
	(notify : (String, Json) -> ()) -> Json {
		states.cell(#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> Json {
			failed = (#Failed(error, status, message)) -> Json { refuse(status, message, #Some(error)) }
			perform(offer, asking, notify, work, write, failed, () -> Json {
				said = json.object(messages = prompt_messages(about.output, read()))
				complete(offer, @if(about.summary == "", said, maps.insert(said, "description", about.summary)))
			})
		})
	}
}

prompt_messages = (shape : schemas.Shape, output : Json) -> Array[Json] {
	written = (role : String, content : Json) -> Json { json.object(role = role, content = content) }
	(kind, many) = mapping.kind_of(shape)
	@if(
		kind == "text",
		arrays.of(written("user", text_block(schemas.to_text(output)))),
		@if(many, schemas.validate(schemas.array(message), output), results.map(schemas.validate(message, output), arrays.of[#Message]))
		|> (#Ok(found)) {
			arrays.map(found, (message : #Message) -> Json { written(message.role, contents.write(message.content)) })
		}
		 & (#Error(issues)) { panic("mcp: " <> schemas.report(issues)) },
	)
}

// ---- Completions ----

// The most suggestions that an answer can have.
most_suggestions = 100

suggest = [N](offer : Offer[(..N, #Client)], asking : Asking) -> Work[(..N)] {
	bad = (message : String) { refuse(-32602, message, status = 400) }
	part = (name : String) -> Json { json.get(asking.params, name) |> options.default_value(#Null()) }
	reference = part("ref")
	about = wire.text(reference, "type")
		|> (#Some("ref/prompt")) {
			options.map(by_name(offer.prompts, wire.text(reference, "name")), (one : Offered[(..N, #Client), #Prompt]) -> #About { one.feature.about })
		}
		 & (#Some("ref/resource")) {
			arrays.find(offer.templates, (one : Offered[(..N, #Client), #Resource]) -> Bool { #Some(one.feature.uri) == wire.text(reference, "uri") })
			|> options.map((one : Offered[(..N, #Client), #Resource]) -> #About { one.feature.about })
		 }
		 & (_) { #None() }
	(name, start) = (wire.text(part("argument"), "name"), wire.text(part("argument"), "value"))
		|> ((#Some(name), #Some(start))) { (name, start) }
		 & (_) { bad("'argument' has to have a name and a value.") }
	known = texts_in(json.get(part("context"), "arguments"))
	shape = options.flat_map(about, (about : #About) -> Option[schemas.Shape] {
		arrays.find(options.default_value(schemas.members(about.input), arrays.of()), (member : (String, schemas.Shape)) -> Bool { member.0 == name })
		|> options.map((member : (String, schemas.Shape)) -> schemas.Shape { member.1 })
	}) |> (#Some(shape)) { shape } & (#None()) { bad("Nothing has the argument '" <> name <> "'.") }
	of_this = arrays.find(offer.server.completions, (one : #Completion[(..N, #Client)]) -> Bool {
		one.member == name && #Some(one.procedure) == options.map(about, (about : #About) -> String { about.name })
	})
	(_ : (String, Json) -> ()) -> Json {
		found = of_this
			|> (#Some(completion)) { completion.suggest(start, known) <- (no_client) }
			 & (#None()) { choices_of(shape, start) }
		count = arrays.length(found)
		complete(offer, json.object(completion = json.object(
			("values", arrays.take(found, most_suggestions)),
			("total", count),
			("hasMore", count > most_suggestions),
		)))
	}
}

// What a member can be, if its schema says so.
choices_of = (shape : schemas.Shape, start : String) -> Array[String] {
	schemas.plain(shape)
	|> (schemas.#Choice(values)) { arrays.map(values, schemas.to_text) }
	 & (schemas.#Boolean()) { arrays.of("true", "false") }
	 & (schemas.#Nullable(inner)) { choices_of(inner, start) }
	 & (_) { arrays.of() }
	|> arrays.filter((text : String) -> Bool { strings.starts_with(text, start) })
}

// ---- Changes ----

// Tells the client what changes, until it does not want to know any more, or the topic is closed.
listen = [N](offer : Offer[(..N, #Client)], asking : Asking, changes : #Topic[Change]) -> Work[(..N)] {
	wanted = json.get(asking.params, "notifications")
		|> (#Some(found : #Map[String, Json])) { found }
		 & (_) { refuse(-32602, "'notifications' has to be an object.", status = 400) }
	list = maps.get(wanted, "resourcesListChanged") == #Some(#True())
	uris = maps.get(wanted, "resourceSubscriptions") |> (#Some(found : Array[Json])) { found } & (_) { arrays.of() }
	honored = maps.filter(wanted, (name : String, _ : Json) -> Bool {
		list && name == "resourcesListChanged" || name == "resourceSubscriptions"
	})
	marked = json.object((wire.meta("subscriptionId"), asking.id))
	(notify : (String, Json) -> ()) -> Json {
		scopes.run(() {
			arrived = changes.subscribe()
			notify("notifications/subscriptions/acknowledged", json.object(("_meta", marked), notifications = honored))
			queues.each(arrived, (#ResourceUpdated(uri)) {
				@if(
					arrays.contains(uris, uri),
					notify("notifications/resources/updated", json.object(("_meta", marked), uri = uri)),
					(),
				)
			} & (#ResourcesChanged()) {
				@if(list, notify("notifications/resources/list_changed", json.object(("_meta", marked))), ())
			})
		})
		complete(offer, json.object(("_meta", marked)))
	}
}

// ---- HTTP ----

// The handler of HTTP that answers at the address of the server, such as "/mcp". A page of a browser can only use it if
// it comes from this computer, or from one of 'origins', such as "https://example.com": otherwise any page that someone
// opens could reach a server on their computer.
handler = [N](
	server  : #Server[(..N, #Client, #Caller)],
	origins : Array[String] = arrays.of(),
) <- (clock : #Clock, _ : #Random) -> http.Handler[(..N)] {
	offer = prepared(server)
	respond = (request : #Request) -> #Response {
		@if(is_trusted(request, origins), (), raise(http.text("Forbidden", status = 403)))
		value = peers.posted(request)
		wrong = (id : Json) -> #Response { http.json(peers.error(id, -32600, "Invalid Request"), status = 400) }
		@if(peers.is_batch(value), raise(wrong(#Null())), ())
		arrays.at(peers.read(value), 0)
		|> (#Call(id = #None(), ..)) { http.empty(202) }
		 & (other : peers.#Answer | peers.#Wrong) { wrong(other.id) }
		 & (call : #Call) {
			refused = (refused : #Refused) -> #Response {
				http.json(refused_message(options.default_value(call.id, #Null()), refused), status = refused.status)
			}
			catch(() {
				old = is_old(request, call)
				@if(old, (), check_version(request, call))
				asking = read_call(call, old, clock.now())
				@if(old, (), check_headers(request, asking))
				(asking, begin(offer, asking, (schema : Json, arguments : Json) { @if(old, (), check_arguments(request, schema, arguments)) }))
			})
			|> (#Error(error)) { refused(error) }
			 & (#Ok((asking, work))) {
				@if(
					options.is_some(asking.token) || asking.method == "subscriptions/listen",
					peers.streamed((notify : (String, Json) -> ()) -> Option[Json] {
						catch(() { work(notify) })
						|> (#Ok(result)) { #Some(peers.result(asking.id, result)) }
						 & (#Error(error)) { #Some(refused_message(asking.id, error)) }
					}),
					catch(() { work((_ : String, _ : Json) { () }) })
					|> (#Ok(result)) { http.json(peers.result(asking.id, result)) }
					 & (#Error(error)) { refused(error) },
				)
			 }
		 }
	}
	(request : #Request) -> #Response { respond(request) <- (#Caller(headers = request.headers)) }
}

is_trusted = (request : #Request, origins : Array[String]) -> Bool {
	http.header(request, "Origin")
	|> (#None()) { #True() }
	 & (#Some(origin)) {
		arrays.contains(origins, origin) || regex.is_match(origin, "^https?://(localhost|127\\.0\\.0\\.1|\\[::1\\])(:[0-9]+)?$")
	 }
}

// Whether a request follows an older revision, which does not name the version in the request itself.
is_old = (request : #Request, call : #Call) -> Bool {
	header = http.header(request, "MCP-Protocol-Version")
	options.is_none(version_of(call)) && options.default_value(
		options.map(header, (version : String) -> Bool { arrays.contains(wire.older_revisions, version) }),
		#True(),
	)
}

// The headers repeat parts of the request, so that others can direct it without reading all of it. If the two differ,
// somebody has been deceived.
mismatch = (name : String) { refuse(wire.header_mismatch, "The header '" <> name <> "' has to repeat what the request says.", status = 400) }

check_version = (request : #Request, call : #Call) -> () {
	version = version_of(call)
	@if(options.is_none(version) || http.header(request, "MCP-Protocol-Version") == version, (), mismatch("MCP-Protocol-Version"))
}

check_headers = (request : #Request, asking : Asking) -> () {
	@if(http.header(request, "Mcp-Method") == #Some(asking.method), (), mismatch("Mcp-Method"))
	wire.name_of(asking.method, asking.params)
	|> (#None()) { () }
	 & (name) {
		@if(options.flat_map(http.header(request, "Mcp-Name"), wire.header_text) == name, (), mismatch("Mcp-Name"))
	 }
}

check_arguments = (request : #Request, schema : Json, arguments : Json) -> () {
	arrays.each(wire.repeated(schema, arguments), ((name : String, value : Option[Json])) {
		given = http.header(request, name)
		fits = (given, value)
			|> ((#None(), #None())) { #True() }
			 & ((#Some(header), #Some(value))) {
				wire.header_text(header)
				|> (#None()) { #False() }
				 & (#Some(text)) {
					value
					|> (number : Int) { strings.parse_float(text) == #Some(to_float(number)) }
					 & (other) { text == schemas.to_text(other) }
				 }
			 }
			 & (_) { #False() }
		@if(fits, (), mismatch(name))
	})
}

// ---- Channels ----

// Answers the requests that arrive on a channel until the other side closes it, at most 'concurrency' at the same time.
// Those that have arrived by then are still answered.
serve = [N](
	server      : #Server[(..N, #Client)],
	channel     : #Channel,
	concurrency : Int = 1024,
) <- (clock : #Clock, _ : #Random) -> () {
	offer = prepared(server)
	lasts = (method : String, params : Json) -> Bool {
		streams = by_name(offer.tools, wire.text(params, "name"))
			|> (#Some(one)) { one.feature.about.kind == "subscription" }
			 & (#None()) { #False() }
		method == "subscriptions/listen" || method == "tools/call" && streams
	}
	states.cell(#False(), (is_old : () -> Bool, begins : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
		answer = (call : #Call, notify : (String, Json) -> ()) -> Option[Json] {
			unversioned = options.is_none(version_of(call))
			@if(unversioned && call.method == "initialize", begins(#True()), ())
			id = options.default_value(call.id, #Null())
			@if(
				options.is_none(call.id),
				#None(),
				catch(() {
					asking = read_call(call, unversioned && is_old(), clock.now())
					begin(offer, asking, (_ : Json, _ : Json) { () })(notify)
				})
				|> (#Ok(result)) { #Some(peers.result(id, result)) }
				 & (#Error(refused)) { #Some(refused_message(id, refused)) },
			)
		}
		peers.converse(wire.dialect(lasts), answer, channel, concurrency, (_ : #Peer, read : () -> (), finish : () -> ()) {
			read()
			finish()
		})
	})
}

// Answers the requests on standard input, each on a line of its own, with lines on standard output, until the input
// ends. This is how a program starts a server on the same computer. What a handler prints would be taken for a message,
// so its console writes to standard error.
stdio = [N](
	server      : #Server[(..N, #Client, #Console)],
	concurrency : Int = 1024,
) <- (console : #Console, _ : #Clock) -> () {
	channel = peers.lines()
	serve(server, channel, concurrency) <- (#Console(..console, write = console.write_error))
}
