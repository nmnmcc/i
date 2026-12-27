// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The types of a server for others: as data that a document can ask for, and as a text in the language of GraphQL.

(
	std/collections/arrays,
	std/collections/maps,
	(if, not) = std/core,
	(#Null, Json) = std/data/json,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Ok) = std/results,
	(#Name, Type, parse_type, type_text, value_text) = std/rpc/graphql/documents,
	(#Argument, #Definition, #Enum, #Field, #Input, #Object, #Scalar, #Types, #Union, root_of) =
		std/rpc/graphql/types,
	(write) = std/rpc/graphql/values,
)

(
	with_introspection,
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

constants = arrays.of(
	("__TypeKind", "SCALAR OBJECT INTERFACE UNION ENUM INPUT_OBJECT LIST NON_NULL"),
	("__DirectiveLocation", "QUERY MUTATION SUBSCRIPTION FIELD FRAGMENT_DEFINITION FRAGMENT_SPREAD INLINE_FRAGMENT VARIABLE_DEFINITION SCHEMA SCALAR OBJECT FIELD_DEFINITION ARGUMENT_DEFINITION INTERFACE UNION ENUM ENUM_VALUE INPUT_OBJECT INPUT_FIELD_DEFINITION DIRECTIVE_DEFINITION"),
)

// Nothing is deprecated, so this argument changes nothing.
include_deprecated = arrays.of(#Argument(
	name        = "includeDeprecated",
	member      = "",
	description = "",
	type        = #Name("Boolean"),
	default     = #Some(#False()),
	is_open     = #False(),
))

can_deprecate = arrays.of("args", "directives", "enumValues", "fields", "inputFields")

with_introspection = (types : #Types) -> #Types {
	objects = arrays.map(members, ((name : String, fields : Array[(String, String)])) -> #Definition {
		#Definition(name = name, description = "", form = #Object(kind = "members", fields = arrays.map(fields, (
			(field : String, type : String),
		) -> #Field {
			#Field(
				name        = field,
				member      = field,
				description = "",
				arguments   = @if(arrays.contains(can_deprecate, field), include_deprecated, arrays.of()),
				type        = parsed(type),
			)
		})))
	})
	enums = arrays.map(constants, ((name : String, values : String)) -> #Definition {
		#Definition(name = name, description = "", form = #Enum(values = strings.split(values, " ")))
	})
	#Types(named = arrays.fold(
		arrays.append(objects, enums),
		types.named,
		(all : maps.#Map[String, #Definition], one : #Definition) -> maps.#Map[String, #Definition] { maps.insert(all, one.name, one) },
	))
}

parsed = (text : String) -> Type {
	catch(() { parse_type(text) }) |> (#Ok(type)) { type } & (_) { panic("graphql: '" <> text <> "' is not a type.") }
}

// ---- Types as data ----

// What '__schema' is. A type is only its name here, or a text such as "[Book!]!", and 'type_member' knows the rest.
schema_data = (types : #Types) -> Json {
	root = (kind : documents.Kind) -> Json { @if(maps.contains_key(types.named, root_of(kind)), root_of(kind), #Null()) }
	json.object(
		("description", #Null()),
		("types", arrays.map(maps.keys(types.named), (name : String) -> Json { name })),
		("queryType", root("query")),
		("mutationType", root("mutation")),
		("subscriptionType", root("subscription")),
		("directives", directives_data),
	)
}

// What '__type' is for a name.
type_data = (types : #Types, name : String) -> Json { @if(maps.contains_key(types.named, name), name, #Null()) }

// A member of the type that a text names.
type_member = (types : #Types, type : String, member : String) -> Json {
	around = (kind : String, inner : String) -> Json {
		member |> ("kind") -> Json { kind } & ("ofType") -> Json { inner } & (_) -> Json { #Null() }
	}
	last = strings.length(type) - 1
	@if(
		strings.ends_with(type, "!"),
		around("NON_NULL", strings.take(type, last)),
		@if(
			strings.starts_with(type, "["),
			around("LIST", strings.slice(type, 1, last - 1)),
			maps.get(types.named, type) |> (#Some(definition)) { member_of(types, definition, member) } & (#None()) { #Null() },
		),
	)
}

member_of = (types : #Types, definition : #Definition, member : String) -> Json {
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
		arrays.map(fields, (field : #Field) -> Json {
			with_reason(json.object(
				name        = field.name,
				description = text_data(field.description),
				args        = arguments_data(types, field.arguments),
				type        = type_text(field.type),
			))
		})
	 }
	 & (("possibleTypes", #Union(cases))) -> Json { arrays.map(cases, ((_ : String, type : String)) -> Json { type }) }
	 & (("enumValues", #Enum(values))) -> Json {
		arrays.map(values, (value : String) -> Json { with_reason(json.object(name = value, description = #Null())) })
	 }
	 & (("inputFields", #Input(fields, ..))) -> Json { arguments_data(types, fields) }
	 & (("isOneOf", #Input(kind, ..))) -> Json { kind == "cases" }
	 & (_) -> Json { #Null() }
}

text_data = (text : String) -> Json { @if(text == "", #Null(), text) }

with_reason = (data : maps.#Map[String, Json]) -> Json {
	maps.insert(maps.insert(data, "isDeprecated", #False()), "deprecationReason", #Null())
}

arguments_data = (types : #Types, arguments : Array[#Argument]) -> Json {
	arrays.map(arguments, (argument : #Argument) -> Json {
		with_reason(json.object(
			("name", argument.name),
			("description", text_data(argument.description)),
			("type", type_text(argument.type)),
			("defaultValue", argument.default |> (#Some(value)) -> Json { value_text(write(types, argument.type, value)) } & (#None()) -> Json { #Null() }),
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
	((name : String, description : String, places : String, argument : String, type : String, default : Option[String])) -> Json {
		with_reason(json.object(
			("name", name),
			("description", description),
			("isRepeatable", #False()),
			("locations", arrays.map(strings.split(places, " "), (place : String) -> Json { place })),
			("args", @if(argument == "", arrays.of(), arrays.of(with_reason(json.object(
				("name", argument),
				("description", #Null()),
				("type", type),
				("defaultValue", default |> (#Some(text)) -> Json { text } & (#None()) -> Json { #Null() }),
			))))),
		))
	},
)

// ---- Types as a text ----

// The types in the language in which GraphQL describes them, which other tools read. The names are in their order, after
// the types that a document begins with.
document = (types : #Types) -> String {
	roots = arrays.map(arrays.of("query", "mutation", "subscription"), root_of)
	first = arrays.choose(roots, (name : String) -> Option[#Definition] { maps.get(types.named, name) })
	others = arrays.filter(maps.values(types.named), (definition : #Definition) -> Bool { not(arrays.contains(roots, definition.name)) })
	arrays.append(first, others)
	|> arrays.choose((definition : #Definition) -> Option[String] {
		text = definition_text(types, definition)
		@if(text == "", #None(), #Some(described(definition.description, "") <> text <> "\n"))
	})
	|> strings.join("\n")
}

definition_text = (types : #Types, definition : #Definition) -> String {
	name = definition.name
	block = (head : String, lines : Array[String]) -> String { head <> " {\n" <> strings.join(lines, "") <> "}" }
	arguments = (fields : Array[#Argument]) -> Array[String] {
		arrays.map(fields, (field : #Argument) -> String { described(field.description, "\t") <> "\t" <> argument_text(types, field) <> "\n" })
	}
	definition.form
	|> (#Scalar(url = #None())) { "" }
	 & (#Scalar(url = #Some(url))) { "scalar " <> name <> " @specifiedBy(url: " <> json.stringify(url) <> ")" }
	 & (#Enum(values)) { block("enum " <> name, arrays.map(values, (value : String) -> String { "\t" <> value <> "\n" })) }
	 & (#Union(cases)) {
		"union " <> name <> " = " <> strings.join(arrays.map(cases, ((_ : String, type : String)) -> String { type }), " | ")
	 }
	 & (#Input(kind, fields)) { block("input " <> name <> @if(kind == "cases", " @oneOf", ""), arguments(fields)) }
	 & (#Object(fields, ..)) {
		block("type " <> name, arrays.map(fields, (field : #Field) -> String {
			given = @if(
				arrays.exists(field.arguments, (argument : #Argument) -> Bool { argument.description != "" }),
				"(\n" <> strings.join(arrays.map(field.arguments, (argument : #Argument) -> String {
					described(argument.description, "\t\t") <> "\t\t" <> argument_text(types, argument) <> "\n"
				}), "") <> "\t)",
				@if(arrays.is_empty(field.arguments), "", "(" <> strings.join(arrays.map(field.arguments, (argument : #Argument) -> String {
					argument_text(types, argument)
				}), ", ") <> ")"),
			)
			described(field.description, "\t") <> "\t" <> field.name <> given <> ": " <> type_text(field.type) <> "\n"
		}))
	 }
}

argument_text = (types : #Types, argument : #Argument) -> String {
	argument.name <> ": " <> type_text(argument.type) <> {
		argument.default |> (#Some(value)) { " = " <> value_text(write(types, argument.type, value)) } & (#None()) { "" }
	}
}

described = (text : String, margin : String) -> String {
	mark = "\"\"\""
	lines = strings.split(strings.replace(text, mark, "\\" <> mark), "\n")
	@if(text == "", "", @if(
		arrays.length(lines) == 1 && not(strings.ends_with(text, "\"") || strings.ends_with(text, "\\")),
		margin <> mark <> text <> mark <> "\n",
		strings.join(arrays.map(arrays.concat(arrays.of(arrays.of(mark), lines, arrays.of(mark))), (line : String) -> String {
			@if(line == "", "", margin <> line) <> "\n"
		}), ""),
	))
}
