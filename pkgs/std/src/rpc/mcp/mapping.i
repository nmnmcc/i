// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What the data of a procedure is where the procedure is a tool, a resource, or a prompt. Both sides of the Model
// Context Protocol follow it.
//
// Not for other packages: import 'std/rpc/mcp'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(#Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc,
	std/rpc/mcp/contents,
)

(
	Kind,
	schema_of,
	unnamed,
	is_object,
	arguments_schema,
	arguments_of,
	input_of,
	kind_of,
	is_data,
	contents_in,
	names_in,
	members_in,
	address_of,
	is_address,
)

// schema_of returns the JSON Schema of a shape by itself.
schema_of = (shape : schemas.Shape) -> Json {
	(json_schemas, definitions) = schemas.json_schemas(arrays.of(shape), "#/$defs/")
	arrays.at(json_schemas, 0)
	|> (object : #Map[String, Json]) { @if(maps.is_empty(definitions), object, maps.insert(object, "$defs", definitions)) }
	 & (other) { other }
}

// unnamed returns the shape without the name of all of it, because the schema of a tool cannot begin with a reference.
unnamed : (schemas.Shape) -> schemas.Shape =
	  (schemas.#Named(shape = inner, ..)) { unnamed(inner) }
	& (schemas.#Noted(inner, note)) { schemas.#Noted(unnamed(inner), note) }
	& (shape) { shape }

// is_object reports whether an input is an object. The arguments of a tool are always one, so any other input is its
// member 'value'.
is_object = (shape : schemas.Shape) -> Bool {
	schemas.plain(shape) |> (_ : schemas.#Object | schemas.#Dictionary) { #True() } & (_) { #False() }
}

// arguments_schema returns the JSON Schema of the arguments of a tool.
arguments_schema = (about : rpc.#About) -> Json {
	shape = @if(is_object(about.input), unnamed(about.input), schemas.#Object(arrays.of(("value", about.input))))
	@if(
		schemas.is_nothing(about.input),
		json.object(("type", "object"), ("additionalProperties", #False())),
		plainer(schema_of(shape)),
	)
}

// plainer returns the schema of an object without saying that its members that can be absent can be null as well, which
// is shorter, and which other programs understand better. A member that is null is accepted all the same.
plainer = (schema : Json) -> Json {
	required = json.get(schema, "required") |> (#Some(names : Array[Json])) { names } & (_) { arrays.of() }
	(schema, json.get(schema, "properties"))
	|> ((members : #Map[String, Json], #Some(properties : #Map[String, Json]))) {
		written = arrays.map(maps.to_array(properties), ((name : String, property : Json)) -> (String, Json) {
			(name, plainer(@if(arrays.contains(required, name), property, without_null(property))))
		})
		maps.insert(members, "properties", maps.from_array(written))
	}
	 & (_) { schema }
}

without_null = (schema : Json) -> Json {
	(schema, json.get(schema, "anyOf"))
	|> ((members : #Map[String, Json], #Some(choices : Array[Json]))) {
		@if(
			arrays.length(choices) == 2 && arrays.at(choices, 1) == json.object(type = "null"),
			arrays.at(choices, 0)
			|> (choice : #Map[String, Json]) -> Json { maps.union(choice, maps.remove(members, "anyOf")) }
			 & (_) -> Json { schema },
			schema,
		)
	}
	 & (_) { schema }
}

// arguments_of returns the arguments that hold an input.
arguments_of = (about : rpc.#About, input : Json) -> Json {
	@if(is_object(about.input), input, json.object(value = input))
}

// input_of returns the input that arguments hold.
input_of = (about : rpc.#About, arguments : Json) -> Json {
	@if(is_object(about.input), arguments, json.get(arguments, "value") |> options.default_value(json.#Null()))
}

// Kind is what an output is to a reader: nothing, a text, contents, messages, or data.
Kind = "nothing" | "text" | "bytes" | "contents" | "messages" | "data"

// kind_of returns the kind of an output, and whether it is an array of them.
kind_of = (shape : schemas.Shape) -> (Kind, Bool) {
	shape
	|> (schemas.#Named(name = "Content", identity = "std/rpc/mcp.Content", ..)) { ("contents", #False()) }
	 & (schemas.#Named(name = "Message", identity = "std/rpc/mcp.Message", ..)) { ("messages", #False()) }
	 & (schemas.#Named(shape = inner, ..)) { kind_of(inner) }
	 & (schemas.#Noted(_, schemas.#Format("byte"))) { ("bytes", #False()) }
	 & (schemas.#Noted(inner, _)) { kind_of(inner) }
	 & (schemas.#Text()) { ("text", #False()) }
	 & (schemas.#Object(members)) { (@if(arrays.is_empty(members), "nothing", "data"), #False()) }
	 & (schemas.#Sequence(element)) {
		(kind, many) = kind_of(element)
		@if(not(many) && { kind == "contents" || kind == "messages" }, (kind, #True()), ("data", #False()))
	 }
	 & (_) { ("data", #False()) }
}

// is_data reports whether a tool answers with data, which has a schema.
is_data = (about : rpc.#About) -> Bool {
	kind_of(about.output).0 |> (_ : "data" | "bytes" | "messages") { #True() } & (_ : "nothing" | "text" | "contents") { #False() }
}

// contents_in returns the blocks of an output of the kind 'contents', which is an array of them where 'many' says so.
contents_in = (output : Json, many : Bool) -> Array[contents.Content] {
	@if(
		many,
		schemas.validate(schemas.array(contents.content), output),
		results.map(schemas.validate(contents.content, output), arrays.of[contents.Content]),
	)
	|> (#Ok(blocks)) { blocks }
	 & (#Error(issues)) { panic("mapping.contents_in: " <> schemas.report(issues)) }
}

// ---- Addresses ----

// names_in returns the names in braces of an address.
names_in = (uri : String) -> Array[String] {
	arrays.map(regex.find_all(uri, name_pattern), (match : regex.#Match) -> String { arrays.at(match.groups, 1) })
}

name_pattern = "\\{(\\+?)([A-Za-z0-9_]+)\\}"

// address_pattern returns the pattern that an address with names stands for.
address_pattern = (uri : String) -> String {
	literals = arrays.map(regex.split(uri, "\\{\\+?[A-Za-z0-9_]+\\}"), regex.escape)
	values = arrays.map(regex.find_all(uri, name_pattern), (match : regex.#Match) -> String {
		@if(arrays.at(match.groups, 0) == "", "([^/?#]+)", "(.+)")
	})
	"^" <> strings.join(arrays.map_indexed(literals, (index : Int, literal : String) -> String {
		literal <> options.default_value(arrays.get(values, index), "")
	}), "") <> "$"
}

// members_in returns the members of the input that 'address' has, as texts, if it fits 'template', an address with
// names.
members_in = (template : String, address : String) -> Option[#Map[String, String]] {
	options.map(regex.find(address, address_pattern(template)), (match : regex.#Match) -> #Map[String, String] {
		values = arrays.map(match.groups, (value : String) -> String { encoding.from_url(value) |> options.default_value(value) })
		maps.from_array(arrays.zip(names_in(template), values))
	})
}

// address_of returns the address for an input, which 'template', an address with names, describes.
address_of = (template : String, input : Json) -> String {
	regex.replace_with(template, name_pattern, (match : regex.#Match) -> String {
		text = json.get(input, arrays.at(match.groups, 1)) |> options.default_value(json.#Null()) |> schemas.to_text
		@if(
			arrays.at(match.groups, 0) == "",
			encoding.to_url(text),
			strings.join(arrays.map(strings.split(text, "/"), encoding.to_url), "/"),
		)
	})
}

// is_address reports whether every brace of an address is around a name.
is_address = (uri : String) -> Bool { not(strings.contains(regex.replace(uri, name_pattern, ""), "{")) }
