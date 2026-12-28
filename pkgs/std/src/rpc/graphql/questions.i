// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What a client asks a server of GraphQL, and what the answers mean, whatever carries them.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	(#Null, Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Failed, #Unexpected) = std/rpc,
	(#Members, #Name, #Required, Type, type_text) = std/rpc/graphql/documents,
	(#Argument, #Field, #Object, #Types, #Union, field_in, form_of, name_of, public_name, root_of, types_of) =
		std/rpc/graphql/types,
	(#Shallow, answered, json_of, own_path, write_members) = std/rpc/graphql/values,
)

(
	#Operation(..),
	#Question(..),
	question,
	take_answer,
)

// A document that asks for what a procedure answers with. 'name' is that of the procedure.
#Operation = (name = String, document = String)

// 'message' is what a request holds. 'is_whole' says that the answer of the procedure is all of the data, rather than one
// field of it.
#Question = (message = Json, types = #Types, field = #Field, is_whole = Bool, is_record = Bool)

// What to ask for a procedure: the document that was given for it, or else the field with its name and all that its answer
// can have, with at most 'levels' of a type within itself.
question = (about : #About, input : Json, operations : Array[#Operation], levels : Int) -> #Question {
	types = types_of(arrays.of(about))
	root = root_of(about.kind)
	field = options.or_panic(field_in(types, root, public_name(about.name)))
	is_record = options.is_some(schemas.members(about.input))
	given = @if(is_record, input, json.object(value = input)) |> (members : #Map[String, Json]) { members } & (_) { maps.empty() }
	variables = json_of(#Members(write_members(types, field.arguments, given)))
	written = arrays.find(operations, (operation : #Operation) -> Bool { operation.name == about.name })
	document = written |> (#Some(operation)) { operation.document } & (#None()) { document_for(types, about, field, levels) }
	#Question(
		message   = json.object(query = document, variables = variables),
		types     = types,
		field     = field,
		is_whole  = options.is_some(written),
		is_record = is_record,
	)
}

document_for = (types : #Types, about : #About, field : #Field, levels : Int) -> String {
	list = (open : String, texts : Array[String], close : String) -> String {
		@if(arrays.is_empty(texts), "", open <> strings.join(texts, ", ") <> close)
	}
	wanted = list("(", arrays.map(field.arguments, (one : #Argument) -> String { "$" <> one.name <> ": " <> type_text(one.type) }), ")")
	given = list("(", arrays.map(field.arguments, (one : #Argument) -> String { one.name <> ": $" <> one.name }), ")")
	about.kind <> wanted <> " { " <> field.name <> given <> selection(types, field.type, levels, arrays.of()) <> " }"
}

// Everything that data of a type has. 'around' has the names of the types that this is in.
selection = (types : #Types, type : Type, levels : Int, around : Array[String]) -> String {
	name = name_of(type)
	inside = arrays.append(around, arrays.of(name))
	form_of(types, name)
	|> (#Some(#Object(fields, ..))) {
		names = @if(
			arrays.count(around, (other : String) -> Bool { other == name }) >= levels,
			arrays.of("__typename"),
			arrays.map(fields, (field : #Field) -> String { field.name <> selection(types, field.type, levels, inside) }),
		)
		" { " <> strings.join(names, " ") <> " }"
	}
	 & (#Some(#Union(cases))) {
		" { __typename" <> @if(
			arrays.count(around, (other : String) -> Bool { other == name }) >= levels,
			"",
			strings.join(arrays.map(cases, ((_ : String, type : String)) -> String {
				" ... on " <> type <> selection(types, #Name(type), levels, inside)
			}), ""),
		) <> " }"
	 }
	 & (_) { "" }
}

// Passes the data of an answer to 'action', or raises what the answer says went wrong. 'status' is that of the response.
take_answer = (question : #Question, about : #About, answer : Json, status : Int, action : (Json) -> ()) -> () {
	unexpected = (message : String) { raise(#Unexpected(status = status, message = message)) }
	(json.get(answer, "errors"), json.get(answer, "data"))
	|> ((#Some(errors : Array[Json]), _) ? not(arrays.is_empty(errors))) { raise_first(question, errors, status) }
	 & ((_, #Some(found : #Map[String, Json]))) {
		(type, value) = @if(
			question.is_whole,
			(#Required(#Name(name_of(question.field.type))), found),
			(question.field.type, maps.get(found, question.field.name) |> options.default_value(#Null())),
		)
		catch(() { answered(question.types, type, value) })
		|> (#Ok(item)) { action(item) }
		 & (#Error(#Shallow(type))) {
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
	arrays.each(errors, (error : Json) {
		(extension(error, "error"), extension(error, "status"), extension(error, "issues"))
		|> ((#Some(own), #Some(status : Int), _)) { raise(#Failed(error = own, status = status, message = message(error))) }
		 & ((_, _, #Some(issues : Array[Json]))) {
			raise(schemas.#Invalid(issues = arrays.map(issues, (issue : Json) -> schemas.#Issue {
				text = (name : String) -> String { json.get(issue, name) |> options.default_value(#Null()) |> schemas.to_text }
				path = own_path(question.types, question.field.arguments, question.is_record, text("path"))
				schemas.#Issue(path = path, message = text("message"))
			})))
		 }
		 & (_) { () }
	})
	arrays.each(errors, (error : Json) {
		extension(error, "status")
		|> (#Some(status : Int)) { raise(#Unexpected(status = status, message = message(error))) }
		 & (_) { () }
	})
	raise(#Unexpected(status = status, message = strings.join(arrays.map(errors, message), " ")))
}
