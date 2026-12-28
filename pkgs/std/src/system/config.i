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

// load returns the settings from the environment variables of the program, as 'schema' describes them. 'prefix' stands
// before every name. Everything that is missing or wrong is raised at once, as 'schemas.#Invalid'.
load = [A](schema : schemas.#Schema[A], prefix : String = "") <- (process : #Process) -> A {
	from(schema, process.variable, prefix)
}

// from returns the settings, as 'load' does, from the variables that 'variable' gives, such as from a map in a test.
from = [A, N](schema : schemas.#Schema[A], variable : (String) <- (..N) -> Option[String], prefix : String = "") -> A {
	found = schemas.plain(schema.shape)
		|> (schemas.#Object(members)) { schemas.validate(schema, read_record(members, prefix, variable)) }
		 & (_) {
			// A variable without a name of its own, which can be absent as a member can.
			members = read(schema.shape, prefix, variable)
				|> (#Some(value)) { maps.insert(maps.empty(), "", value) }
				 & (#None()) { maps.empty() }
			schemas.member(members, "", schema, (_) { "$." })
		 }
	found
	|> (#Ok(value)) { value }
	 & (#Error(issues)) { raise(schemas.#Invalid(issues = arrays.map(issues, (issue) { named(issue, prefix) }))) }
}

// A shape whose data one variable holds.
OneVariable =
	schemas.#Anything | schemas.#Boolean | schemas.#Integer | schemas.#Number | schemas.#Text | schemas.#Sequence |
	schemas.#Dictionary | schemas.#Tuple | schemas.#Choice | schemas.#Union

// The JSON of the variables of the members, by their names.
read_record = [N](
	members  : Array[(String, schemas.Shape)],
	prefix   : String,
	variable : (String) <- (..N) -> Option[String],
) -> #Map[String, Json] {
	arrays.fold(members, maps.empty[String, Json](), (record, (name, shape)) {
		read(shape, prefix <> strings.to_upper(name), variable)
		|> (#Some(value)) { maps.insert(record, name, value) }
		 & (#None()) { record }
	})
}

// The JSON of the variables with this name, or '#None' if there are none. A record that is required is there even if
// none of its variables is, so that each missing one is reported.
read = [N](
	shape       : schemas.Shape,
	name        : String,
	variable    : (String) <- (..N) -> Option[String],
	is_required : Bool = #True(),
) -> Option[Json] {
	shape
	|> (schemas.#Named(shape = inner, ..)) { read(inner, name, variable, is_required = is_required) }
	 & (schemas.#Noted(inner, schemas.#Default(_))) { read(inner, name, variable, is_required = #False()) }
	 & (schemas.#Noted(inner, _)) { read(inner, name, variable, is_required = is_required) }
	 & (schemas.#Nullable(inner)) { read(inner, name, variable, is_required = #False()) }
	 & (schemas.#Object(members)) {
		record = read_record(members, name <> "_", variable)
		@if(maps.is_empty(record) && not(is_required), #None(), #Some(record))
	 }
	 // Data that contains itself does not come from variables.
	 & (schemas.#Lazy(_)) { #None() }
	 & (_ : OneVariable) { options.map(variable(name), (text) { schemas.from_text(shape, text) }) }
}

// The issue with the name of the variable in place of the path in the data.
named = (issue : schemas.#Issue, prefix : String) -> schemas.#Issue {
	path = strings.skip(issue.path, 2)
	name = prefix <> strings.replace(strings.to_upper(path), ".", "_")
	message = @if(issue.message == "This member is required.", "This variable is required.", issue.message)
	schemas.#Issue(path = @if(name == "", issue.path, name), message = message)
}
