// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The types of GraphQL that follow from procedures. They are data, from which the rest of 'std/rpc/graphql' checks,
// answers, and writes requests.
//
// A nominal type and data that 'schemas.named' names have that name. Other data has the name of its place: the member
// 'size' of a 'Book' is a 'BookSize'. Data that is given rather than answered is an 'input' of GraphQL, whose name ends
// with "Input".
//
// Not for other packages: import 'std/rpc/graphql'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	(if, not, show) = std/core,
	(Json) = std/data/json,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(#None, #Some, Option) = std/options,
	std/rpc,
	(#List, #Name, #Required) = std/rpc/graphql/documents,
)

(
	#Types(..),
	#Definition(..),
	Form,
	#Scalar(..),
	#Enum(..),
	#Object(..),
	#Union(..),
	#Input(..),
	#Field(..),
	#Argument(..),
	public_name,
	pascal_name,
	root_of,
	of,
	is_required,
	form_of,
	field_in,
	objects_in,
	has_fields,
	can_be_given,
	name_of,
)

// #Types is the types of a server, by their names.
#Types = (named = #Map[String, #Definition])

// A #Definition is a type, with its name and what describes it.
#Definition = (name = String, description = String, form = Form)

// Form is what a type is.
Form = #Scalar | #Enum | #Object | #Union | #Input

// A #Scalar is a type of single values. 'url' is the address of a document that says what the values are, if the type
// is not one of GraphQL itself.
#Scalar = (url = Option[String])

// An #Enum is a type whose values are these names.
#Enum = (values = Array[String])

// An #Object is data that is answered: members, or the elements of a tuple.
#Object = (kind = "members" | "positions", fields = Array[#Field])

// A #Union is each case of the data with the name of its type.
#Union = (cases = Array[(String, String)])

// An #Input is data that is given: members, the elements of a tuple, or exactly one of several cases.
#Input = (kind = "members" | "positions" | "cases", fields = Array[#Argument])

// A #Field is a field of a type. 'member' is the name in the data, or that of a procedure or a link.
#Field = (name = String, member = String, description = String, arguments = Array[#Argument], type = documents.Type)

// An #Argument is an argument of a field, or a member of an input. 'default' is as the schema writes it. 'is_open' says
// that the data needs the member although it can be null.
#Argument = (
	name        = String,
	member      = String,
	description = String,
	type        = documents.Type,
	default     = Option[Json],
	is_open     = Bool,
)

// ---- Names ----

// public_name returns a name of i as GraphQL writes it: "created_at" is "createdAt". A position has an underscore
// before it.
public_name = (name : String) -> String {
	words = arrays.filter(regex.split(name, "[^0-9A-Za-z]+"), (word : String) -> Bool { word != "" })
	joined = schemas.to_camel_case(strings.join(words, "_"))
	@if(regex.is_match(joined, "^[0-9]"), "_" <> joined, joined)
}

// pascal_name returns a name of i as GraphQL writes the name of a type: "created_at" is "CreatedAt".
pascal_name = (name : String) -> String {
	public = public_name(name)
	strings.to_upper(strings.take(public, 1)) <> strings.skip(public, 1)
}

// case_field returns the name of the member of an input that stands for a case: "NoSuchBook" is "noSuchBook".
case_field = (name : String) -> String {
	public = public_name(name)
	strings.to_lower(strings.take(public, 1)) <> strings.skip(public, 1)
}

// ---- Making types ----

// Found is the types that are known so far. 'owners' says whose each name is, and 'notes' has what was said about each
// type.
Found = (named = #Map[String, #Definition], owners = #Map[String, String], notes = #Map[String, Array[String]])

// A #Making is the making of types. 'links' has the fields that a type has besides its data, by the name of the type,
// and 'function' is what asks for the types, which the message of a panic names.
#Making = (read = () -> Found, change = ((Found) -> Found) -> (), links = Array[(String, rpc.#About)], function = String)

// Place is what an anonymous type is called, and what tells it apart from others.
Place = (name = String, owner = String)

scalars = arrays.of(
	("Boolean", "True or false.", #None()),
	("Float", "A number with 64 bits, which can have a fraction.", #None()),
	("Int", "A whole number with 32 bits.", #None()),
	("JSON", "Any data, as JSON writes it.", #Some("https://www.rfc-editor.org/rfc/rfc8259")),
	("Long", "A whole number with 64 bits.", #Some("https://www.rfc-editor.org/rfc/rfc8259#section-6")),
	("String", "A text.", #None()),
)

// root_of returns the name of the type at which a document begins an operation of this kind.
root_of : (documents.Kind) -> String =
	  ("query") { "Query" }
	& ("mutation") { "Mutation" }
	& ("subscription") { "Subscription" }

// of returns the types of these procedures, and of links, which are given by the name of the type that has each, and
// what it asks for. It panics where GraphQL cannot write them, such as for two types with one name. 'function' is what
// asks for the types, which the message of a panic names.
of = (procedures : Array[rpc.#About], function : String, links : Array[(String, rpc.#About)] = arrays.of()) -> #Types {
	known = arrays.map(scalars, ((name : String, description : String, url : Option[String])) -> (String, #Definition) {
		(name, #Definition(name = name, description = description, form = #Scalar(url = url)))
	})
	reserved = arrays.append(arrays.map(known, ((name, _)) { name }), arrays.of("ID", "Mutation", "Query", "Subscription"))
	start = (
		named  = maps.from_array(known),
		owners = maps.from_array(arrays.map(reserved, (name : String) -> (String, String) { (name, "") })),
		notes  = maps.empty(),
	)
	states.cell(start, (read : () -> Found, write : (Found) -> (), _ : ((Found) -> Found) -> Found) -> #Types {
		change = (step : (Found) -> Found) { write(step(read())) }
		making = #Making(read = read, change = change, links = links, function = function)
		roots = arrays.choose(arrays.of("query", "mutation", "subscription"), (kind : documents.Kind) -> Option[#Definition] {
			own = arrays.filter(procedures, (about) { about.kind == kind })
			name = root_of(kind)
			fields = arrays.map(own, (about) { field_of(making, about, "") })
			@if(arrays.is_empty(own) && kind != "query", #None(), {
				form = #Object(kind = "members", fields = some_fields(making, name, fields))
				#Some(#Definition(name = name, description = "", form = form))
			})
		})
		arrays.each(links, ((owner, about)) {
			@if(
				options.is_some(maps.get(read().named, owner)),
				(),
				panic(function <> ": '" <> owner <> "' has a link '" <> about.name <> "', but no procedure answers with one."),
			)
		})
		noted = maps.map(read().named, (definition : #Definition) -> #Definition {
			// What is said about a type is said about every use of it, so a text for one use is only about that one.
			maps.get(read().notes, definition.name)
			|> (#Some(notes)) {
				@if(arrays.length(notes) == 1, #Definition(..definition, description = arrays.at(notes, 0)), definition)
			}
			 & (#None()) { definition }
		})
		#Types(named = arrays.fold(roots, noted, (named, root) { maps.insert(named, root.name, root) }))
	})
}

// define returns the type with this name, which 'make' makes unless it is known. Data of two origins can share a name
// if it is the same.
define = (making : #Making, name : String, owner : String, note : String, make : () -> Form) -> documents.Type {
	making.change((found : Found) -> Found {
		notes = maps.get(found.notes, name) |> options.default_value(arrays.of())
		(..found, notes = maps.insert(found.notes, name, arrays.distinct(arrays.append(notes, arrays.of(note)))))
	})
	found = making.read()
	maps.get(found.owners, name)
	|> (#Some(known_owner)) {
		is_same = maps.get(found.named, name)
			|> (#Some(definition)) { known_owner == owner || definition.form == make() }
			 & (#None()) { known_owner == owner }
		@if(
			is_same,
			(),
			panic(making.function <> ": two types have the name '" <> name <> "'. Give one of them another name with 'schemas.named'."),
		)
	}
	 & (#None()) {
		making.change((found : Found) -> Found { (..found, owners = maps.insert(found.owners, name, owner)) })
		form = make()
		definition = #Definition(name = name, description = "", form = form)
		making.change((found : Found) -> Found { (..found, named = maps.insert(found.named, name, definition)) })
		()
	 }
	#Required(#Name(name))
}

// some_fields returns the fields of a type, which has one at least, and no two with one name.
some_fields = (making : #Making, owner : String, fields : Array[#Field]) -> Array[#Field] {
	distinct_names(making, owner, arrays.map(fields, (field) { field.name }))
	@if(arrays.is_empty(fields), arrays.of(#Field(
		name        = "_",
		member      = "",
		description = "Nothing. A type needs a field.",
		arguments   = arrays.of(),
		type        = #Name("Boolean"),
	)), fields)
}

distinct_names = (making : #Making, owner : String, names : Array[String]) -> () {
	arrays.each(names, (name) {
		@if(
			regex.is_match(name, "^[_A-Za-z][_0-9A-Za-z]*$"),
			(),
			panic(making.function <> ": '" <> owner <> "' has a member whose name '" <> name <> "' GraphQL cannot write."),
		)
	})
	@if(
		arrays.length(arrays.distinct(names)) == arrays.length(names),
		(),
		panic(making.function <> ": two members of '" <> owner <> "' have the same name in GraphQL."),
	)
}

// field_of returns the field of a procedure or a link. It can be null only if something can go wrong.
field_of = (making : #Making, about : rpc.#About, owner : String) -> #Field {
	name = owner <> pascal_name(about.name)
	type = output(making, about.output, (name = name, owner = name <> " answer"), "")
	descriptions = arrays.filter(arrays.of(about.summary, failures_of(about)), (text) { text != "" })
	#Field(
		name        = public_name(about.name),
		member      = about.name,
		description = strings.join(descriptions, "\n\n"),
		arguments   = arguments_of(making, about.input, name),
		type        = @if(arrays.is_empty(about.errors), type, optional(type)),
	)
}

// failures_of returns what can go wrong, which a type of GraphQL cannot say.
failures_of = (about : rpc.#About) -> String {
	names = arrays.flat_map(about.errors, ((status : Int, shape : schemas.Shape)) -> Array[String] {
		cases = schemas.plain(shape)
			|> (schemas.#Union(cases)) { arrays.map(cases, ((case, _)) { case }) }
			 & (_) { arrays.of(options.default_value(schemas.shape_name(shape), "")) }
		arrays.map(cases, (name) { name <> " (" <> show(status) <> ")" })
	})
	@if(arrays.is_empty(names), "", "Errors: " <> strings.join(names, ", ") <> ".")
}

// optional returns the type that can be null.
optional : (documents.Type) -> documents.Type = (#Required(inner)) { inner } & (type) { type }

// is_required reports whether a type cannot be null.
is_required : (documents.Type) -> Bool = (_ : #Required) { #True() } & (_) { #False() }

// note_of returns the text that describes this use of the data.
note_of : (schemas.Shape) -> String =
	  (schemas.#Noted(_, schemas.#Description(text))) { text }
	& (schemas.#Noted(inner, _)) { note_of(inner) }
	& (schemas.#Nullable(inner)) { note_of(inner) }
	& (_) { "" }

// ---- Data that is answered ----

output = (making : #Making, shape : schemas.Shape, place : Place, note : String) -> documents.Type {
	shape
	|> (schemas.#Object(members)) {
		@if(arrays.is_empty(members), #Required(#Name("JSON")), define(making, place.name, place.owner, note, () -> Form {
			object(making, place.name, "members", members)
		}))
	}
	 & (schemas.#Tuple(items)) {
		define(making, place.name, place.owner, note, () -> Form { object(making, place.name, "positions", positions(items)) })
	 }
	 & (schemas.#Union(cases)) {
		@if(all_empty(cases), names_only(making, cases, place, note), define(making, place.name, place.owner, note, () -> Form {
			#Union(cases = arrays.map(cases, ((case : String, shape : schemas.Shape)) -> (String, String) {
				members = schemas.members(shape) |> options.default_value(arrays.of())
				form = () -> Form { object(making, pascal_name(case), "members", members) }
				type = define(making, pascal_name(case), place.owner <> "." <> case, "", form)
				(case, name_of(type))
			}))
		}))
	 }
	 & (schemas.#Nullable(inner)) { optional(output(making, inner, place, note)) }
	 & (schemas.#Sequence(element)) { #Required(#List(output(making, element, place, ""))) }
	 & (schemas.#Lazy(later)) { output(making, later(), place, note) }
	 & (schemas.#Named(name, identity = owner, shape = inner)) {
		output(making, inner, (name = pascal_name(name), owner = owner), note)
	 }
	 & (schemas.#Noted(inner, annotation)) {
		@if(schemas.is_small(shape), #Required(#Name("Int")), output(making, inner, place, text_or(annotation, note)))
	 }
	 & (data) { plain(making, data, place, note) }
}

object = (making : #Making, name : String, kind : "members" | "positions", members : Array[(String, schemas.Shape)]) -> #Object {
	fields = arrays.map(members, ((member : String, shape : schemas.Shape)) -> #Field {
		#Field(
			name        = public_name(member),
			member      = member,
			description = note_of(shape),
			arguments   = arrays.of(),
			type        = output(making, shape, member_place(name, member), ""),
		)
	})
	links = arrays.filter(making.links, ((owner, _)) { owner == name })
	linked = arrays.map(links, ((_, about)) { field_of(making, about, name) })
	#Object(kind = kind, fields = some_fields(making, name, arrays.append(fields, linked)))
}

// member_place returns the place of a member of the type 'name'.
member_place = (name : String, member : String) -> Place { (name = name <> pascal_name(member), owner = name <> "." <> member) }

positions = (items : Array[schemas.Shape]) -> Array[(String, schemas.Shape)] {
	arrays.map_indexed(items, (index : Int, item : schemas.Shape) -> (String, schemas.Shape) { (show(index), item) })
}

all_empty = (cases : Array[(String, schemas.Shape)]) -> Bool {
	arrays.all(cases, ((_, shape)) { schemas.is_nothing(shape) })
}

names_only = (making : #Making, cases : Array[(String, schemas.Shape)], place : Place, note : String) -> documents.Type {
	enum(making, arrays.map(cases, ((case, _)) { case }), place, note)
}

enum = (making : #Making, values : Array[String], place : Place, note : String) -> documents.Type {
	define(making, place.name, place.owner, note, () -> Form { #Enum(values = values) })
}

// text_or returns the text of a description, or 'text' for another note. The last text is the one nearest to the type.
text_or = (note : schemas.Note, text : String) -> String {
	note |> (schemas.#Description(description)) { description } & (_) { text }
}

// plain returns the type of data without members, which is the same whether it is given or answered.
plain = (making : #Making, shape : schemas.Shape, place : Place, note : String) -> documents.Type {
	shape
	|> (schemas.#Boolean()) { #Required(#Name("Boolean")) }
	 & (schemas.#Integer()) { #Required(#Name("Long")) }
	 & (schemas.#Number()) { #Required(#Name("Float")) }
	 & (schemas.#Text()) { #Required(#Name("String")) }
	 & (schemas.#Anything()) { #Name("JSON") }
	 & (schemas.#Choice(values)) {
		texts = arrays.choose(values, (value : Json) -> Option[String] { value |> (text : String) { #Some(text) } & (_) { #None() } })
		all_names = arrays.all(texts, (text) {
			regex.is_match(text, "^[_A-Za-z][_0-9A-Za-z]*$") && not(arrays.contains(arrays.of("true", "false", "null"), text))
		})
		all_whole = arrays.all(values, (value : Json) -> Bool { value |> (_ : Int) { #True() } & (_) { #False() } })
		@if(
			arrays.length(texts) == arrays.length(values),
			@if(all_names, enum(making, texts, place, note), #Required(#Name("String"))),
			#Required(#Name(@if(all_whole, "Long", "JSON"))),
		)
	 }
	 & (_) { #Required(#Name("JSON")) }
}

// ---- Data that is given ----

input = (making : #Making, shape : schemas.Shape, place : Place, note : String) -> documents.Type {
	input_type = (kind : "members" | "positions" | "cases", fields : () -> Array[#Argument]) -> documents.Type {
		name = @if(strings.ends_with(place.name, "Input"), place.name, place.name <> "Input")
		define(making, name, place.owner <> " given", note, () -> Form {
			arguments = fields()
			distinct_names(making, name, arrays.map(arguments, (argument) { argument.name }))
			#Input(kind = kind, fields = arguments)
		})
	}
	shape
	|> (schemas.#Object(members)) {
		@if(arrays.is_empty(members), #Required(#Name("JSON")), input_type("members", () -> Array[#Argument] {
			arrays.map(members, (member : (String, schemas.Shape)) -> #Argument { argument(making, member, place.name) })
		}))
	}
	 & (schemas.#Tuple(items)) {
		input_type("positions", () -> Array[#Argument] {
			arrays.map(positions(items), (item : (String, schemas.Shape)) -> #Argument { argument(making, item, place.name) })
		})
	 }
	 & (schemas.#Union(cases)) {
		@if(all_empty(cases), names_only(making, cases, place, note), input_type("cases", () -> Array[#Argument] {
			arrays.map(cases, ((case : String, shape : schemas.Shape)) -> #Argument {
				type = @if(
					schemas.is_nothing(shape),
					#Name("Boolean"),
					optional(input(making, shape, (name = pascal_name(case), owner = place.owner <> "." <> case), "")),
				)
				#Argument(name = case_field(case), member = case, description = "", type = type, default = #None(), is_open = #False())
			})
		}))
	 }
	 & (schemas.#Nullable(inner)) { optional(input(making, inner, place, note)) }
	 & (schemas.#Sequence(element)) { #Required(#List(input(making, element, place, ""))) }
	 & (schemas.#Lazy(later)) { input(making, later(), place, note) }
	 & (schemas.#Named(name, identity = owner, shape = inner)) {
		input(making, inner, (name = pascal_name(name), owner = owner), note)
	 }
	 & (schemas.#Noted(inner, annotation)) {
		@if(schemas.is_small(shape), #Required(#Name("Int")), input(making, inner, place, text_or(annotation, note)))
	 }
	 & (data) { plain(making, data, place, note) }
}

// arguments_of returns the arguments that hold an input: its members, or else a single one, 'value'.
arguments_of = (making : #Making, shape : schemas.Shape, name : String) -> Array[#Argument] {
	members = schemas.members(shape) |> options.default_value(arrays.of(("value", shape)))
	arguments = arrays.map(members, (member : (String, schemas.Shape)) -> #Argument { argument(making, member, name) })
	distinct_names(making, name, arrays.map(arguments, (argument) { argument.name }))
	arguments
}

argument = (making : #Making, member : (String, schemas.Shape), name : String) -> #Argument {
	(member_name, shape) = member
	type = input(making, shape, member_place(name, member_name), "")
	defaults = arrays.choose(schemas.notes(shape), (schemas.#Default(value)) -> Option[Json] { #Some(value) } & (_) { #None() })
	#Argument(
		name        = public_name(member_name),
		member      = member_name,
		description = note_of(shape),
		type        = @if(schemas.is_omissible(shape), optional(type), type),
		default     = arrays.first(defaults),
		is_open     = not(is_required(type)) && not(schemas.is_omissible(shape)),
	)
}

// ---- Using types ----

// form_of returns what the type with the name is, if there is one.
form_of = (types : #Types, name : String) -> Option[Form] {
	options.map(maps.get(types.named, name), (definition : #Definition) -> Form { definition.form })
}

// typename_field and 'meta_fields' are the fields that every document can ask for, although no type lists them.
typename_field = #Field(
	name        = "__typename",
	member      = "",
	description = "The name of the type.",
	arguments   = arrays.of(),
	type        = #Required(#Name("String")),
)

meta_fields = arrays.of(
	#Field(
		name        = "__schema",
		member      = "",
		description = "The types that a document can use.",
		arguments   = arrays.of(),
		type        = #Required(#Name("__Schema")),
	),
	#Field(
		name        = "__type",
		member      = "",
		description = "The type with this name.",
		arguments = arrays.of(#Argument(
			name        = "name",
			member      = "name",
			description = "",
			type        = #Required(#Name("String")),
			default     = #None(),
			is_open     = #False(),
		)),
		type = #Name("__Type"),
	),
)

// field_in returns the field of a type with this name, if it has one.
field_in = (types : #Types, owner : String, name : String) -> Option[#Field] {
	is_wanted = (field : #Field) -> Bool { field.name == name }
	form_of(types, owner)
	|> (#Some(_ : #Object | #Union) ? name == "__typename") { #Some(typename_field) }
	 & (#Some(#Object(fields, ..))) {
		arrays.find(fields, is_wanted)
		|> (#None() ? owner == "Query") { arrays.find(meta_fields, is_wanted) }
		 & (found) { found }
	 }
	 & (_) { #None() }
}

// objects_in returns the names of the types without cases that data of this type can have.
objects_in = (types : #Types, name : String) -> Array[String] {
	form_of(types, name)
	|> (#Some(_ : #Object)) { arrays.of(name) }
	 & (#Some(#Union(cases))) { arrays.map(cases, ((_ : String, type : String)) -> String { type }) }
	 & (_) { arrays.of() }
}

// has_fields reports whether a document has to say which fields of the type it asks for.
has_fields = (types : #Types, name : String) -> Bool {
	form_of(types, name) |> (#Some(_ : #Object | #Union)) { #True() } & (_) { #False() }
}

// can_be_given reports whether data of this type can be given.
can_be_given = (types : #Types, name : String) -> Bool {
	form_of(types, name) |> (#Some(_ : #Scalar | #Enum | #Input)) { #True() } & (_) { #False() }
}

// name_of returns the name in a type, whatever is around it.
name_of : (documents.Type) -> String =
	  (#Name(name)) { name }
	& (#List(element)) { name_of(element) }
	& (#Required(inner)) { name_of(inner) }
