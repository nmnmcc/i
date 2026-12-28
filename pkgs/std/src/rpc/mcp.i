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
	std/concurrency/topics,
	(if, not, to_float) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/hashes,
	(Json) = std/data/json,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc,
	std/rpc/json_rpc/peers,
	(#Audio, #Blob, #File, #Image, #Link, #Message, #Text, Content, content, message) = std/rpc/mcp/contents,
	std/rpc/mcp/mapping,
	std/rpc/mcp/wire,
	(#Clock) = std/system/clock,
	(#Console) = std/system/console,
	(#Random) = std/system/random,
	std/system/time,
)

(
	#Tool(..),
	#Resource(..),
	#Prompt(..),
	Feature,
	#Completion(..),
	#ResourceUpdated(..),
	#ResourcesChanged(..),
	Change,
	#Server(..),
	#Client(..),
	#Question(..),
	#Accepted(..),
	#Declined(..),
	#Cancelled(..),
	Answer,
	#Text(..),
	#Image(..),
	#Audio(..),
	#Link(..),
	#File(..),
	#Blob(..),
	Content,
	#Message(..),
	tool,
	resource,
	prompt,
	completion,
	server,
	no_client,
	progress,
	form,
	visit,
	question,
	can_ask,
	ask,
	ask_all,
	handler,
	serve,
	stdio,
	content,
	message,
)

// ---- What a server offers ----

// A #Tool is a procedure that the model can call. The hints say what a program can let it do without asking a person:
// whether a call changes anything ('reads_only'), whether that can lose something ('destructive'), whether calling
// twice is as good as calling once ('idempotent'), and whether it reaches beyond what the server has, such as the web
// ('is_open_world').
#Tool = (
	about         = rpc.#About,
	title         = String,
	reads_only    = Bool,
	destructive   = Bool,
	idempotent    = Bool,
	is_open_world = Bool,
)

// A #Resource is a query whose output is the content at an address. An address with names in braces is one for each
// value of the members with these names: "books://{id}". A value in it is percent-encoded; that of "{+path}" can have
// slashes. 'fresh_for' is how long a client can keep what it has read.
#Resource = (
	about      = rpc.#About,
	uri        = String,
	title      = String,
	media_type = String,
	fresh_for  = time.#Duration,
)

// A #Prompt is a query whose output is the beginning of a conversation: a text, or messages.
#Prompt = (about = rpc.#About, title = String)

// Feature is what a procedure is to a model: a tool, a resource, or a prompt.
Feature = #Tool | #Resource | #Prompt

// tool returns the tool that a procedure is, with these hints. Without a title, a program shows its name.
tool = [I, O, E, K](
	procedure     : rpc.#Procedure[I, O, E, K],
	title         : String = "",
	destructive   : Bool = procedure.about.kind == "mutation",
	idempotent    : Bool = procedure.about.kind == "query",
	is_open_world : Bool = #True(),
) -> #Tool {
	#Tool(
		..usual_tool(procedure.about),
		title         = title,
		destructive   = destructive,
		idempotent    = idempotent,
		is_open_world = is_open_world,
	)
}

usual_tool = (about : rpc.#About) -> #Tool {
	#Tool(
		about         = about,
		title         = "",
		reads_only    = about.kind != "mutation",
		destructive   = about.kind == "mutation",
		idempotent    = about.kind == "query",
		is_open_world = #True(),
	)
}

// resource returns the resource that a query is. Unless you name a media type, that of a text is "text/plain", that of
// bytes is "application/octet-stream", and that of other data is "application/json". A resource whose content is a
// '#Link' panics where it is read.
resource = [I, O, E](
	uri        : String,
	procedure  : rpc.#Procedure[I, O, E, "query"],
	title      : String = "",
	media_type : String = "",
	fresh_for  : time.#Duration = time.milliseconds(0),
) -> #Resource {
	#Resource(about = procedure.about, uri = uri, title = title, media_type = media_type, fresh_for = fresh_for)
}

// prompt returns the prompt that a query is. Its arguments are the members of the input, which a person writes as
// texts.
prompt = [I, O, E](procedure : rpc.#Procedure[I, O, E, "query"], title : String = "") -> #Prompt {
	#Prompt(about = procedure.about, title = title)
}

// A #Completion is what helps a person to write the member of an input of a prompt, or of the address of a resource.
// 'suggest' receives what has been written so far, and the members that are known already.
#Completion = [N](
	procedure = String,
	member    = String,
	suggest   = (String, #Map[String, String]) <- (..N) -> Array[String],
)

// completion returns what suggests values for a member of the input of a procedure with 'suggest'.
completion = [I, O, E, N](
	procedure : rpc.#Procedure[I, O, E, "query"],
	member    : String,
	suggest   : (String, #Map[String, String]) <- (..N) -> Array[String],
) -> #Completion[(..N)] {
	#Completion(procedure = procedure.about.name, member = member, suggest = suggest)
}

// A #ResourceUpdated says that the resource at 'uri' has another content.
#ResourceUpdated = (uri = String)

// #ResourcesChanged says that there are other resources.
#ResourcesChanged = ()

// Change is what clients that listen want to know.
Change = #ResourceUpdated | #ResourcesChanged

// A #Server is all that a server says about itself, with what answers. See 'server'.
#Server = [N](
	name         = String,
	version      = String,
	instructions = String,
	handlers     = Array[rpc.#Handler[(..N)]],
	features     = Array[Feature],
	completions  = Array[#Completion[(..N)]],
	changes      = Option[topics.#Topic[Change]],
	fresh_for    = time.#Duration,
	secret       = String,
)

// server returns a server of these procedures. 'instructions' tell the model what they are good for together. A program
// that publishes to 'changes' tells the clients that listen. 'fresh_for' is how long a client can keep the lists of
// what the server offers.
//
// Between the questions of a handler, the client keeps the answers that it has given, signed with 'secret'. Without
// one, a program chooses its own when it starts, so give the same to all copies of a server that answer the same
// clients.
server = [N](
	name         : String,
	version      : String,
	handlers     : Array[rpc.#Handler[(..N)]],
	features     : Array[Feature] = arrays.of(),
	completions  : Array[#Completion[(..N)]] = arrays.of(),
	instructions : String = "",
	changes      : Option[topics.#Topic[Change]] = #None(),
	fresh_for    : time.#Duration = time.milliseconds(0),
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

// A #Client is what a handler can use of the program that calls it. 'mcp.handler', 'mcp.serve', and 'mcp.stdio' provide
// it. Where the same handlers answer another protocol, 'no_client' takes its place.
#Client = (
	// What the program can be asked for.
	capabilities = #Map[String, Json],
	// The answers to questions, all of which the program gets at the same time.
	answers = (Array[Asked]) -> Array[Json],
	// Tells how far the work is. See 'progress'.
	report = (#Map[String, Json]) -> (),
)

// Asked is a question as the protocol sends it. 'needs' is the capability of the program that can answer it, with the
// member that it has to have, or an empty text. 'accepts' reports whether an answer is one to this question.
Asked = (
	key     = String,
	method  = String,
	params  = Json,
	needs   = (capability = String, member = String),
	accepts = (Json) -> Bool,
)

// A #Question is a question whose answer is an 'A'. The key tells it from the other questions of the same handler.
#Question = [A](asked = Asked, read = (Json) -> Option[A])

// no_client is a program that can answer nothing. A handler that asks it something panics; see 'can_ask'.
no_client = #Client(
	capabilities = maps.empty(),
	answers      = (_ : Array[Asked]) -> Array[Json] { panic("mcp.no_client: nobody can be asked. See 'mcp.can_ask'.") },
	report       = (_ : #Map[String, Json]) { () },
)

// progress tells the program how far the work is, if it wants to know. 'done' has to grow from call to call. If the
// total is not known, leave it out.
progress = (done : Float, total : Float = 0.0, message : String = "") <- (client : #Client) -> () {
	counted = json.object(progress = done)
	bounded = @if(total > 0.0, maps.insert(counted, "total", total), counted)
	client.report(@if(message == "", bounded, maps.insert(bounded, "message", message)))
}

// An #Accepted is what a person did with a form that they filled in.
#Accepted = [A](A)

// #Declined says that a person said no.
#Declined = ()

// #Cancelled says that a person closed a form without an answer.
#Cancelled = ()

// Answer is what a person did with a form.
Answer = [A] #Accepted[A] | #Declined | #Cancelled

// form returns a question to a person, whose answer is a record of texts, numbers, and choices. It panics for a schema
// that a form cannot show.
form = [A](key : String, message : String, schema : schemas.#Schema[A]) -> #Question[Answer[A]] {
	elicitation(
		key,
		json.object(("mode", "form"), ("message", message), ("requestedSchema", form_schema(key, schema.shape))),
		"form",
		(answer : Json) -> Option[A] {
			results.to_option(schemas.validate(schema, json.get(answer, "content") |> options.default_value(json.object())))
		},
	)
}

// visit returns a question that asks a person to open an address, such as to sign in or to pay, which no model should
// see. The answer says whether they did, and not whether they have finished.
visit = (key : String, message : String, url : String) -> #Question[Answer[()]] {
	elicitation(
		key,
		json.object(mode = "url", message = message, url = url),
		"url",
		(_ : Json) -> Option[()] { #Some(()) },
	)
}

elicitation = [A](key : String, params : Json, mode : String, accepted : (Json) -> Option[A]) -> #Question[Answer[A]] {
	needs = (capability = "elicitation", member = mode)
	question(key, "elicitation/create", params, needs, (answer : Json) -> Option[Answer[A]] {
		json.get(answer, "action")
		|> (#Some("accept")) { options.map(accepted(answer), (value : A) -> Answer[A] { #Accepted(value) }) }
		 & (#Some("decline")) { #Some(#Declined()) }
		 & (#Some("cancel")) { #Some(#Cancelled()) }
		 & (_) { #None() }
	})
}

// question returns any other question that the protocol has. 'needs' is the capability for it, with the member that the
// capability has to have, or an empty text. 'read' is '#None' for what is no answer, after which the question is asked
// again. The protocol has two more, 'sampling/createMessage' and 'roots/list', and advises against both.
question = [A](
	key    : String,
	method : String,
	params : Json,
	needs  : (capability = String, member = String),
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

// can_ask reports whether the program can be asked this.
can_ask = [A](question : #Question[A]) <- (client : #Client) -> Bool { is_able(client.capabilities, question.asked.needs) }

// ask returns the answer to a question. The protocol ends the request to ask, and the program repeats it with the
// answer. So the handler runs from its beginning again: ask before you change anything. A '#Client' that you make has
// to give only answers that the question accepts, or 'ask' panics.
ask = [A](question : #Question[A]) <- (client : #Client) -> A {
	read_answer(question, arrays.at(client.answers(arrays.of(question.asked)), 0), "mcp.ask")
}

// ask_all returns the answers to several questions, which the program asks at the same time. 'ask' for one of them
// returns its answer without asking again, which helps if they are of different types.
ask_all = [A](questions : Array[#Question[A]]) <- (client : #Client) -> Array[A] {
	answers = client.answers(arrays.map(questions, (question : #Question[A]) -> Asked { question.asked }))
	arrays.map(arrays.zip(questions, answers), ((question : #Question[A], answer : Json)) -> A {
		read_answer(question, answer, "mcp.ask_all")
	})
}

// read_answer returns the value of an answer to a question; 'function' is what asked, which a panic names.
read_answer = [A](question : #Question[A], answer : Json, function : String) -> A {
	question.read(answer)
	|> (#Some(value)) { value }
	 & (#None()) { panic(function <> ": '" <> question.asked.key <> "' has an answer that it does not accept.") }
}

// is_able reports whether a program with these capabilities has one. An empty 'elicitation' is one with forms only.
is_able = (capabilities : #Map[String, Json], needs : (capability = String, member = String)) -> Bool {
	(capability, member) = needs
	maps.get(capabilities, capability)
	|> (#None()) { #False() }
	 & (#Some(declared)) {
		member
		|> ("") { #True() }
		 & ("form") { options.is_some(json.get(declared, "form")) || declared == json.object() }
		 & (other) { options.is_some(json.get(declared, other)) }
	 }
}

// form_schema returns the schema of a form, which is simpler than that of other data: a program has to be able to show
// it.
form_schema = (key : String, shape : schemas.Shape) -> Json {
	members = schemas.members(shape)
		|> (#Some(members)) { members }
		 & (#None()) { panic("mcp.form: the form '" <> key <> "' has to be a record.") }
	properties = arrays.map(members, ((name : String, member_shape : schemas.Shape)) -> (String, Json) {
		(name, field_schema("'" <> name <> "' of the form '" <> key <> "'", member_shape))
	})
	required = arrays.filter(members, ((_, member_shape)) { not(schemas.is_omissible(member_shape)) })
	json.object(
		type       = "object",
		properties = maps.from_array(properties),
		required   = arrays.map(required, ((name, _)) { name }),
	)
}

field_schema = (place : String, shape : schemas.Shape) -> Json {
	wrong = () { panic("mcp.form: " <> place <> " has to be a text, a number, a boolean, a choice, or an array of choices.") }
	shape
	|> (schemas.#Named(shape = inner, ..)) { field_schema(place, inner) }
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
	mapping.schema_of(schemas.#Noted(schemas.#Anything(), note))
	|> (members : #Map[String, Json]) { members }
	 & (_) { maps.empty() }
}

// ---- What the lists say ----

base_entry = (name : String, title : String, about : rpc.#About) -> #Map[String, Json] {
	base = json.object(name = name)
	titled = @if(title == "", base, maps.insert(base, "title", title))
	@if(about.summary == "", titled, maps.insert(titled, "description", about.summary))
}

tool_entry = (tool : #Tool, input : Json) -> #Map[String, Json] {
	about = tool.about
	output = @if(about.kind == "subscription", schemas.#Sequence(about.output), about.output)
	entry = base_entry(about.name, tool.title, about)
		|> maps.insert("inputSchema", input)
		|> maps.insert("annotations", json.object(
			("readOnlyHint", tool.reads_only),
			("destructiveHint", tool.destructive),
			("idempotentHint", tool.idempotent),
			("openWorldHint", tool.is_open_world),
		))
	@if(mapping.is_data(about), maps.insert(entry, "outputSchema", mapping.schema_of(mapping.unnamed(output))), entry)
}

resource_entry = (resource : #Resource) -> #Map[String, Json] {
	entry = base_entry(resource.about.name, resource.title, resource.about)
		|> maps.insert("mimeType", media_type_of(resource))
	maps.insert(entry, @if(arrays.is_empty(mapping.names_in(resource.uri)), "uri", "uriTemplate"), resource.uri)
}

media_type_of = (resource : #Resource) -> String {
	usual = mapping.kind_of(resource.about.output).0
		|> ("text") { "text/plain" }
		 & (_ : "bytes" | "contents") { "application/octet-stream" }
		 & (_ : "nothing" | "messages" | "data") { "application/json" }
	@if(resource.media_type == "", usual, resource.media_type)
}

prompt_entry = (prompt : #Prompt) -> #Map[String, Json] {
	members = schemas.members(prompt.about.input) |> options.default_value(arrays.of())
	entry = base_entry(prompt.about.name, prompt.title, prompt.about)
	arguments = arrays.map(members, ((name : String, shape : schemas.Shape)) -> Json {
		argument = json.object(name = name, required = not(schemas.is_omissible(shape)))
		json.get(mapping.schema_of(shape), "description")
		|> (#Some(description)) { maps.insert(argument, "description", description) }
		 & (#None()) { argument }
	})
	@if(arrays.is_empty(members), entry, maps.insert(entry, "arguments", arguments))
}

// input_from returns the input whose members were written as these texts.
input_from = (shape : schemas.Shape, texts : #Map[String, String]) -> Json {
	shapes = schemas.members(shape) |> options.default_value(arrays.of())
	maps.from_array(arrays.map(maps.to_array(texts), ((name : String, text : String)) -> (String, Json) {
		value = arrays.find(shapes, ((member, _)) { member == name })
			|> (#Some((_, member_shape))) { schemas.from_text(member_shape, text) }
			 & (#None()) { text }
		(name, value)
	}))
}

// ---- What a server has prepared ----

// Offered is a feature with its entry in a list, and what answers it.
Offered = [N, A](feature = A, entry = #Map[String, Json], handler = rpc.#Handler[(..N)])

// Offer is what a server has prepared.
Offer = [N](
	server    = #Server[(..N)],
	tools     = Array[Offered[(..N), #Tool]],
	resources = Array[Offered[(..N), #Resource]],
	templates = Array[Offered[(..N), #Resource]],
	prompts   = Array[Offered[(..N), #Prompt]],
	secret    = Bytes | String,
)

// offer_of returns what a server offers: its features with their handlers. It panics for a description that cannot be
// right; 'function' is what serves, which the message of the panic names.
offer_of = [N](server : #Server[(..N)], function : String) <- (_ : #Random) -> Offer[(..N)] {
	known = rpc.by_name(server.handlers)
	wrong = (message : String) { panic(function <> ": " <> message) }
	handler_of = (about : rpc.#About) -> rpc.#Handler[(..N)] {
		maps.get(known, about.name)
		|> (#Some(handler)) { handler }
		 & (#None()) { wrong("nothing handles '" <> about.name <> "'.") }
	}
	about_of = (feature : Feature) -> rpc.#About { feature.about }
	described = arrays.map(server.features, (feature : Feature) -> String { about_of(feature).name })
	others = arrays.filter(server.handlers, (handler) { not(arrays.contains(described, handler.about.name)) })
	features = arrays.append(server.features, arrays.map(others, (handler : rpc.#Handler[(..N)]) -> Feature {
		usual_tool(handler.about)
	}))
	tools = arrays.choose(features, (tool : #Tool) -> Option[Offered[(..N), #Tool]] {
		about = tool.about
		@if(
			regex.is_match(about.name, "^[A-Za-z0-9_.-]{1,128}$"),
			(),
			wrong("'" <> about.name <> "' cannot be the name of a tool, which has at most 128 letters, digits, '_', '-', and '.'."),
		)
		#Some((feature = tool, entry = tool_entry(tool, mapping.arguments_schema(about)), handler = handler_of(about)))
	} & (_ : #Resource | #Prompt) { #None() })
	resources = arrays.choose(features, (resource : #Resource) -> Option[Offered[(..N), #Resource]] {
		about = resource.about
		members = schemas.members(about.input)
			|> (#Some(members)) { arrays.map(members, ((name, _)) { name }) }
			 & (#None()) { wrong("the input of the resource '" <> about.name <> "' has to be a record, whose members are in its address.") }
		names = mapping.names_in(resource.uri)
		@if(mapping.is_address(resource.uri), (), wrong("'" <> resource.uri <> "' has a brace that is not around a name."))
		@if(
			arrays.sort(names) == arrays.sort(members),
			(),
			wrong("the names in '" <> resource.uri <> "' have to be the members of the input of '" <> about.name <> "'."),
		)
		#Some((feature = resource, entry = resource_entry(resource), handler = handler_of(about)))
	} & (_ : #Tool | #Prompt) { #None() })
	prompts = arrays.choose(features, (prompt : #Prompt) -> Option[Offered[(..N), #Prompt]] {
		about = prompt.about
		@if(options.is_some(schemas.members(about.input)), (), wrong("the input of the prompt '" <> about.name <> "' has to be a record."))
		@if(
			arrays.contains(arrays.of("text", "messages"), mapping.kind_of(about.output).0),
			(),
			wrong("the output of the prompt '" <> about.name <> "' has to be a text, or messages."),
		)
		#Some((feature = prompt, entry = prompt_entry(prompt), handler = handler_of(about)))
	} & (_ : #Tool | #Resource) { #None() })
	has_names = (offered : Offered[(..N), #Resource]) -> Bool { arrays.length(mapping.names_in(offered.feature.uri)) > 0 }
	(
		server    = server,
		tools     = tools,
		resources = arrays.filter(resources, (offered : Offered[(..N), #Resource]) -> Bool { not(has_names(offered)) }),
		templates = arrays.filter(resources, has_names),
		prompts   = prompts,
		secret    = @if(server.secret == "", random.bytes(32), server.secret),
	)
}

entries = [N, A](offered : Array[Offered[(..N), A]]) -> Json {
	arrays.map(offered, (one : Offered[(..N), A]) -> Json { one.entry })
}

by_name = [N, A](offered : Array[Offered[(..N), A]], name : Option[String]) -> Option[Offered[(..N), A]] {
	arrays.find(offered, (one : Offered[(..N), A]) -> Bool {
		options.map(name, (text : String) -> Json { text }) == maps.get(one.entry, "name")
	})
}

// capabilities returns what the server can do, which follows from what it offers. 'old' is whether the client follows a
// revision that begins with 'initialize'.
capabilities = [N](offer : Offer[(..N)], old : Bool) -> Json {
	listens = @if(options.is_some(offer.server.changes) && not(old), json.object(("subscribe", #True()), ("listChanged", #True())), json.object())
	has_resources = arrays.length(offer.resources) + arrays.length(offer.templates) > 0
	declared = arrays.of(
		("tools", arrays.length(offer.tools) > 0, json.object()),
		("resources", has_resources, listens),
		("prompts", arrays.length(offer.prompts) > 0, json.object()),
		("completions", arrays.length(offer.prompts) + arrays.length(offer.templates) > 0, json.object()),
	)
	arrays.choose(declared, ((name : String, is_offered : Bool, value : Json)) -> Option[(String, Json)] {
		@if(is_offered, #Some((name, value)), #None())
	})
	|> maps.from_array
}

// ---- Answers ----

// #Refused is an answer that is an error: the code and the text of the protocol, with data, and the status that HTTP
// has for it.
#Refused = (code = Int, message = String, detail = Option[Json], status = Int)

refuse = (code : Int, message : String, detail : Option[Json] = #None(), status : Int = 200) {
	raise(#Refused(code = code, message = message, detail = detail, status = status))
}

// refuse_unknown refuses a request for what is not here. The protocol has no code of its own for that, so the data has
// the error that other protocols send.
refuse_unknown = (what : String, name : Option[String]) {
	message = "Unknown " <> what <> ": " <> options.default_value(name, "")
	refuse(wire.invalid_params, message, #Some(json.object(error = peers.error_object(wire.method_not_found, message))))
}

refused_message = (id : Json, #Refused(code, message, detail, ..)) -> Json { peers.error(id, code, message, detail) }

// #Unanswered has the questions without an answer, and the answers that the handler has used until it asked them.
#Unanswered = (questions = Array[Asked], used = #Map[String, Json])

// Asking is a request, after what each one has to say has been checked. 'token' is where its progress goes, 'old' is
// whether it follows a revision that begins with 'initialize', and 'arrived' is when it came.
Asking = (
	id           = Json,
	method       = String,
	params       = Json,
	capabilities = #Map[String, Json],
	token        = Option[Json],
	old          = Bool,
	arrived      = Int,
)

// Work is what a request does once it has been found to be right. It passes notifications to its argument, and returns
// the result.
Work = [N]((String, Json) -> ()) <- (..N, #Fail[#Refused]) -> Json

// version_of returns the version of the protocol that a request names, which those of the older revisions do not.
version_of = (call : peers.#Call) -> Option[String] {
	options.flat_map(call.params, (params : Json) -> Option[Json] { json.get(params, "_meta") })
	|> options.flat_map((metadata : Json) -> Option[String] { wire.text(metadata, wire.meta("protocolVersion")) })
}

// read_call returns what a call says about itself. One that lacks something is refused.
read_call = (call : peers.#Call, old : Bool, arrived : Int) -> Asking {
	refuse_params = (message : String) { refuse(wire.invalid_params, message, status = 400) }
	id = call.id
		|> (#Some(written : String | Int)) -> Json { written }
		 & (_) -> Json { refuse(wire.invalid_request, "The id has to be a string or an integer.", status = 400) }
	params = options.default_value(call.params, json.object())
	metadata = json.get(params, "_meta") |> options.default_value(json.object())
	capabilities = json.get(metadata, wire.meta("clientCapabilities"))
		|> (#Some(declared : #Map[String, Json])) { declared }
		 & (_) { @if(old, maps.empty(), refuse_params("'_meta' has to have '" <> wire.meta("clientCapabilities") <> "'.")) }
	version = options.default_with(version_of(call), () {
		@if(old, wire.revision, refuse_params("'_meta' has to have '" <> wire.meta("protocolVersion") <> "'."))
	})
	@if(version == wire.revision, (), refuse(
		wire.unsupported_version,
		"Unsupported protocol version",
		#Some(json.object(supported = arrays.of(wire.revision), requested = version)),
		status = 400,
	))
	(
		id           = id,
		method       = call.method,
		params       = params,
		capabilities = capabilities,
		token        = json.get(metadata, "progressToken"),
		old          = old,
		arrived      = arrived,
	)
}

// complete returns a result with what every result says.
complete = [N](offer : Offer[(..N)], members : Json) -> Json {
	server = offer.server
	usual = json.object(
		("resultType", "complete"),
		("_meta", json.object((wire.meta("serverInfo"), json.object(name = server.name, version = server.version)))),
	)
	members |> (object : #Map[String, Json]) { maps.union(usual, object) } & (other) { other }
}

// kept returns a result that a client can keep, for itself only.
kept = [N](offer : Offer[(..N)], members : Json, fresh_for : time.#Duration) -> Json {
	hints = json.object(("ttlMs", fresh_for.milliseconds), ("cacheScope", "private"))
	complete(offer, members |> (object : #Map[String, Json]) { maps.union(hints, object) } & (other) { other })
}

// begin returns what a request does, and refuses one that asks for nothing that is here. 'check' looks at the arguments
// of a tool, whose schema is its first argument.
begin = [N](
	offer  : Offer[(..N, #Client)],
	asking : Asking,
	check  : (Json, Json) <- (#Fail[#Refused]) -> (),
) -> Work[(..N)] {
	refuse_method = () { refuse(wire.method_not_found, "Method not found", status = @if(asking.old, 200, 404)) }
	require = (capability : String) {
		@if(options.is_some(json.get(capabilities(offer, asking.old), capability)), (), refuse_method())
	}
	ready = (result : Json) -> Work[(..N)] { (_ : (String, Json) -> ()) -> Json { result } }
	listed = (feature : String, name : String, offered : Json) -> Work[(..N)] {
		require(feature)
		// All of a list is one page, so no page has a cursor to another.
		@if(options.is_some(json.get(asking.params, "cursor")), refuse(wire.invalid_params, "There is no such cursor."), ())
		ready(kept(offer, json.object((name, offered)), offer.server.fresh_for))
	}
	asking.method
	|> ("tools/list") { listed("tools", "tools", entries(offer.tools)) }
	 & ("resources/list") { listed("resources", "resources", entries(offer.resources)) }
	 & ("resources/templates/list") { listed("resources", "resourceTemplates", entries(offer.templates)) }
	 & ("prompts/list") { listed("prompts", "prompts", entries(offer.prompts)) }
	 & ("tools/call") {
		require("tools")
		call_tool(offer, asking, check)
	 }
	 & ("resources/read") {
		require("resources")
		read_resource(offer, asking)
	 }
	 & ("prompts/get") {
		require("prompts")
		get_prompt(offer, asking)
	 }
	 & ("completion/complete") {
		require("completions")
		suggest(offer, asking)
	 }
	 & ("server/discover") { @if(asking.old, refuse_method(), ready(discovered(offer))) }
	 & ("subscriptions/listen") {
		offer.server.changes
		|> (#Some(changes)) { @if(asking.old, refuse_method(), listen(offer, asking, changes)) }
		 & (#None()) { refuse_method() }
	 }
	 & ("ping") { @if(asking.old, ready(json.object()), refuse_method()) }
	 & ("initialize") { @if(asking.old, ready(initialized(offer, asking.params)), refuse_method()) }
	 & (_) { refuse_method() }
}

discovered = [N](offer : Offer[(..N)]) -> Json {
	members = json.object(("supportedVersions", arrays.of(wire.revision)), ("capabilities", capabilities(offer, old = #False())))
	kept(offer, instructed(offer, members), offer.server.fresh_for)
}

// initialized returns the answer to a client of an older revision, which begins with 'initialize'.
initialized = [N](offer : Offer[(..N)], params : Json) -> Json {
	server = offer.server
	version = wire.text(params, "protocolVersion")
		|> options.filter((version : String) -> Bool { arrays.contains(wire.older_revisions, version) })
		|> options.default_value(arrays.at(wire.older_revisions, 0))
	instructed(offer, json.object(
		("protocolVersion", version),
		("capabilities", capabilities(offer, old = #True())),
		("serverInfo", json.object(name = server.name, version = server.version)),
	))
}

instructed = [N](offer : Offer[(..N)], members : #Map[String, Json]) -> Json {
	@if(offer.server.instructions == "", members, maps.insert(members, "instructions", offer.server.instructions))
}

// ---- Tools ----

text_block = (text : String) -> Json { json.object(type = "text", text = text) }

// blocks returns what an output is to a reader, as the blocks of a result.
blocks = (shape : schemas.Shape, output : Json) -> Array[Json] {
	mapping.kind_of(shape)
	|> (("nothing", _)) { arrays.of() }
	 & (("contents", many)) { arrays.map(mapping.contents_in(output, many), contents.write) }
	 & (("text", _)) { arrays.of(text_block(schemas.to_text(output))) }
	 & ((_ : "bytes" | "messages" | "data", _)) { arrays.of(text_block(json.stringify(output))) }
}

call_tool = [N](
	offer  : Offer[(..N, #Client)],
	asking : Asking,
	check  : (Json, Json) <- (#Fail[#Refused]) -> (),
) -> Work[(..N)] {
	name = wire.text(asking.params, "name")
	offered = by_name(offer.tools, name) |> options.default_with(() { refuse_unknown("tool", name) })
	about = offered.feature.about
	arguments = json.get(asking.params, "arguments") |> options.default_value(json.object())
	check(maps.get(offered.entry, "inputSchema") |> options.default_value(json.#Null()), arguments)
	input = mapping.input_of(about, arguments)
	streams = about.kind == "subscription"
	(notify : (String, Json) -> ()) -> Json {
		// A model can correct what it has asked for if it reads what is wrong with it.
		failure = (text : String, error : Json) -> Json {
			result = complete(offer, json.object(("content", arrays.of(text_block(text))), ("isError", #True())))
			with_error(result, error)
		}
		catch(() { offered.handler.accept(input) })
		|> (#Error(schemas.#Invalid(issues))) { failure(schemas.report(issues), peers.invalid(issues)) }
		 & (#Ok(work)) {
			items = queues.unbounded[Json]()
			states.cell(0, (_ : () -> Int, _ : (Int) -> (), change : ((Int) -> Int) -> Int) -> Json {
				received = (item : Json) {
					items.offer(item)
					@if(streams, tell_progress(asking, notify, json.object(
						progress = change((count : Int) -> Int { count + 1 }),
						message  = @if(mapping.kind_of(about.output).0 == "text", schemas.to_text(item), json.stringify(item)),
					)), ())
				}
				failed = (rpc.#Failed(error, status, message)) -> Json {
					failure(message, peers.error_object(status, message, #Some(error)))
				}
				perform(offer, asking, notify, work, received, failed, () -> Json {
					items.close()
					data = queues.drain(items)
					shown = json.object(content = arrays.flat_map(data, (item : Json) -> Array[Json] { blocks(about.output, item) }))
					result = @if(streams, data, arrays.get(data, 0) |> options.default_value(json.#Null()))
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
		metadata = maps.get(members, "_meta") |> (#Some(object : #Map[String, Json])) { object } & (_) { maps.empty() }
		maps.insert(members, "_meta", maps.insert(metadata, wire.error_member, error))
	}
	 & (other) { other }
}

tell_progress = (asking : Asking, notify : (String, Json) -> (), progress : #Map[String, Json]) -> () {
	asking.token
	|> (#Some(token)) { notify("notifications/progress", maps.insert(progress, "progressToken", token)) }
	 & (#None()) { () }
}

// ---- Questions ----

// patience is how long a person can take to answer.
patience = time.hours(1)

// perform runs what answers a request, with the program at the other end as '#Client'. The result is what 'done' or
// 'failed' makes, or, if there is a question without an answer, a request for it.
perform = [N](
	offer  : Offer[(..N, #Client)],
	asking : Asking,
	notify : (String, Json) -> (),
	work   : ((Json) -> ()) <- (..N, #Client, #Fail[rpc.#Failed]) -> (),
	action : (Json) -> (),
	failed : (rpc.#Failed) <- (#Fail[#Refused]) -> Json,
	done   : () -> Json,
) -> Json {
	known = answers_of(offer, asking)
	ended = catch(() <- (fail : #Fail[#Unanswered | #Refused]) {
		Used = #Map[String, Json]
		states.cell(maps.empty(), (_ : () -> Used, _ : (Used) -> (), change : ((Used) -> Used) -> Used) {
			client = #Client(
				capabilities = asking.capabilities,
				answers = (questions : Array[Asked]) -> Array[Json] {
					lacking = arrays.filter(questions, (question : Asked) -> Bool { not(is_able(asking.capabilities, question.needs)) })
					@if(arrays.is_empty(lacking), (), fail.raise(incapable(lacking)))
					answered = arrays.map(questions, (question : Asked) -> (Asked, Option[Json]) {
						(question, options.filter(maps.get(known, question.key), question.accepts))
					})
					used = change((before : Used) -> Used {
						arrays.fold(answered, before, (used : Used, (question : Asked, answer : Option[Json])) -> Used {
							answer |> (#Some(value)) { maps.insert(used, question.key, value) } & (#None()) { used }
						})
					})
					unanswered = arrays.filter(answered, ((_, answer)) { options.is_none(answer) })
					@if(arrays.is_empty(unanswered), (), fail.raise(#Unanswered(
						questions = arrays.map(unanswered, ((question, _)) { question }),
						used      = used,
					)))
					arrays.choose(answered, ((_, answer)) { answer })
				},
				report = (progress : #Map[String, Json]) { tell_progress(asking, notify, progress) },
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
	required = arrays.fold(lacking, maps.empty(), (required : #Map[String, Json], question : Asked) -> #Map[String, Json] {
		(capability, member) = question.needs
		members = maps.get(required, capability) |> (#Some(declared : #Map[String, Json])) { declared } & (_) { maps.empty() }
		maps.insert(required, capability, @if(member == "", members, maps.insert(members, member, json.object())))
	})
	names = strings.join(maps.keys(required), ", ")
	#Refused(
		code    = wire.missing_capability,
		message = "This needs what the client cannot do: " <> names <> ".",
		detail  = #Some(json.object(("requiredCapabilities", required))),
		status  = 400,
	)
}

// answers_of returns the answers that a request brings: those that it has just been asked for, and those from before.
answers_of = [N](offer : Offer[(..N)], asking : Asking) -> #Map[String, Json] {
	earlier = json.get(asking.params, "requestState")
		|> (#None()) { maps.empty() }
		 & (#Some(state : String)) { opened(offer, asking, state) }
		 & (_) { refuse(wire.invalid_params, "'requestState' has to be a string.", status = 400) }
	json.get(asking.params, "inputResponses")
	|> (#None()) { earlier }
	 & (#Some(responses : #Map[String, Json])) { maps.union(earlier, responses) }
	 & (_) { refuse(wire.invalid_params, "'inputResponses' has to be an object.", status = 400) }
}

// sealed returns answers as a text that only this server can make, for this request and for as long as a person can
// take.
sealed = [N](offer : Offer[(..N)], asking : Asking, used : #Map[String, Json]) -> String {
	text = json.stringify(json.object(
		answers = used,
		expires = asking.arrived + patience.milliseconds,
		request = digest_of(asking),
	))
	encoded = encoding.to_base64_url(encoding.to_utf8(text))
	encoded <> "." <> encoding.to_base64_url(hashes.hmac_sha256(encoded, offer.secret))
}

// opened returns the answers of a sealed text. It refuses one of another server or of another request, and one that has
// expired.
opened = [N](offer : Offer[(..N)], asking : Asking, state : String) -> #Map[String, Json] {
	refuse_state = (message : String) { refuse(wire.invalid_params, message, status = 400) }
	parts = strings.split(state, ".")
	encoded = arrays.at(parts, 0)
	signature = options.flat_map(arrays.get(parts, 1), encoding.from_base64_url) |> options.default_value(bytes.empty())
	@if(
		arrays.length(parts) == 2 && hashes.is_same(signature, hashes.hmac_sha256(encoded, offer.secret)),
		(),
		refuse_state("The requestState is not one of this server."),
	)
	data = options.flat_map(encoding.from_base64_url(encoded), encoding.from_utf8)
		|> (#Some(text)) {
			catch(() { json.parse(text) })
			|> (#Ok(value)) { value }
			 & (#Error(json.#InvalidJson(..))) { refuse_state("The requestState cannot be read.") }
		}
		 & (#None()) { refuse_state("The requestState cannot be read.") }
	@if(json.get(data, "request") == #Some(digest_of(asking)), (), refuse_state("The requestState is one of another request."))
	json.get(data, "expires")
	|> (#Some(expiry : Int)) { @if(asking.arrived <= expiry, (), refuse_state("The requestState has expired.")) }
	 & (_) { refuse_state("The requestState cannot be read.") }
	json.get(data, "answers") |> (#Some(answers : #Map[String, Json])) { answers } & (_) { maps.empty() }
}

// digest_of returns what tells a request from others: all of it but what changes when it is repeated.
digest_of = (asking : Asking) -> String {
	params = asking.params
		|> (members : #Map[String, Json]) { arrays.fold(arrays.of("_meta", "inputResponses", "requestState"), members, maps.remove) }
		 & (_) { maps.empty() }
	encoding.to_hex(hashes.sha256(json.stringify(json.object(method = asking.method, params = params))))
}

// ---- Resources ----

read_resource = [N](offer : Offer[(..N, #Client)], asking : Asking) -> Work[(..N)] {
	uri = wire.text(asking.params, "uri")
		|> options.default_with(() { refuse(wire.invalid_params, "'uri' has to be a string.", status = 400) })
	refuse_missing = (message : String, more : Array[(String, Json)]) {
		data = maps.from_array(arrays.append(arrays.of[(String, Json)](("uri", uri)), more))
		refuse(wire.invalid_params, message, #Some(data))
	}
	Fitting = (Offered[(..N, #Client), #Resource], #Map[String, String])
	candidates = arrays.append(offer.resources, offer.templates)
	fitting = arrays.choose(candidates, (offered : Offered[(..N, #Client), #Resource]) -> Option[Fitting] {
		options.map(mapping.members_in(offered.feature.uri, uri), (texts : #Map[String, String]) -> Fitting { (offered, texts) })
	})
	(offered, texts) = arrays.get(fitting, 0)
		|> options.default_with(() { refuse_missing("Resource not found", arrays.of()) })
	resource = offered.feature
	work = catch(() { offered.handler.accept(input_from(resource.about.input, texts)) })
		|> (#Ok(work)) { work }
		 & (#Error(schemas.#Invalid(issues))) { refuse_missing("Resource not found: " <> schemas.report(issues), arrays.of()) }
	(notify : (String, Json) -> ()) -> Json {
		states.cell(json.#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> Json {
			failed = (rpc.#Failed(error, status, message)) -> Json {
				@if(
					status == 404,
					refuse_missing(message, arrays.of(("error", peers.error_object(status, message, #Some(error))))),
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
		arrays.map(mapping.contents_in(output, many), (block : Content) -> Json {
			block
			|> (itself : #File | #Blob) { contents.written_resource(itself) }
			 & (#Text(text)) { contents.written_resource(#File(uri = uri, text = text, media_type = "text/plain")) }
			 & (#Image(data, media_type)) { contents.written_resource(#Blob(uri = uri, data = data, media_type = media_type)) }
			 & (#Audio(data, media_type)) { contents.written_resource(#Blob(uri = uri, data = data, media_type = media_type)) }
			 & (_ : #Link) { panic("mcp.resource: the content of a resource cannot be a link.") }
		})
	 }
	 & ((_ : "nothing" | "messages" | "data", _)) { file(json.stringify(output)) }
}

// ---- Prompts ----

texts_in = (value : Option[Json]) -> #Map[String, String] {
	refuse_arguments = () { refuse(wire.invalid_params, "The arguments have to be an object of strings.", status = 400) }
	value
	|> (#None()) { maps.empty() }
	 & (#Some(members : #Map[String, Json])) {
		maps.map(members, (member : Json) -> String { member |> (text : String) { text } & (_) { refuse_arguments() } })
	 }
	 & (_) { refuse_arguments() }
}

get_prompt = [N](offer : Offer[(..N, #Client)], asking : Asking) -> Work[(..N)] {
	name = wire.text(asking.params, "name")
	offered = by_name(offer.prompts, name) |> options.default_with(() { refuse_unknown("prompt", name) })
	about = offered.feature.about
	texts = texts_in(json.get(asking.params, "arguments"))
	work = catch(() { offered.handler.accept(input_from(about.input, texts)) })
		|> (#Ok(work)) { work }
		 & (#Error(schemas.#Invalid(issues))) {
			refuse(wire.invalid_params, schemas.report(issues), #Some(peers.issues_data(issues)))
		 }
	(notify : (String, Json) -> ()) -> Json {
		states.cell(json.#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> Json {
			failed = (rpc.#Failed(error, status, message)) -> Json { refuse(status, message, #Some(error)) }
			perform(offer, asking, notify, work, write, failed, () -> Json {
				result = json.object(messages = prompt_messages(about.output, read()))
				complete(offer, @if(about.summary == "", result, maps.insert(result, "description", about.summary)))
			})
		})
	}
}

prompt_messages = (shape : schemas.Shape, output : Json) -> Array[Json] {
	message_of = (role : String, block : Json) -> Json { json.object(role = role, content = block) }
	(kind, many) = mapping.kind_of(shape)
	@if(
		kind == "text",
		arrays.of(message_of("user", text_block(schemas.to_text(output)))),
		@if(many, schemas.validate(schemas.array(message), output), results.map(schemas.validate(message, output), arrays.of[#Message]))
		|> (#Ok(messages)) {
			arrays.map(messages, (message : #Message) -> Json { message_of(message.role, contents.write(message.content)) })
		}
		 & (#Error(issues)) { panic("mcp.prompt: " <> schemas.report(issues)) },
	)
}

// ---- Completions ----

// most_suggestions is the most suggestions that an answer can have.
most_suggestions = 100

suggest = [N](offer : Offer[(..N, #Client)], asking : Asking) -> Work[(..N)] {
	refuse_params = (message : String) { refuse(wire.invalid_params, message, status = 400) }
	part = (name : String) -> Json { json.get(asking.params, name) |> options.default_value(json.#Null()) }
	reference = part("ref")
	about = wire.text(reference, "type")
		|> (#Some("ref/prompt")) {
			options.map(by_name(offer.prompts, wire.text(reference, "name")), (one : Offered[(..N, #Client), #Prompt]) -> rpc.#About { one.feature.about })
		}
		 & (#Some("ref/resource")) {
			arrays.find(offer.templates, (one : Offered[(..N, #Client), #Resource]) -> Bool { #Some(one.feature.uri) == wire.text(reference, "uri") })
			|> options.map((one : Offered[(..N, #Client), #Resource]) -> rpc.#About { one.feature.about })
		 }
		 & (_) { #None() }
	(name, start) = (wire.text(part("argument"), "name"), wire.text(part("argument"), "value"))
		|> ((#Some(name), #Some(start))) { (name, start) }
		 & (_) { refuse_params("'argument' has to have a name and a value.") }
	known = texts_in(json.get(part("context"), "arguments"))
	shape = options.flat_map(about, (about : rpc.#About) -> Option[schemas.Shape] {
		arrays.find(options.default_value(schemas.members(about.input), arrays.of()), ((member : String, _ : schemas.Shape)) -> Bool { member == name })
		|> options.map(((_, member_shape)) { member_shape })
	}) |> options.default_with(() { refuse_params("Nothing has the argument '" <> name <> "'.") })
	completion = arrays.find(offer.server.completions, (one : #Completion[(..N, #Client)]) -> Bool {
		one.member == name && #Some(one.procedure) == options.map(about, (about : rpc.#About) -> String { about.name })
	})
	(_ : (String, Json) -> ()) -> Json {
		suggestions = completion
			|> (#Some(completion)) { completion.suggest(start, known) <- (no_client) }
			 & (#None()) { choices_of(shape, start) }
		count = arrays.length(suggestions)
		complete(offer, json.object(completion = json.object(
			("values", arrays.take(suggestions, most_suggestions)),
			("total", count),
			("hasMore", count > most_suggestions),
		)))
	}
}

// choices_of returns what a member can be, if its schema says so, of which only what begins with 'start'.
choices_of = (shape : schemas.Shape, start : String) -> Array[String] {
	schemas.plain(shape)
	|> (schemas.#Choice(values)) { arrays.map(values, schemas.to_text) }
	 & (schemas.#Boolean()) { arrays.of("true", "false") }
	 & (schemas.#Nullable(inner)) { choices_of(inner, start) }
	 & (_) { arrays.of() }
	|> arrays.filter((text : String) -> Bool { strings.starts_with(text, start) })
}

// ---- Changes ----

// listen returns what tells the client what changes, until it does not want to know any more, or the topic is closed.
listen = [N](offer : Offer[(..N, #Client)], asking : Asking, changes : topics.#Topic[Change]) -> Work[(..N)] {
	requested = json.get(asking.params, "notifications")
		|> (#Some(object : #Map[String, Json])) { object }
		 & (_) { refuse(wire.invalid_params, "'notifications' has to be an object.", status = 400) }
	lists_changes = maps.get(requested, "resourcesListChanged") == #Some(#True())
	uris = maps.get(requested, "resourceSubscriptions") |> (#Some(items : Array[Json])) { items } & (_) { arrays.of() }
	honored = maps.filter(requested, (name : String, _ : Json) -> Bool {
		lists_changes && name == "resourcesListChanged" || name == "resourceSubscriptions"
	})
	metadata = json.object((wire.meta("subscriptionId"), asking.id))
	(notify : (String, Json) -> ()) -> Json {
		scopes.run(() {
			arrived = changes.subscribe()
			notify("notifications/subscriptions/acknowledged", json.object(("_meta", metadata), notifications = honored))
			queues.each(arrived, (#ResourceUpdated(uri)) {
				@if(
					arrays.contains(uris, uri),
					notify("notifications/resources/updated", json.object(("_meta", metadata), uri = uri)),
					(),
				)
			} & (#ResourcesChanged()) {
				@if(lists_changes, notify("notifications/resources/list_changed", json.object(("_meta", metadata))), ())
			})
		})
		complete(offer, json.object(("_meta", metadata)))
	}
}

// ---- HTTP ----

// handler returns the handler of HTTP that answers at the address of the server, such as "/mcp". A page of a browser
// can only use it if it comes from this computer, or from one of 'origins', such as "https://example.com": otherwise
// any page that someone opens could reach a server on their computer. It panics for a description that cannot be right,
// such as a resource whose address does not name the members of its input.
handler = [N](
	server  : #Server[(..N, #Client, rpc.#Caller)],
	origins : Array[String] = arrays.of(),
) <- (clock : #Clock, _ : #Random) -> http.Handler[(..N)] {
	offer = offer_of(server, "mcp.handler")
	respond = (request : #Request) -> #Response {
		@if(is_trusted(request, origins), (), raise(http.text("Forbidden", status = 403)))
		value = peers.posted(request)
		invalid = (id : Json) -> #Response {
			http.json(peers.error(id, wire.invalid_request, "Invalid Request"), status = 400)
		}
		@if(peers.is_batch(value), raise(invalid(json.#Null())), ())
		arrays.at(peers.read(value), 0)
		|> (peers.#Call(id = #None(), ..)) { http.empty(202) }
		 & (other : peers.#Answer | peers.#Wrong) { invalid(other.id) }
		 & (call : peers.#Call) {
			refusal = (refused : #Refused) -> #Response {
				http.json(refused_message(options.default_value(call.id, json.#Null()), refused), status = refused.status)
			}
			catch(() {
				old = is_old(request, call)
				@if(old, (), check_version(request, call))
				asking = read_call(call, old, clock.now())
				@if(old, (), check_headers(request, asking))
				(asking, begin(offer, asking, (schema : Json, arguments : Json) { @if(old, (), check_arguments(request, schema, arguments)) }))
			})
			|> (#Error(error)) { refusal(error) }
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
					 & (#Error(error)) { refusal(error) },
				)
			 }
		 }
	}
	(request : #Request) -> #Response { respond(request) <- (rpc.#Caller(headers = request.headers)) }
}

is_trusted = (request : #Request, origins : Array[String]) -> Bool {
	http.header(request, "Origin")
	|> (#None()) { #True() }
	 & (#Some(origin)) {
		arrays.contains(origins, origin) || regex.is_match(origin, "^https?://(localhost|127\\.0\\.0\\.1|\\[::1\\])(:[0-9]+)?$")
	 }
}

// is_old reports whether a request follows an older revision, which does not name the version in the request itself.
is_old = (request : #Request, call : peers.#Call) -> Bool {
	header = http.header(request, "MCP-Protocol-Version")
	options.is_none(version_of(call)) && options.default_value(
		options.map(header, (version : String) -> Bool { arrays.contains(wire.older_revisions, version) }),
		#True(),
	)
}

// refuse_mismatch refuses a request whose header does not repeat what it says. The headers repeat parts of the request
// so that others can direct it without reading all of it; if the two differ, somebody has been deceived.
refuse_mismatch = (name : String) {
	refuse(wire.header_mismatch, "The header '" <> name <> "' has to repeat what the request says.", status = 400)
}

check_version = (request : #Request, call : peers.#Call) -> () {
	version = version_of(call)
	@if(options.is_none(version) || http.header(request, "MCP-Protocol-Version") == version, (), refuse_mismatch("MCP-Protocol-Version"))
}

check_headers = (request : #Request, asking : Asking) -> () {
	@if(http.header(request, "Mcp-Method") == #Some(asking.method), (), refuse_mismatch("Mcp-Method"))
	wire.name_of(asking.method, asking.params)
	|> (#None()) { () }
	 & (subject) {
		@if(options.flat_map(http.header(request, "Mcp-Name"), wire.header_text) == subject, (), refuse_mismatch("Mcp-Name"))
	 }
}

check_arguments = (request : #Request, schema : Json, arguments : Json) -> () {
	arrays.each(wire.repeated(schema, arguments), ((name : String, value : Option[Json])) {
		header = http.header(request, name)
		fits = (header, value)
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
		@if(fits, (), refuse_mismatch(name))
	})
}

// ---- Channels ----

answer_channel = [N](offer : Offer[(..N, #Client)], channel : peers.#Channel, concurrency : Int) <- (clock : #Clock) -> () {
	lasts = (method : String, params : Json) -> Bool {
		streams = by_name(offer.tools, wire.text(params, "name"))
			|> (#Some(one)) { one.feature.about.kind == "subscription" }
			 & (#None()) { #False() }
		method == "subscriptions/listen" || method == "tools/call" && streams
	}
	// Whether the other side has begun with 'initialize', as the older revisions do.
	states.cell(#False(), (has_begun : () -> Bool, begin_old : (Bool) -> (), _ : ((Bool) -> Bool) -> Bool) {
		answer = (call : peers.#Call, notify : (String, Json) -> ()) -> Option[Json] {
			unversioned = options.is_none(version_of(call))
			@if(unversioned && call.method == "initialize", begin_old(#True()), ())
			id = options.default_value(call.id, json.#Null())
			@if(
				options.is_none(call.id),
				#None(),
				catch(() {
					asking = read_call(call, unversioned && has_begun(), clock.now())
					begin(offer, asking, (_ : Json, _ : Json) { () })(notify)
				})
				|> (#Ok(result)) { #Some(peers.result(id, result)) }
				 & (#Error(refused)) { #Some(refused_message(id, refused)) },
			)
		}
		peers.converse(wire.dialect(lasts), answer, channel, concurrency, (_ : peers.#Peer, read : () -> (), finish : () -> ()) {
			read()
			finish()
		})
	})
}

// serve answers the requests that arrive on a channel until the other side closes it, at most 'concurrency' at the same
// time. Those that have arrived by then are still answered. It panics for a description that cannot be right, as
// 'handler' does.
serve = [N](
	server      : #Server[(..N, #Client)],
	channel     : peers.#Channel,
	concurrency : Int = 1024,
) <- (_ : #Clock, _ : #Random) -> () {
	answer_channel(offer_of(server, "mcp.serve"), channel, concurrency)
}

// stdio answers the requests on standard input, each on a line of its own, with lines on standard output, until the
// input ends. This is how a program starts a server on the same computer. What a handler prints would be taken for a
// message, so its console writes to standard error. It panics for a description that cannot be right, as 'handler'
// does.
stdio = [N](
	server      : #Server[(..N, #Client, #Console)],
	concurrency : Int = 1024,
) <- (console : #Console, _ : #Clock) -> () {
	offer = offer_of(server, "mcp.stdio")
	channel = peers.lines()
	answer_channel(offer, channel, concurrency) <- (#Console(..console, write = console.write_error))
}
