// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What both sides of the Model Context Protocol have to agree on: names, and the headers that repeat parts of a request.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/regex,
	(#None, #Some, Option) = std/options,
	(#Dialect) = std/rpc/json_rpc/peers,
)

(
	revision,
	older_revisions,
	meta,
	error_member,
	header_mismatch,
	text,
	name_of,
	dialect,
	header_value,
	header_text,
	repeated,
)

// The revision of the protocol, of which each request says that it follows it.
revision = "2026-07-28"

// The revisions that begin with 'initialize', from the latest one.
older_revisions = arrays.of("2025-11-25", "2025-06-18", "2025-03-26")

// The name of a member of '_meta' that the protocol defines.
meta = (name : String) -> String { "io.modelcontextprotocol/" <> name }

// The member of '_meta' in which a tool that failed has the error as data, next to the text for a reader.
error_member = "i.std/error"

// The code of the error for a header that does not repeat what a request says.
header_mismatch = -32020

// A member that is a text.
text = (value : Json, name : String) -> Option[String] {
	json.get(value, name) |> (#Some(found : String)) { #Some(found) } & (_) { #None() }
}

// What the parameters of a request are about: the name of a tool or a prompt, or the address of a resource.
name_of = (method : String, params : Json) -> Option[String] {
	method
	|> (_ : "tools/call" | "prompts/get") { text(params, "name") }
	 & ("resources/read") { text(params, "uri") }
	 & (_) { #None() }
}

// How calls end early, and which notifications belong to one: the progress of a call, whose token is its id, and what a
// subscription tells.
dialect = (lasts : (String, Json) -> Bool) -> #Dialect {
	#Dialect(
		cancel    = "notifications/cancelled",
		cancelled = "requestId",
		belongs = (note) -> Option[Json] {
			params = options.default_value(note.params, #Null())
			tagged = options.flat_map(json.get(params, "_meta"), (found : Json) -> Option[Json] { json.get(found, meta("subscriptionId")) })
			@if(note.method == "notifications/progress", json.get(params, "progressToken"), tagged)
		},
		lasts = (call) -> Bool { lasts(call.method, options.default_value(call.params, #Null())) },
	)
}

// The value of a header that stands for a text. What a header cannot have is written in Base64.
header_value = (value : String) -> String {
	@if(
		regex.is_match(value, "^[!-~]([ -~\\t]*[!-~])?$") && not(regex.is_match(value, "^=\\?base64\\?.*\\?=$")),
		value,
		"=?base64?" <> encoding.to_base64(encoding.to_utf8(value)) <> "?=",
	)
}

// The text that the value of a header stands for, and '#None' if it is not written as it has to be.
header_text = (value : String) -> Option[String] {
	regex.find(value, "^=\\?base64\\?(.*)\\?=$")
	|> (#Some(found)) { options.flat_map(encoding.from_base64(arrays.at(found.groups, 0)), encoding.from_utf8) }
	 & (#None()) { @if(regex.is_match(value, "^[ -~\\t]*$"), #Some(value), #None()) }
}

// The headers that repeat arguments of a tool, where the JSON Schema of its input asks for it with 'x-mcp-header', each
// with the value of the argument if there is one.
repeated = (schema : Json, arguments : Json) -> Array[(String, Option[Json])] {
	properties = json.get(schema, "properties") |> (#Some(found : #Map[String, Json])) { maps.to_array(found) } & (_) { arrays.of() }
	arrays.flat_map(properties, (property : (String, Json)) -> Array[(String, Option[Json])] {
		value = json.get(arguments, property.0) |> (#Some(#Null())) { #None() } & (found) { found }
		own = text(property.1, "x-mcp-header")
			|> (#Some(header)) { arrays.of(("Mcp-Param-" <> header, value)) }
			 & (#None()) { arrays.of() }
		arrays.append(own, repeated(property.1, options.default_value(value, #Null())))
	})
}
