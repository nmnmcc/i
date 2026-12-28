// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What both sides of the Model Context Protocol have to agree on: names, codes, and the headers that repeat parts of a
// request.
//
// Not for other packages: import 'std/rpc/mcp'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/regex,
	(#None, #Some, Option) = std/options,
	std/rpc/json_rpc/peers,
)

(
	revision,
	older_revisions,
	meta,
	error_member,
	invalid_request,
	method_not_found,
	invalid_params,
	header_mismatch,
	missing_capability,
	unsupported_version,
	text,
	name_of,
	dialect,
	header_value,
	header_text,
	repeated,
)

// revision is the revision of the protocol, of which each request says that it follows it.
revision = "2026-07-28"

// older_revisions are the revisions that begin with 'initialize', from the latest one.
older_revisions = arrays.of("2025-11-25", "2025-06-18", "2025-03-26")

// meta returns the name of a member of '_meta' that the protocol defines.
meta = (name : String) -> String { "io.modelcontextprotocol/" <> name }

// error_member is the member of '_meta' in which a tool that failed has the error as data, next to the text for a
// reader.
error_member = "i.std/error"

// invalid_request is the code of JSON-RPC for a message that is not a request.
invalid_request = -32600

// method_not_found is the code of JSON-RPC for a method that is not there.
method_not_found = -32601

// invalid_params is the code of JSON-RPC for parameters that do not fit, which the protocol also uses for what is not
// there.
invalid_params = -32602

// header_mismatch is the code of the error for a header that does not repeat what a request says.
header_mismatch = -32020

// missing_capability is the code of the error for a request that needs what the client cannot do.
missing_capability = -32021

// unsupported_version is the code of the error for a revision of the protocol that the server does not know.
unsupported_version = -32022

// text returns a member of an object that is a text.
text = (value : Json, name : String) -> Option[String] {
	json.get(value, name) |> (#Some(member : String)) { #Some(member) } & (_) { #None() }
}

// name_of returns what the parameters of a request are about: the name of a tool or a prompt, or the address of a
// resource.
name_of = (method : String, params : Json) -> Option[String] {
	method
	|> (_ : "tools/call" | "prompts/get") { text(params, "name") }
	 & ("resources/read") { text(params, "uri") }
	 & (_) { #None() }
}

// dialect returns how calls end early, and which notifications belong to one: the progress of a call, whose token is
// its id, and what a subscription tells. 'lasts' reports whether a call of a method with these parameters is one that
// lasts.
dialect = (lasts : (String, Json) -> Bool) -> peers.#Dialect {
	peers.#Dialect(
		cancel    = "notifications/cancelled",
		cancelled = "requestId",
		belongs = (note) -> Option[Json] {
			params = options.default_value(note.params, json.#Null())
			tagged = options.flat_map(json.get(params, "_meta"), (metadata : Json) -> Option[Json] {
				json.get(metadata, meta("subscriptionId"))
			})
			@if(note.method == "notifications/progress", json.get(params, "progressToken"), tagged)
		},
		lasts = (call) -> Bool { lasts(call.method, options.default_value(call.params, json.#Null())) },
	)
}

// header_value returns the value of a header that stands for a text. What a header cannot have is written in Base64.
header_value = (value : String) -> String {
	@if(
		regex.is_match(value, "^[!-~]([ -~\\t]*[!-~])?$") && not(regex.is_match(value, "^=\\?base64\\?.*\\?=$")),
		value,
		"=?base64?" <> encoding.to_base64(encoding.to_utf8(value)) <> "?=",
	)
}

// header_text returns the text that the value of a header stands for, and '#None' if it is not written as it has to be.
header_text = (value : String) -> Option[String] {
	regex.find(value, "^=\\?base64\\?(.*)\\?=$")
	|> (#Some(match)) { options.flat_map(encoding.from_base64(arrays.at(match.groups, 0)), encoding.from_utf8) }
	 & (#None()) { @if(regex.is_match(value, "^[ -~\\t]*$"), #Some(value), #None()) }
}

// repeated returns the headers that repeat arguments of a tool, where the JSON Schema of its input asks for it with
// 'x-mcp-header', each with the value of the argument if there is one.
repeated = (schema : Json, arguments : Json) -> Array[(String, Option[Json])] {
	properties = json.get(schema, "properties")
		|> (#Some(object : #Map[String, Json])) { maps.to_array(object) }
		 & (_) { arrays.of() }
	arrays.flat_map(properties, ((name : String, property : Json)) -> Array[(String, Option[Json])] {
		value = json.get(arguments, name) |> (#Some(json.#Null())) { #None() } & (other) { other }
		headers = text(property, "x-mcp-header")
			|> (#Some(header)) { arrays.of(("Mcp-Param-" <> header, value)) }
			 & (#None()) { arrays.of() }
		arrays.append(headers, repeated(property, options.default_value(value, json.#Null())))
	})
}
