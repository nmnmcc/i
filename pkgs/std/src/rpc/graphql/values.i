// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The data of i as values of GraphQL, and back. The names of members differ, one of several cases is an object with the
// name of the case, and a tuple is an object with its positions.
//
// Not for other packages: import 'std/rpc/graphql'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Set) = std/collections/sets,
	(if, not, show, to_int) = std/core,
	(#Null, Json) = std/data/json,
	std/data/math,
	std/data/regex,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Constant, #Items, #List, #Literal, #Members, #Name, #Required, #Use) = std/rpc/graphql/documents,
	(#Enum, #Input) = std/rpc/graphql/types,
)

(
	#Misfit(..),
	#Reader(..),
	#Shallow(..),
	misfit,
	read,
	read_members,
	write,
	write_members,
	from_json,
	to_json,
	public_path,
	own_path,
	from_answer,
)

// #Misfit says what is wrong with a value that is given.
#Misfit = (message = String)

// misfit raises '#Misfit' for what is wrong at a place.
misfit = (place : String, message : String) { raise(#Misfit(message = place <> ": " <> message)) }

// ---- Data that is given ----

// A #Reader is how values are read. 'use' answers for a variable at a place where a type is expected, with null if its
// value is not known yet. In variables, which are JSON, 'is_json' says that a constant is written as a text.
#Reader = [N](schema = types.#Types, use = (String, documents.Type, String) <- (..N) -> Option[Json], is_json = Bool)

// read returns the data that a value of a type stands for, or '#None' if it is a variable that has no value. 'place'
// says where the value is. It raises '#Misfit' for a value that does not fit.
read = [N](reader : #Reader[(..N)], type : documents.Type, value : documents.Value, place : String) -> Option[Json] {
	expected = () { misfit(place, "Expected " <> documents.type_text(type) <> ", but found " <> documents.value_text(value) <> ".") }
	(type, value)
	|> ((_, #Use(name))) { reader.use(name, type, place) }
	 & ((#Required(_), #Literal(#Null()))) { expected() }
	 & ((#Required(needed), _)) { read(reader, needed, value, place) }
	 & ((_, #Literal(#Null()))) { #Some(#Null()) }
	 & ((#List(element), #Items(items))) {
		#Some(arrays.map_indexed(items, (index : Int, item : documents.Value) -> Json {
			item_place = place <> "[" <> show(index) <> "]"
			(read(reader, element, item, item_place), element)
			|> ((#Some(data), _)) { data }
			 & ((#None(), _ : #Required)) { misfit(item_place, "This value is required.") }
			 & ((#None(), _)) { #Null() }
		}))
	 }
	 & ((#List(element), _)) {
		options.map(read(reader, element, value, place), (data : Json) -> Json { arrays.of(data) })
	 }
	 & ((#Name("JSON"), _)) { #Some(any_data(reader, value, place)) }
	 & ((#Name(name), _)) {
		(types.form_of(reader.schema, name), value)
		|> ((#Some(_ : types.#Scalar), #Literal(literal))) {
			#Some(options.default_with(scalar(name, literal, reader.is_json), expected))
		}
		 & ((#Some(#Enum(values = names)), #Constant(chosen))) { @if(arrays.contains(names, chosen), #Some(chosen), expected()) }
		 & ((#Some(#Enum(values = names)), #Literal(chosen : String))) {
			@if(reader.is_json && arrays.contains(names, chosen), #Some(chosen), expected())
		 }
		 & ((#Some(#Input(kind = "cases", fields)), #Members(members))) { #Some(read_case(reader, name, fields, members, place)) }
		 & ((#Some(#Input(kind = "positions", fields)), #Members(members))) {
			data = read_members(reader, name, fields, members, place)
			#Some(arrays.map(fields, (field : types.#Argument) -> Json { maps.get_or(data, field.member, #Null()) }))
		 }
		 & ((#Some(#Input(kind = "members", fields)), #Members(members))) { #Some(read_members(reader, name, fields, members, place)) }
		 & (_) { expected() }
	 }
}

// read_members returns the members of the data that the members of a value stand for, such as the arguments of a field.
// 'owner' is what has them. It raises '#Misfit' for a member that is given twice, that there is not, or that is
// missing.
read_members = [N](
	reader  : #Reader[(..N)],
	owner   : String,
	fields  : Array[types.#Argument],
	members : Array[(String, documents.Value)],
	place   : String,
) -> #Map[String, Json] {
	_ = arrays.fold(members, sets.empty(), (seen : #Set[String], (name : String, _ : documents.Value)) -> #Set[String] {
		_ = argument_named(fields, owner, name, place)
		@if(sets.contains(seen, name), misfit(member_place(place, name), "This is given twice."), ())
		sets.add(seen, name)
	})
	arrays.choose(fields, (field : types.#Argument) -> Option[(String, Json)] {
		field_place = member_place(place, field.name)
		data = arrays.find(members, ((name, _)) { name == field.name })
			|> options.flat_map(((_, value)) { read(reader, field.type, value, field_place) })
		data
		|> (#Some(value)) { #Some((field.member, value)) }
		 & (#None()) {
			@if(
				types.is_required(field.type),
				misfit(field_place, "This is required, and of the type " <> documents.type_text(field.type) <> "."),
				@if(field.is_open, #Some((field.member, #Null())), #None()),
			)
		 }
	})
	|> maps.from_array
}

member_place = (place : String, name : String) -> String { @if(place == "", name, place <> "." <> name) }

argument_named = (fields : Array[types.#Argument], owner : String, name : String, place : String) -> types.#Argument {
	arrays.find(fields, (field : types.#Argument) -> Bool { field.name == name })
	|> (#Some(field)) { field }
	 & (#None()) { misfit(member_place(place, name), owner <> " has no such name.") }
}

// read_case returns the one of several cases that a value with exactly one member stands for.
read_case = [N](
	reader  : #Reader[(..N)],
	owner   : String,
	fields  : Array[types.#Argument],
	members : Array[(String, documents.Value)],
	place   : String,
) -> Json {
	@if(arrays.length(members) == 1, (), misfit(place, owner <> " needs exactly one member."))
	(name, value) = arrays.at(members, 0)
	field = argument_named(fields, owner, name, place)
	read(reader, #Required(field.type), value, member_place(place, name))
	|> (#Some(data : #Map[String, Json])) -> Json { maps.insert(data, "$type", field.member) }
	 & (#Some(#True())) -> Json { field.member }
	 // A variable whose value is not known yet.
	 & (#Some(#Null())) -> Json { #Null() }
	 & (_) -> Json { misfit(member_place(place, name), "This is required, and cannot be false.") }
}

// scalar returns the data for a value of a scalar, if the value is one. A number that JSON writes with a fraction of
// zero is a whole one.
scalar = (name : String, value : Json, is_json : Bool) -> Option[Json] {
	(name, value)
	|> (("Boolean", _ : Bool)) { #Some(value) }
	 & (("String", _ : String)) { #Some(value) }
	 & (("Long", _ : Int)) { #Some(value) }
	 & (("Int", number : Int)) { @if(number >= -2147483648 && number <= 2147483647, #Some(value), #None()) }
	 & ((_ : "Int" | "Long", number : Float)) {
		@if(
			is_json && math.floor(number) == number && math.abs(number) < 9007199254740992.0,
			scalar(name, to_int(number), is_json),
			#None(),
		)
	 }
	 & (("Float", _ : Int | Float)) { #Some(value) }
	 & (_) { #None() }
}

// any_data returns the data of a value of the type 'JSON', in which a variable can be, too.
any_data = [N](reader : #Reader[(..N)], value : documents.Value, place : String) -> Json {
	value
	|> (#Use(name)) { reader.use(name, #Name("JSON"), place) |> options.default_value(#Null()) }
	 & (#Literal(data)) { data }
	 & (#Constant(name)) { name }
	 & (#Items(items)) { arrays.map(items, (item : documents.Value) -> Json { any_data(reader, item, place) }) }
	 & (#Members(members)) {
		maps.from_array(arrays.map(members, ((name : String, member : documents.Value)) -> (String, Json) {
			(name, any_data(reader, member, place))
		}))
	 }
}

// ---- Data to give ----

// write returns the value of a type that stands for data.
write = (schema : types.#Types, type : documents.Type, value : Json) -> documents.Value {
	(type, value)
	|> ((_, #Null())) { #Literal(#Null()) }
	 & ((#Required(needed), _)) { write(schema, needed, value) }
	 & ((#List(element), items : Array[Json])) {
		#Items(arrays.map(items, (item : Json) -> documents.Value { write(schema, element, item) }))
	 }
	 & ((#Name(name), _)) {
		(types.form_of(schema, name), value)
		|> ((#Some(_ : #Enum), chosen : String)) { #Constant(chosen) }
		 & ((#Some(#Input(kind = "cases", fields)), _)) { write_case(schema, fields, value) }
		 & ((#Some(#Input(kind = "positions", fields)), items : Array[Json])) {
			#Members(arrays.map(arrays.zip(fields, items), ((field : types.#Argument, item : Json)) -> (String, documents.Value) {
				(field.name, write(schema, field.type, item))
			}))
		 }
		 & ((#Some(#Input(kind = "members", fields)), members : #Map[String, Json])) { #Members(write_members(schema, fields, members)) }
		 & (_) { from_json(value) }
	 }
	 & (_) { from_json(value) }
}

// write_members returns the members of the value that stand for the members of data.
write_members = (schema : types.#Types, fields : Array[types.#Argument], members : #Map[String, Json]) -> Array[(String, documents.Value)] {
	arrays.choose(fields, (field : types.#Argument) -> Option[(String, documents.Value)] {
		options.map(maps.get(members, field.member), (member : Json) -> (String, documents.Value) {
			(field.name, write(schema, field.type, member))
		})
	})
}

write_case = (schema : types.#Types, fields : Array[types.#Argument], value : Json) -> documents.Value {
	(case, content) = value
		|> (name : String) -> (String, Json) { (name, #True()) }
		 & (_) -> (String, Json) { (json.get(value, "$type") |> (#Some(name : String)) { name } & (_) { "" }, value) }
	arrays.find(fields, (field : types.#Argument) -> Bool { field.member == case })
	|> (#Some(field)) { #Members(arrays.of((field.name, write(schema, field.type, content)))) }
	 & (#None()) { from_json(value) }
}

// from_json returns the value that writes data, without the help of a type.
from_json : (Json) -> documents.Value =
	  (items : Array[Json]) { #Items(arrays.map(items, from_json)) }
	& (members : #Map[String, Json]) {
		#Members(arrays.map(maps.to_array(members), ((name : String, member : Json)) -> (String, documents.Value) {
			(name, from_json(member))
		}))
	}
	& (value) { #Literal(value) }

// to_json returns the JSON of a value without variables. It panics for a variable.
to_json : (documents.Value) -> Json =
	  (#Use(name)) { panic("values.to_json: the variable '" <> name <> "' has no value here.") }
	& (#Literal(data)) { data }
	& (#Constant(name)) { name }
	& (#Items(items)) { arrays.map(items, to_json) }
	& (#Members(members)) {
		maps.from_array(arrays.map(members, ((name : String, member : documents.Value)) -> (String, Json) { (name, to_json(member)) }))
	}

// ---- Places ----

// public_path returns the place of an issue in an input, such as "$.tags[0].due_at", as a place in the arguments of a
// field. An input that is no record is the argument 'value'.
public_path = (schema : types.#Types, fields : Array[types.#Argument], is_record : Bool, path : String) -> String {
	full = @if(is_record, path, "$.value" <> strings.skip(path, 1))
	renamed(schema, fields, full, from = (field) { field.member }, to = (field) { field.name })
}

// own_path returns the place in the input that a place in the arguments of a field stands for.
own_path = (schema : types.#Types, fields : Array[types.#Argument], is_record : Bool, path : String) -> String {
	own = renamed(schema, fields, path, from = (field) { field.name }, to = (field) { field.member })
	@if(is_record, own, "$" <> strings.skip(own, strings.length("$.value")))
}

renamed = (
	schema : types.#Types,
	fields : Array[types.#Argument],
	path   : String,
	from   : (types.#Argument) -> String,
	to     : (types.#Argument) -> String,
) -> String {
	parts = regex.find_all(path, "^\\$|\\.([^.\\[]+)|\\[[^\\]]*\\]")
	arrays.fold(parts, ("", fields), (state : (String, Array[types.#Argument]), part : regex.#Match) -> (String, Array[types.#Argument]) {
		(text, known) = state
		arrays.find(known, (field : types.#Argument) -> Bool { from(field) == arrays.at(part.groups, 0) })
		|> (#Some(field)) { (text <> "." <> to(field), members_in(schema, types.name_of(field.type))) }
		 & (#None()) { (text <> part.text, known) }
	}).0
}

members_in = (schema : types.#Types, name : String) -> Array[types.#Argument] {
	types.form_of(schema, name)
	|> (#Some(#Input(kind = "cases", fields))) {
		arrays.flat_map(fields, (field : types.#Argument) -> Array[types.#Argument] { members_in(schema, types.name_of(field.type)) })
	}
	 & (#Some(#Input(fields, ..))) { fields }
	 & (_) { arrays.of() }
}

// ---- Data that was answered ----

// #Shallow says that an answer ends where its data goes on, because the request did not ask for more levels.
#Shallow = (type = String)

// from_answer returns the data that an answer of a type stands for. The answer has all the members that the type has.
// It raises '#Shallow' for an answer that ends where its data goes on.
from_answer = (schema : types.#Types, type : documents.Type, value : Json) -> Json {
	(type, value)
	|> ((_, #Null())) { #Null() }
	 & ((#Required(needed), _)) { from_answer(schema, needed, value) }
	 & ((#List(element), items : Array[Json])) { arrays.map(items, (item : Json) -> Json { from_answer(schema, element, item) }) }
	 & ((#Name(name), members : #Map[String, Json])) {
		types.form_of(schema, name)
		|> (#Some(types.#Union(cases))) {
			arrays.find(cases, ((_ : String, case_type : String)) -> Bool { maps.get(members, "__typename") == #Some(case_type) })
			|> (#Some((case, case_type))) {
				from_answer(schema, #Name(case_type), members)
				|> (data : #Map[String, Json]) -> Json { @if(maps.is_empty(data), case, maps.insert(data, "$type", case)) }
				 & (data) -> Json { data }
			}
			 & (#None()) { value }
		}
		 & (#Some(types.#Object(kind, fields))) {
			// A type without members has a field that says nothing.
			own = arrays.filter(fields, (field : types.#Field) -> Bool { field.member != "" })
			@if(maps.keys(members) == arrays.of("__typename") && not(arrays.is_empty(own)), raise(#Shallow(type = name)), ())
			data = arrays.choose(own, (field : types.#Field) -> Option[(String, Json)] {
				options.map(maps.get(members, field.name), (member : Json) -> (String, Json) {
					(field.member, from_answer(schema, field.type, member))
				})
			})
			kind
			|> ("members") -> Json { maps.from_array(data) }
			 & ("positions") -> Json { arrays.map(data, ((_ : String, member : Json)) -> Json { member }) }
		 }
		 & (_) { value }
	 }
	 & (_) { value }
}
