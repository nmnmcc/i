// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What a client asks a server of GraphQL, and what the answers mean, whatever carries them.
//
// Not for other packages: import 'std/rpc/graphql'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc,
	std/rpc/graphql/documents,
	std/rpc/graphql/types,
	std/rpc/graphql/values,
)

(
	#Operation(..),
	#Question(..),
	of,
	take_answer,
)

// An #Operation is a document that asks for what a procedure answers with. 'name' is that of the procedure.
#Operation = (name = String, document = String)

// A #Question is what a client asks for a procedure. 'message' is what a request holds. 'is_whole' says that the answer
// of the procedure is all of the data, rather than one field of it.
#Question = (message = Json, schema = types.#Types, field = types.#Field, is_whole = Bool, is_record = Bool)

// of returns what to ask for a procedure: the document that was given for it, or else the field with its name and all
// that its answer can have, with at most 'levels' of a type within itself.
of = (about : rpc.#About, input : Json, operations : Array[#Operation], levels : Int) -> #Question {
	schema = types.of(arrays.of(about), function = "graphql.client")
	root = types.root_of(about.kind)
	field = options.or_panic(types.field_in(schema, root, types.public_name(about.name)))
	is_record = options.is_some(schemas.members(about.input))
	data = @if(is_record, input, json.object(value = input))
		|> (members : #Map[String, Json]) { members }
		 & (_) { maps.empty() }
	variables = values.to_json(documents.#Members(values.write_members(schema, field.arguments, data)))
	supplied = arrays.find(operations, (operation) { operation.name == about.name })
	document = options.map(supplied, (operation) { operation.document })
		|> options.default_with(() { document_for(schema, about, field, levels) })
	#Question(
		message   = json.object(query = document, variables = variables),
		schema    = schema,
		field     = field,
		is_whole  = options.is_some(supplied),
		is_record = is_record,
	)
}

document_for = (schema : types.#Types, about : rpc.#About, field : types.#Field, levels : Int) -> String {
	list = (open : String, texts : Array[String], close : String) -> String {
		@if(arrays.is_empty(texts), "", open <> strings.join(texts, ", ") <> close)
	}
	declarations = arrays.map(field.arguments, (argument : types.#Argument) -> String {
		"$" <> argument.name <> ": " <> documents.type_text(argument.type)
	})
	arguments = arrays.map(field.arguments, (argument : types.#Argument) -> String { argument.name <> ": $" <> argument.name })
	selected = selection(schema, field.type, levels, around = arrays.of())
	about.kind <> list("(", declarations, ")") <> " { " <> field.name <> list("(", arguments, ")") <> selected <> " }"
}

// selection returns what asks for everything that data of a type has. 'around' has the names of the types that this is
// in.
selection = (schema : types.#Types, type : documents.Type, levels : Int, around : Array[String]) -> String {
	name = types.name_of(type)
	inside = arrays.append(around, arrays.of(name))
	is_too_deep = arrays.count(around, (other) { other == name }) >= levels
	types.form_of(schema, name)
	|> (#Some(types.#Object(fields, ..))) {
		selected = @if(
			is_too_deep,
			arrays.of("__typename"),
			arrays.map(fields, (field : types.#Field) -> String { field.name <> selection(schema, field.type, levels, inside) }),
		)
		" { " <> strings.join(selected, " ") <> " }"
	}
	 & (#Some(types.#Union(cases))) {
		fragments = @if(is_too_deep, "", strings.join(arrays.map(cases, ((_ : String, case_type : String)) -> String {
			" ... on " <> case_type <> selection(schema, documents.#Name(case_type), levels, inside)
		}), ""))
		" { __typename" <> fragments <> " }"
	 }
	 & (#Some(_ : types.#Scalar | types.#Enum | types.#Input)) { "" }
	 & (#None()) { "" }
}

// take_answer passes the data of an answer to 'action', or raises what the answer says went wrong. 'status' is that of
// the response.
take_answer = (question : #Question, about : rpc.#About, answer : Json, status : Int, action : (Json) -> ()) -> () {
	unexpected = (message : String) { raise(rpc.#Unexpected(status = status, message = message)) }
	(json.get(answer, "errors"), json.get(answer, "data"))
	|> ((#Some(errors : Array[Json]), _) ? not(arrays.is_empty(errors))) { raise_first(question, errors, status) }
	 & ((_, #Some(data : #Map[String, Json]))) {
		(type, value) = @if(
			question.is_whole,
			(documents.#Required(documents.#Name(types.name_of(question.field.type))), data),
			(question.field.type, maps.get(data, question.field.name) |> options.default_value(json.#Null())),
		)
		catch(() { values.from_answer(question.schema, type, value) })
		|> (#Ok(item)) { action(item) }
		 & (#Error(values.#Shallow(type))) {
			unexpected("The answer to '" <> about.name <> "' has a '" <> type <> "' of which the client asks for nothing. Give it more 'levels'.")
		 }
	 }
	 & (_) { unexpected("The answer is not one of GraphQL.") }
}

raise_first = (question : #Question, errors : Array[Json], status : Int) -> () {
	extension = (error : Json, name : String) -> Option[Json] {
		options.flat_map(json.get(error, "extensions"), (extensions : Json) { json.get(extensions, name) })
	}
	message = (error : Json) -> String { json.get(error, "message") |> (#Some(text : String)) { text } & (_) { json.stringify(error) } }
	// The first error that says the most.
	arrays.each(errors, (error) {
		(extension(error, "error"), extension(error, "status"), extension(error, "issues"))
		|> ((#Some(data), #Some(status : Int), _)) { raise(rpc.#Failed(error = data, status = status, message = message(error))) }
		 & ((_, _, #Some(issues : Array[Json]))) {
			raise(schemas.#Invalid(issues = arrays.map(issues, (issue : Json) -> schemas.#Issue {
				member_text = (name : String) -> String {
					json.get(issue, name) |> options.default_value(json.#Null()) |> schemas.to_text
				}
				path = values.own_path(question.schema, question.field.arguments, question.is_record, member_text("path"))
				schemas.#Issue(path = path, message = member_text("message"))
			})))
		 }
		 & (_) { () }
	})
	arrays.each(errors, (error) {
		extension(error, "status")
		|> (#Some(status : Int)) { raise(rpc.#Unexpected(status = status, message = message(error))) }
		 & (_) { () }
	})
	raise(rpc.#Unexpected(status = status, message = strings.join(arrays.map(errors, message), " ")))
}
