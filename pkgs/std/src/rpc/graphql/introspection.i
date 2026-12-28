// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The types of a server for others: as data that a document can ask for, and as a text in the language of GraphQL.
//
// Not for other packages: import 'std/rpc/graphql'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	(Json) = std/data/json,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	std/results,
	std/rpc/graphql/documents,
	(#Enum, #Input, #Object, #Scalar, #Union) = std/rpc/graphql/types,
	std/rpc/graphql/values,
)

(
	extended,
	schema_data,
	type_data,
	type_member,
	document,
)

// ---- The types of types ----

members = arrays.of(
	("__Schema", arrays.of(
		("description", "String"),
		("types", "[__Type!]!"),
		("queryType", "__Type!"),
		("mutationType", "__Type"),
		("subscriptionType", "__Type"),
		("directives", "[__Directive!]!"),
	)),
	("__Type", arrays.of(
		("kind", "__TypeKind!"),
		("name", "String"),
		("description", "String"),
		("specifiedByURL", "String"),
		("fields", "[__Field!]"),
		("interfaces", "[__Type!]"),
		("possibleTypes", "[__Type!]"),
		("enumValues", "[__EnumValue!]"),
		("inputFields", "[__InputValue!]"),
		("ofType", "__Type"),
		("isOneOf", "Boolean"),
	)),
	("__Field", arrays.of(
		("name", "String!"),
		("description", "String"),
		("args", "[__InputValue!]!"),
		("type", "__Type!"),
		("isDeprecated", "Boolean!"),
		("deprecationReason", "String"),
	)),
	("__InputValue", arrays.of(
		("name", "String!"),
		("description", "String"),
		("type", "__Type!"),
		("defaultValue", "String"),
		("isDeprecated", "Boolean!"),
		("deprecationReason", "String"),
	)),
	("__EnumValue", arrays.of(
		("name", "String!"),
		("description", "String"),
		("isDeprecated", "Boolean!"),
		("deprecationReason", "String"),
	)),
	("__Directive", arrays.of(
		("name", "String!"),
		("description", "String"),
		("isRepeatable", "Boolean!"),
		("locations", "[__DirectiveLocation!]!"),
		("args", "[__InputValue!]!"),
		("isDeprecated", "Boolean!"),
		("deprecationReason", "String"),
	)),
)

enum_values = arrays.of(
	("__TypeKind", "SCALAR OBJECT INTERFACE UNION ENUM INPUT_OBJECT LIST NON_NULL"),
	("__DirectiveLocation", "QUERY MUTATION SUBSCRIPTION FIELD FRAGMENT_DEFINITION FRAGMENT_SPREAD INLINE_FRAGMENT VARIABLE_DEFINITION SCHEMA SCALAR OBJECT FIELD_DEFINITION ARGUMENT_DEFINITION INTERFACE UNION ENUM ENUM_VALUE INPUT_OBJECT INPUT_FIELD_DEFINITION DIRECTIVE_DEFINITION"),
)

// include_deprecated is the argument 'includeDeprecated'. Nothing is deprecated, so it changes nothing.
include_deprecated = arrays.of(types.#Argument(
	name        = "includeDeprecated",
	member      = "",
	description = "",
	type        = documents.#Name("Boolean"),
	default     = #Some(#False()),
	is_open     = #False(),
))

fields_with_deprecated = arrays.of("args", "directives", "enumValues", "fields", "inputFields")

// extended returns the types with those by which a document asks about them.
extended = (schema : types.#Types) -> types.#Types {
	objects = arrays.map(members, ((name : String, fields : Array[(String, String)])) -> types.#Definition {
		form = #Object(kind = "members", fields = arrays.map(fields, ((field : String, type : String)) -> types.#Field {
			types.#Field(
				name        = field,
				member      = field,
				description = "",
				arguments   = @if(arrays.contains(fields_with_deprecated, field), include_deprecated, arrays.of()),
				type        = parsed(type),
			)
		}))
		types.#Definition(name = name, description = "", form = form)
	})
	enums = arrays.map(enum_values, ((name : String, texts : String)) -> types.#Definition {
		types.#Definition(name = name, description = "", form = #Enum(values = strings.split(texts, " ")))
	})
	added = arrays.append(objects, enums)
	types.#Types(named = arrays.fold(added, schema.named, (named, definition) { maps.insert(named, definition.name, definition) }))
}

// parsed returns the type that a text of this module names.
parsed = (text : String) -> documents.Type { results.or_panic(catch(() { documents.parse_type(text) })) }

// ---- Types as data ----

// schema_data returns what '__schema' is. A type is only its name here, or a text such as "[Book!]!", and 'type_member'
// knows the rest.
schema_data = (schema : types.#Types) -> Json {
	root = (kind : documents.Kind) -> Json {
		name = types.root_of(kind)
		@if(maps.contains_key(schema.named, name), name, json.#Null())
	}
	json.object(
		("description", json.#Null()),
		("types", arrays.map(maps.keys(schema.named), (name : String) -> Json { name })),
		("queryType", root("query")),
		("mutationType", root("mutation")),
		("subscriptionType", root("subscription")),
		("directives", directives_data),
	)
}

// type_data returns what '__type' is for a name.
type_data = (schema : types.#Types, name : String) -> Json { @if(maps.contains_key(schema.named, name), name, json.#Null()) }

// type_member returns a member of the type that a text names.
type_member = (schema : types.#Types, type : String, member : String) -> Json {
	around = (kind : String, inner : String) -> Json {
		member |> ("kind") -> Json { kind } & ("ofType") -> Json { inner } & (_) -> Json { json.#Null() }
	}
	last = strings.length(type) - 1
	@if(
		strings.ends_with(type, "!"),
		around("NON_NULL", strings.take(type, last)),
		@if(
			strings.starts_with(type, "["),
			around("LIST", strings.slice(type, 1, last - 1)),
			maps.get(schema.named, type) |> (#Some(definition)) { member_of(schema, definition, member) } & (#None()) { json.#Null() },
		),
	)
}

member_of = (schema : types.#Types, definition : types.#Definition, member : String) -> Json {
	(member, definition.form)
	|> (("name", _)) -> Json { definition.name }
	 & (("description", _)) -> Json { text_data(definition.description) }
	 & (("kind", _ : #Scalar)) -> Json { "SCALAR" }
	 & (("kind", _ : #Enum)) -> Json { "ENUM" }
	 & (("kind", _ : #Object)) -> Json { "OBJECT" }
	 & (("kind", _ : #Union)) -> Json { "UNION" }
	 & (("kind", _ : #Input)) -> Json { "INPUT_OBJECT" }
	 & (("specifiedByURL", #Scalar(url = #Some(url)))) -> Json { url }
	 & (("interfaces", _ : #Object)) -> Json { arrays.of() }
	 & (("fields", #Object(fields, ..))) -> Json {
		arrays.map(fields, (field : types.#Field) -> Json {
			with_reason(json.object(
				name        = field.name,
				description = text_data(field.description),
				args        = arguments_data(schema, field.arguments),
				type        = documents.type_text(field.type),
			))
		})
	 }
	 & (("possibleTypes", #Union(cases))) -> Json { arrays.map(cases, ((_ : String, type : String)) -> Json { type }) }
	 & (("enumValues", #Enum(values = names))) -> Json {
		arrays.map(names, (name : String) -> Json { with_reason(json.object(name = name, description = json.#Null())) })
	 }
	 & (("inputFields", #Input(fields, ..))) -> Json { arguments_data(schema, fields) }
	 & (("isOneOf", #Input(kind, ..))) -> Json { kind == "cases" }
	 & (_) -> Json { json.#Null() }
}

text_data = (text : String) -> Json { @if(text == "", json.#Null(), text) }

with_reason = (data : #Map[String, Json]) -> Json {
	maps.insert(maps.insert(data, "isDeprecated", #False()), "deprecationReason", json.#Null())
}

arguments_data = (schema : types.#Types, arguments : Array[types.#Argument]) -> Json {
	arrays.map(arguments, (argument : types.#Argument) -> Json {
		with_reason(json.object(
			("name", argument.name),
			("description", text_data(argument.description)),
			("type", documents.type_text(argument.type)),
			("defaultValue", argument.default |> (#Some(value)) -> Json {
				documents.value_text(values.write(schema, argument.type, value))
			} & (#None()) -> Json { json.#Null() }),
		))
	})
}

directives_data = arrays.map(
	arrays.of(
		("deprecated", "Says that something should not be used any more.", "FIELD_DEFINITION ARGUMENT_DEFINITION INPUT_FIELD_DEFINITION ENUM_VALUE", "reason", "String!", #Some("\"No longer supported\"")),
		("include", "Leaves out what follows unless the condition is true.", "FIELD FRAGMENT_SPREAD INLINE_FRAGMENT", "if", "Boolean!", #None()),
		("oneOf", "Says that exactly one of the members has to be given.", "INPUT_OBJECT", "", "", #None()),
		("skip", "Leaves out what follows if the condition is true.", "FIELD FRAGMENT_SPREAD INLINE_FRAGMENT", "if", "Boolean!", #None()),
		("specifiedBy", "Says where the values of a scalar are specified.", "SCALAR", "url", "String!", #None()),
	),
	((name : String, description : String, locations : String, argument : String, type : String, default : Option[String])) -> Json {
		with_reason(json.object(
			("name", name),
			("description", description),
			("isRepeatable", #False()),
			("locations", arrays.map(strings.split(locations, " "), (location : String) -> Json { location })),
			("args", @if(argument == "", arrays.of(), arrays.of(with_reason(json.object(
				("name", argument),
				("description", json.#Null()),
				("type", type),
				("defaultValue", default |> (#Some(text)) -> Json { text } & (#None()) -> Json { json.#Null() }),
			))))),
		))
	},
)

// ---- Types as a text ----

// document returns the types in the language in which GraphQL describes them, which other tools read. The names are in
// their order, after the types that a document begins with.
document = (schema : types.#Types) -> String {
	roots = arrays.map(arrays.of("query", "mutation", "subscription"), types.root_of)
	first = arrays.choose(roots, (name : String) -> Option[types.#Definition] { maps.get(schema.named, name) })
	others = arrays.filter(maps.values(schema.named), (definition) { not(arrays.contains(roots, definition.name)) })
	arrays.append(first, others)
	|> arrays.choose((definition : types.#Definition) -> Option[String] {
		text = definition_text(schema, definition)
		@if(text == "", #None(), #Some(described(definition.description, margin = "") <> text <> "\n"))
	})
	|> strings.join("\n")
}

definition_text = (schema : types.#Types, definition : types.#Definition) -> String {
	name = definition.name
	block = (head : String, lines : Array[String]) -> String { head <> " {\n" <> strings.join(lines, "") <> "}" }
	arguments = (fields : Array[types.#Argument]) -> Array[String] {
		arrays.map(fields, (field : types.#Argument) -> String {
			described(field.description, margin = "\t") <> "\t" <> argument_text(schema, field) <> "\n"
		})
	}
	definition.form
	|> (#Scalar(url = #None())) { "" }
	 & (#Scalar(url = #Some(url))) { "scalar " <> name <> " @specifiedBy(url: " <> json.stringify(url) <> ")" }
	 & (#Enum(values = names)) { block("enum " <> name, arrays.map(names, (value : String) -> String { "\t" <> value <> "\n" })) }
	 & (#Union(cases)) {
		"union " <> name <> " = " <> strings.join(arrays.map(cases, ((_ : String, type : String)) -> String { type }), " | ")
	 }
	 & (#Input(kind, fields)) { block("input " <> name <> @if(kind == "cases", " @oneOf", ""), arguments(fields)) }
	 & (#Object(fields, ..)) {
		block("type " <> name, arrays.map(fields, (field : types.#Field) -> String {
			argument_list = @if(
				arrays.exists(field.arguments, (argument : types.#Argument) -> Bool { argument.description != "" }),
				"(\n" <> strings.join(arrays.map(field.arguments, (argument : types.#Argument) -> String {
					described(argument.description, margin = "\t\t") <> "\t\t" <> argument_text(schema, argument) <> "\n"
				}), "") <> "\t)",
				@if(arrays.is_empty(field.arguments), "", "(" <> strings.join(arrays.map(field.arguments, (argument : types.#Argument) -> String {
					argument_text(schema, argument)
				}), ", ") <> ")"),
			)
			written = documents.type_text(field.type)
			described(field.description, margin = "\t") <> "\t" <> field.name <> argument_list <> ": " <> written <> "\n"
		}))
	 }
}

argument_text = (schema : types.#Types, argument : types.#Argument) -> String {
	argument.name <> ": " <> documents.type_text(argument.type) <> {
		argument.default
		|> (#Some(value)) { " = " <> documents.value_text(values.write(schema, argument.type, value)) }
		 & (#None()) { "" }
	}
}

// described returns a description as the language writes it before what it describes, or nothing for an empty one.
described = (text : String, margin : String) -> String {
	mark = "\"\"\""
	lines = strings.split(strings.replace(text, mark, "\\" <> mark), "\n")
	indented = (line : String) -> String { @if(line == "", "", margin <> line) <> "\n" }
	@if(text == "", "", @if(
		arrays.length(lines) == 1 && not(strings.ends_with(text, "\"") || strings.ends_with(text, "\\")),
		margin <> mark <> text <> mark <> "\n",
		strings.join(arrays.map(arrays.concat(arrays.of(arrays.of(mark), lines, arrays.of(mark))), indented), ""),
	))
}
