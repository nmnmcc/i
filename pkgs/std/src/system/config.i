// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Configuration: the settings of a program from environment variables, described by the same schemas as other data.
// A member of a record is the variable with the name of the member in capitals; a member of a record inside it adds
// '_' and its own name.
//
//     settings = @schemas.of((
//         port     = schemas.default(schemas.int, 8080),
//         hosts    = schemas.array(schemas.string),
//         database = @schemas.of((url = schemas.string, pool = schemas.optional(schemas.int))),
//     ))
//
//     // Reads APP_PORT, APP_HOSTS, APP_DATABASE_URL, and APP_DATABASE_POOL.
//     found = config.load(settings, prefix = "APP_")
//
// Everything that is missing or wrong is raised at once, as 'schemas.#Invalid'. A sequence is written with commas, such
// as "a,b,c", and data of other shapes that is not a record is written as JSON.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not) = std/core,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Process) = std/system/process,
)

(
	load,
	from,
)

// The settings from the environment of the program. 'prefix' stands before every name.
load = [A](schema : schemas.#Schema[A], prefix : String = "") <- (process : #Process) -> A {
	from(schema, process.variable, prefix)
}

// The settings from any source of variables, such as a map in a test.
from = [A](schema : schemas.#Schema[A], variable : (String) -> Option[String], prefix : String = "") -> A {
	found = schemas.plain(schema.shape)
		|> (schemas.#Object(members)) { schemas.validate(schema, record_of(members, prefix, variable)) }
		 & (_) {
			// A variable without a name of its own, which can be absent as a member can.
			given = read(schema.shape, prefix, #True(), variable)
				|> (#Some(value)) { maps.insert(maps.empty(), "", value) }
				 & (#None()) { maps.empty() }
			schemas.member(given, (_ : String) { "$." }, "", schema)
		 }
	found
	|> (#Ok(value)) { value }
	 & (#Error(issues)) {
		raise(schemas.#Invalid(issues = arrays.map(issues, (issue : schemas.#Issue) -> schemas.#Issue { named(issue, prefix) })))
	 }
}

record_of = (
	members  : Array[(String, schemas.Shape)],
	prefix   : String,
	variable : (String) -> Option[String],
) -> #Map[String, Json] {
	arrays.fold(
		members,
		maps.empty(),
		(found : #Map[String, Json], member : (String, schemas.Shape)) -> #Map[String, Json] {
			read(member.1, prefix <> strings.to_upper(member.0), #True(), variable)
			|> (#Some(value)) { maps.insert(found, member.0, value) }
			 & (#None()) { found }
		},
	)
}

// The JSON of the variables with this name, or '#None' if there are none. A record that is required is there even if
// none of its variables is, so that each missing one is reported.
read = (shape : schemas.Shape, name : String, required : Bool, variable : (String) -> Option[String]) -> Option[Json] {
	shape
	|> (schemas.#Named(_, _, inner)) { read(inner, name, required, variable) }
	 & (schemas.#Noted(inner, schemas.#Default(_))) { read(inner, name, #False(), variable) }
	 & (schemas.#Noted(inner, _)) { read(inner, name, required, variable) }
	 & (schemas.#Nullable(inner)) { read(inner, name, #False(), variable) }
	 & (schemas.#Object(members)) {
		found = record_of(members, name <> "_", variable)
		@if(maps.is_empty(found) && not(required), #None(), #Some(found))
	 }
	 // Data that contains itself does not come from variables.
	 & (schemas.#Lazy(_)) { #None() }
	 & (_) {
		variable(name) |> (#Some(text)) { #Some(schemas.from_text(shape, text)) } & (#None()) { #None() }
	 }
}

// The issue with the name of the variable in place of the path in the data.
named = (issue : schemas.#Issue, prefix : String) -> schemas.#Issue {
	path = strings.skip(issue.path, 2)
	name = prefix <> strings.replace(strings.to_upper(path), ".", "_")
	message = @if(issue.message == "This member is required.", "This variable is required.", issue.message)
	schemas.#Issue(path = @if(name == "", issue.path, name), message = message)
}
