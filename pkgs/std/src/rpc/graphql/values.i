// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The data of i as values of GraphQL, and back. The names of members differ, one of several cases is an object with the
// name of the case, and a tuple is an object with its positions.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, not, show, to_int) = std/core,
	(#Null, Json) = std/data/json,
	std/data/math,
	std/data/regex,
	std/data/strings,
	(raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Constant, #Items, #List, #Literal, #Members, #Name, #Required, #Use, Type, Value, type_text, value_text) =
		std/rpc/graphql/documents,
	(#Argument, #Enum, #Input, #Object, #Scalar, #Types, #Union, form_of, is_required, name_of) = std/rpc/graphql/types,
)

(
	#Misfit(..),
	misfit,
	#Reader(..),
	read,
	read_members,
	write,
	write_members,
	value_of,
	json_of,
	public_path,
	own_path,
	#Shallow(..),
	answered,
)

// What is wrong with a value that is given.
#Misfit = (message = String)

misfit = (place : String, message : String) { raise(#Misfit(message = place <> ": " <> message)) }

// ---- Data that is given ----

// How values are read. 'use' answers for a variable at a place where a type is expected, with null if its value is not
// known yet. In variables, which are JSON, 'is_json' says that a constant is written as a text.
#Reader = [N](types = #Types, use = (String, Type, String) <- (..N) -> Option[Json], is_json = Bool)

// The data that a value of a type stands for, or '#None' if it is a variable that has no value. 'place' says where the
// value is.
read = [N](reader : #Reader[(..N)], type : Type, value : Value, place : String) -> Option[Json] {
	expected = () { misfit(place, "Expected " <> type_text(type) <> ", but found " <> value_text(value) <> ".") }
	(type, value)
	|> ((_, #Use(name))) { reader.use(name, type, place) }
	 & ((#Required(_), #Literal(#Null()))) { expected() }
	 & ((#Required(needed), _)) { read(reader, needed, value, place) }
	 & ((_, #Literal(#Null()))) { #Some(#Null()) }
	 & ((#List(element), #Items(items))) {
		#Some(arrays.map_indexed(items, (index : Int, item : Value) -> Json {
			own = place <> "[" <> show(index) <> "]"
			(read(reader, element, item, own), element)
			|> ((#Some(found), _)) { found }
			 & ((#None(), _ : #Required)) { misfit(own, "This value is required.") }
			 & ((#None(), _)) { #Null() }
		}))
	 }
	 & ((#List(element), _)) {
		options.map(read(reader, element, value, place), (found : Json) -> Json { arrays.of(found) })
	 }
	 & ((#Name("JSON"), _)) { #Some(free(reader, value, place)) }
	 & ((#Name(name), _)) {
		(form_of(reader.types, name), value)
		|> ((#Some(_ : #Scalar), #Literal(literal))) {
			scalar(name, literal, reader.is_json) |> (#Some(found)) { #Some(found) } & (#None()) { expected() }
		}
		 & ((#Some(#Enum(values)), #Constant(chosen))) { @if(arrays.contains(values, chosen), #Some(chosen), expected()) }
		 & ((#Some(#Enum(values)), #Literal(chosen : String))) {
			@if(reader.is_json && arrays.contains(values, chosen), #Some(chosen), expected())
		 }
		 & ((#Some(#Input(kind = "cases", fields)), #Members(members))) { #Some(read_case(reader, name, fields, members, place)) }
		 & ((#Some(#Input(kind = "positions", fields)), #Members(members))) {
			found = read_members(reader, name, fields, members, place)
			#Some(arrays.map(fields, (field : #Argument) -> Json { maps.get(found, field.member) |> options.default_value(#Null()) }))
		 }
		 & ((#Some(#Input(kind = "members", fields)), #Members(members))) { #Some(read_members(reader, name, fields, members, place)) }
		 & (_) { expected() }
	 }
}

// The members of the data that the members of a value stand for, such as the arguments of a field.
read_members = [N](
	reader  : #Reader[(..N)],
	owner   : String,
	fields  : Array[#Argument],
	members : Array[(String, Value)],
	place   : String,
) -> #Map[String, Json] {
	arrays.each_indexed(members, (index : Int, member : (String, Value)) {
		name = member.0
		_ = named(fields, owner, name, place)
		earlier = arrays.take(members, index)
		@if(
			arrays.exists(earlier, (other : (String, Value)) -> Bool { other.0 == name }),
			misfit(within(place, name), "This is given twice."),
			(),
		)
	})
	arrays.choose(fields, (field : #Argument) -> Option[(String, Json)] {
		own = within(place, field.name)
		arrays.find(members, (member : (String, Value)) -> Bool { member.0 == field.name })
		|> (#Some(member)) { read(reader, field.type, member.1, own) }
		 & (#None()) { #None() }
		|> (#Some(value)) { #Some((field.member, value)) }
		 & (#None()) {
			@if(
				is_required(field.type),
				misfit(own, "This is required, and of the type " <> type_text(field.type) <> "."),
				@if(field.is_open, #Some((field.member, #Null())), #None()),
			)
		 }
	})
	|> maps.from_array
}

within = (place : String, name : String) -> String { @if(place == "", name, place <> "." <> name) }

named = (fields : Array[#Argument], owner : String, name : String, place : String) -> #Argument {
	arrays.find(fields, (field : #Argument) -> Bool { field.name == name })
	|> (#Some(field)) { field }
	 & (#None()) { misfit(within(place, name), owner <> " has no such name.") }
}

// The one of several cases that a value with exactly one member stands for.
read_case = [N](
	reader  : #Reader[(..N)],
	owner   : String,
	fields  : Array[#Argument],
	members : Array[(String, Value)],
	place   : String,
) -> Json {
	@if(arrays.length(members) == 1, (), misfit(place, owner <> " needs exactly one member."))
	(name, value) = arrays.at(members, 0)
	field = named(fields, owner, name, place)
	read(reader, #Required(field.type), value, within(place, name))
	|> (#Some(found : #Map[String, Json])) -> Json { maps.insert(found, "$type", field.member) }
	 & (#Some(#True())) -> Json { field.member }
	 // A variable whose value is not known yet.
	 & (#Some(#Null())) -> Json { #Null() }
	 & (_) -> Json { misfit(within(place, name), "This is required, and cannot be false.") }
}

// The data for a value of a scalar. A number that JSON writes with a fraction of zero is a whole one.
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

// Any data, in which a variable can be, too.
free = [N](reader : #Reader[(..N)], value : Value, place : String) -> Json {
	value
	|> (#Use(name)) { reader.use(name, #Name("JSON"), place) |> options.default_value(#Null()) }
	 & (#Literal(found)) { found }
	 & (#Constant(name)) { name }
	 & (#Items(items)) { arrays.map(items, (item : Value) -> Json { free(reader, item, place) }) }
	 & (#Members(members)) {
		maps.from_array(arrays.map(members, ((name : String, value : Value)) -> (String, Json) { (name, free(reader, value, place)) }))
	 }
}

// ---- Data to give ----

// The value of a type that stands for data.
write = (types : #Types, type : Type, value : Json) -> Value {
	(type, value)
	|> ((_, #Null())) { #Literal(#Null()) }
	 & ((#Required(needed), _)) { write(types, needed, value) }
	 & ((#List(element), items : Array[Json])) { #Items(arrays.map(items, (item : Json) -> Value { write(types, element, item) })) }
	 & ((#Name(name), _)) {
		(form_of(types, name), value)
		|> ((#Some(_ : #Enum), chosen : String)) { #Constant(chosen) }
		 & ((#Some(#Input(kind = "cases", fields)), _)) { write_case(types, fields, value) }
		 & ((#Some(#Input(kind = "positions", fields)), items : Array[Json])) {
			#Members(arrays.map(arrays.zip(fields, items), ((field : #Argument, item : Json)) -> (String, Value) {
				(field.name, write(types, field.type, item))
			}))
		 }
		 & ((#Some(#Input(kind = "members", fields)), members : #Map[String, Json])) { #Members(write_members(types, fields, members)) }
		 & (_) { value_of(value) }
	 }
	 & (_) { value_of(value) }
}

write_members = (types : #Types, fields : Array[#Argument], members : #Map[String, Json]) -> Array[(String, Value)] {
	arrays.choose(fields, (field : #Argument) -> Option[(String, Value)] {
		options.map(maps.get(members, field.member), (member : Json) -> (String, Value) { (field.name, write(types, field.type, member)) })
	})
}

write_case = (types : #Types, fields : Array[#Argument], value : Json) -> Value {
	(case, content) = value
		|> (name : String) -> (String, Json) { (name, #True()) }
		 & (_) -> (String, Json) { (json.get(value, "$type") |> (#Some(name : String)) { name } & (_) { "" }, value) }
	arrays.find(fields, (field : #Argument) -> Bool { field.member == case })
	|> (#Some(field)) { #Members(arrays.of((field.name, write(types, field.type, content)))) }
	 & (#None()) { value_of(value) }
}

value_of = (value : Json) -> Value {
	value
	|> (items : Array[Json]) { #Items(arrays.map(items, value_of)) }
	 & (members : #Map[String, Json]) {
		#Members(arrays.map(maps.to_array(members), ((name : String, member : Json)) -> (String, Value) { (name, value_of(member)) }))
	 }
	 & (_) { #Literal(value) }
}

// The JSON of a value without variables.
json_of = (value : Value) -> Json {
	value
	|> (#Use(name)) { panic("graphql: the variable '" <> name <> "' has no value here.") }
	 & (#Literal(found)) { found }
	 & (#Constant(name)) { name }
	 & (#Items(items)) { arrays.map(items, json_of) }
	 & (#Members(members)) {
		maps.from_array(arrays.map(members, ((name : String, value : Value)) -> (String, Json) { (name, json_of(value)) }))
	 }
}

// ---- Places ----

// The place of an issue in an input, such as "$.tags[0].due_at", as a place in the arguments of a field. An input that
// is no record is the argument 'value'.
public_path = (types : #Types, fields : Array[#Argument], is_record : Bool, path : String) -> String {
	full = @if(is_record, path, "$.value" <> strings.skip(path, 1))
	renamed(types, fields, full, (field : #Argument) -> String { field.member }, (field : #Argument) -> String { field.name })
}

// The same place in the input.
own_path = (types : #Types, fields : Array[#Argument], is_record : Bool, path : String) -> String {
	own = renamed(types, fields, path, (field : #Argument) -> String { field.name }, (field : #Argument) -> String { field.member })
	@if(is_record, own, "$" <> strings.skip(own, strings.length("$.value")))
}

renamed = (
	types  : #Types,
	fields : Array[#Argument],
	path   : String,
	from   : (#Argument) -> String,
	to     : (#Argument) -> String,
) -> String {
	parts = regex.find_all(path, "^\\$|\\.([^.\\[]+)|\\[[^\\]]*\\]")
	arrays.fold(parts, ("", fields), (state : (String, Array[#Argument]), part : regex.#Match) -> (String, Array[#Argument]) {
		(text, known) = state
		arrays.find(known, (field : #Argument) -> Bool { from(field) == arrays.at(part.groups, 0) })
		|> (#Some(field)) { (text <> "." <> to(field), members_in(types, name_of(field.type))) }
		 & (#None()) { (text <> part.text, known) }
	}).0
}

members_in = (types : #Types, name : String) -> Array[#Argument] {
	form_of(types, name)
	|> (#Some(#Input(kind = "cases", fields))) {
		arrays.flat_map(fields, (field : #Argument) -> Array[#Argument] { members_in(types, name_of(field.type)) })
	}
	 & (#Some(#Input(fields, ..))) { fields }
	 & (_) { arrays.of() }
}

// ---- Data that was answered ----

// The answer ends where its data goes on, because the request did not ask for more levels.
#Shallow = (type = String)

// The data that an answer of a type stands for. The answer has all the members that the type has.
answered = (types : #Types, type : Type, value : Json) -> Json {
	(type, value)
	|> ((_, #Null())) { #Null() }
	 & ((#Required(needed), _)) { answered(types, needed, value) }
	 & ((#List(element), items : Array[Json])) { arrays.map(items, (item : Json) -> Json { answered(types, element, item) }) }
	 & ((#Name(name), members : #Map[String, Json])) {
		form_of(types, name)
		|> (#Some(#Union(cases))) {
			arrays.find(cases, ((_ : String, type : String)) -> Bool { maps.get(members, "__typename") == #Some(type) })
			|> (#Some((case, type))) {
				answered(types, #Name(type), members)
				|> (own : #Map[String, Json]) -> Json { @if(maps.is_empty(own), case, maps.insert(own, "$type", case)) }
				 & (other) -> Json { other }
			}
			 & (#None()) { value }
		}
		 & (#Some(#Object(kind, fields))) {
			// A type without members has a field that says nothing.
			own = arrays.filter(fields, (field : types.#Field) -> Bool { field.member != "" })
			@if(maps.keys(members) == arrays.of("__typename") && not(arrays.is_empty(own)), raise(#Shallow(type = name)), ())
			found = arrays.choose(own, (field : types.#Field) -> Option[(String, Json)] {
				options.map(maps.get(members, field.name), (member : Json) -> (String, Json) { (field.member, answered(types, field.type, member)) })
			})
			kind
			|> ("members") -> Json { maps.from_array(found) }
			 & ("positions") -> Json { arrays.map(found, ((_ : String, member : Json)) -> Json { member }) }
		 }
		 & (_) { value }
	 }
	 & (_) { value }
}
