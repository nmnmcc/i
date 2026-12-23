// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Configuration: the settings of a program from environment variables, described by the same schemas as other data.
// A member of a record is the variable with the name of the member in capitals; a member of a record inside it adds
// '_' and its own name.
//
//     settings = @schema.of((
//         port     = schema.default(schema.int, 8080),
//         hosts    = schema.array(schema.string),
//         database = @schema.of((url = schema.string, pool = schema.optional(schema.int))),
//     ))
//
//     // Reads APP_PORT, APP_HOSTS, APP_DATABASE_URL, and APP_DATABASE_POOL.
//     found = config.load(settings, prefix = "APP_")
//
// Everything that is missing or wrong is raised at once, as 'schema.#Invalid'. A sequence is written with commas, such
// as "a,b,c", and data of other shapes that is not a record is written as JSON.

(
	std/arrays,
	(if, not) = std/core,
	(catch, raise) = std/failures,
	(Json) = std/json,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(#Process) = std/process,
	(#Error, #Ok) = std/results,
	data = std/schema,
	std/strings,
)

(
	load,
	from,
)

// The settings from the environment of the program. 'prefix' stands before every name.
load = [A](schema : data.#Schema[A], prefix : String = "") <- (process : #Process) -> A {
	from(schema, process.variable, prefix)
}

// The settings from any source of variables, such as a map in a test.
from = [A](schema : data.#Schema[A], variable : (String) -> Option[String], prefix : String = "") -> A {
	found = @if(
		is_record(schema.shape),
		record_of(members_of(schema.shape), prefix, variable),
		read(schema.shape, prefix, #True(), variable) |> (#Some(value)) { value } & (#None()) { json.object() },
	)
	data.validate(schema, found)
	|> (#Ok(value)) { value }
	 & (#Error(issues)) {
		raise(data.#Invalid(issues = arrays.map(issues, (issue : data.#Issue) -> data.#Issue { named(issue, prefix) })))
	 }
}

is_record = (shape : data.Shape) -> Bool {
	plain(shape) |> (data.#Object(_)) { #True() } & (_) { #False() }
}

members_of = (shape : data.Shape) -> Array[(String, data.Shape)] {
	plain(shape) |> (data.#Object(members)) { members } & (_) { arrays.of() }
}

// The shape without its name and its constraints.
plain = (shape : data.Shape) -> data.Shape {
	shape
	|> (data.#Named(_, _, inner)) { plain(inner) }
	 & (data.#Noted(inner, _)) { plain(inner) }
	 & (_) { shape }
}

record_of = (
	members  : Array[(String, data.Shape)],
	prefix   : String,
	variable : (String) -> Option[String],
) -> #Map[String, Json] {
	arrays.fold(
		members,
		maps.empty(),
		(found : #Map[String, Json], member : (String, data.Shape)) -> #Map[String, Json] {
			read(member.1, prefix <> strings.to_upper(member.0), #True(), variable)
			|> (#Some(value)) { maps.insert(found, member.0, value) }
			 & (#None()) { found }
		},
	)
}

// The JSON of the variables with this name, or '#None' if there are none. A record that is required is there even if
// none of its variables is, so that each missing one is reported.
read = (shape : data.Shape, name : String, required : Bool, variable : (String) -> Option[String]) -> Option[Json] {
	shape
	|> (data.#Named(_, _, inner)) { read(inner, name, required, variable) }
	 & (data.#Noted(inner, data.#Default(_))) { read(inner, name, #False(), variable) }
	 & (data.#Noted(inner, _)) { read(inner, name, required, variable) }
	 & (data.#Nullable(inner)) { read(inner, name, #False(), variable) }
	 & (data.#Object(members)) {
		found = record_of(members, name <> "_", variable)
		@if(maps.is_empty(found) && not(required), #None(), #Some(found))
	 }
	 // Data that contains itself does not come from variables.
	 & (data.#Lazy(_)) { #None() }
	 & (_) {
		variable(name) |> (#Some(text)) { #Some(value_of(shape, text)) } & (#None()) { #None() }
	 }
}

// The JSON that a text stands for where the data has this shape. A text that does not fit stays a string, so that the
// schema says what it expected.
value_of = (shape : data.Shape, text : String) -> Json {
	plain(shape)
	|> (data.#Text()) { text }
	 & (data.#Boolean()) {
		text |> ("true") { #True() } & ("false") { #False() } & (_) { text }
	 }
	 & (data.#Integer()) { integer(text) }
	 & (data.#Number()) {
		strings.parse_float(text) |> (#Some(number)) { number } & (#None()) { text }
	 }
	 & (data.#Choice(values)) { @if(arrays.contains(values, text), text, integer(text)) }
	 & (data.#Nullable(inner)) { value_of(inner, text) }
	 & (data.#Sequence(element)) {
		arrays.map(parts(text), (part : String) -> Json { value_of(element, part) })
	 }
	 & (data.#Tuple(elements)) {
		arrays.map(
			arrays.indexed(parts(text)),
			(part : (Int, String)) -> Json {
				part.0 < arrays.length(elements)
				|> (#True()) { value_of(arrays.at(elements, part.0), part.1) }
				 & (#False()) { part.1 }
			},
		)
	 }
	 & (_) {
		catch(() { json.parse(text) }) |> (#Ok(found)) { found } & (#Error(_)) { text }
	 }
}

integer = (text : String) -> Json {
	strings.parse_int(text) |> (#Some(number)) { number } & (#None()) { text }
}

// The values of a sequence, which commas separate.
parts = (text : String) -> Array[String] {
	@if(
		strings.trim(text) == "",
		arrays.of(),
		arrays.map(strings.split(text, ","), (part : String) -> String { strings.trim(part) }),
	)
}

// The issue with the name of the variable in place of the path in the data.
named = (issue : data.#Issue, prefix : String) -> data.#Issue {
	path = strings.skip(issue.path, 2)
	name = prefix <> strings.replace(strings.to_upper(path), ".", "_")
	message = @if(issue.message == "This member is required.", "This variable is required.", issue.message)
	data.#Issue(path = @if(name == "", issue.path, name), message = message)
}
