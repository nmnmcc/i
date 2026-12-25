// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The types of GraphQL that follow from procedures. They are data, from which the rest of 'std/graphql' checks, answers,
// and writes requests.
//
// A nominal type and data that 'schema.named' names have that name. Other data has the name of its place: the member
// 'size' of a 'Book' is a 'BookSize'. Data that is given rather than answered is an 'input' of GraphQL, whose name ends
// with "Input".

(
	std/arrays,
	(if, not, show) = std/core,
	(#List, #Name, #Required, Kind, Type) = std/graphql/documents,
	(Json) = std/json,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	std/regex,
	(#About) = std/rpc,
	data = std/schema,
	std/states,
	std/strings,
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
	types_of,
	root_of,
	form_of,
	field_in,
	objects_in,
	has_fields,
	is_given,
	name_of,
	is_required,
	public_name,
	type_name,
)

// The types by their names.
#Types = (named = #Map[String, #Definition])

#Definition = (name = String, description = String, form = Form)

Form = #Scalar | #Enum | #Object | #Union | #Input

// 'url' is the address of a document that says what the values are, if the type is not one of GraphQL itself.
#Scalar = (url = Option[String])

#Enum = (values = Array[String])

// Data that is answered: members, or the elements of a tuple.
#Object = (kind = "members" | "positions", fields = Array[#Field])

// Each case of the data with the name of its type.
#Union = (cases = Array[(String, String)])

// Data that is given: members, the elements of a tuple, or exactly one of several cases.
#Input = (kind = "members" | "positions" | "cases", fields = Array[#Argument])

// 'member' is the name in the data, or that of a procedure or a link.
#Field = (name = String, member = String, description = String, arguments = Array[#Argument], type = Type)

// 'default' is as the schema writes it. 'is_open' says that the data needs the member although it can be null.
#Argument = (
	name        = String,
	member      = String,
	description = String,
	type        = Type,
	default     = Option[Json],
	is_open     = Bool,
)

// ---- Names ----

// A name of i as GraphQL writes it: "created_at" is "createdAt". A position has an underscore before it.
public_name = (name : String) -> String {
	words = arrays.filter(regex.split(name, "[^0-9A-Za-z]+"), (word : String) -> Bool { word != "" })
	joined = data.camel_case(strings.join(words, "_"))
	@if(regex.is_match(joined, "^[0-9]"), "_" <> joined, joined)
}

// The same name for a type: "created_at" is "CreatedAt".
type_name = (name : String) -> String {
	public = public_name(name)
	strings.to_upper(strings.take(public, 1)) <> strings.skip(public, 1)
}

// A name of a case for a member: "NoSuchBook" is "noSuchBook".
case_field = (name : String) -> String {
	public = public_name(name)
	strings.to_lower(strings.take(public, 1)) <> strings.skip(public, 1)
}

// ---- Making types ----

// The types that are known so far. 'owners' says whose each name is, and 'notes' has what was said about each type.
Found = (named = #Map[String, #Definition], owners = #Map[String, String], notes = #Map[String, Array[String]])

// 'links' has the fields that a type has besides its data, by the name of the type.
#Making = (read = () -> Found, change = ((Found) -> Found) -> (), links = Array[(String, #About)])

// What an anonymous type is called, and what tells it apart from others.
Place = (name = String, owner = String)

scalars = arrays.of(
	("Boolean", "True or false.", #None()),
	("Float", "A number with 64 bits, which can have a fraction.", #None()),
	("Int", "A whole number with 32 bits.", #None()),
	("JSON", "Any data, as JSON writes it.", #Some("https://www.rfc-editor.org/rfc/rfc8259")),
	("Long", "A whole number with 64 bits.", #Some("https://www.rfc-editor.org/rfc/rfc8259#section-6")),
	("String", "A text.", #None()),
)

// The names of the types that a document begins with.
root_of = (kind : Kind) -> String {
	kind |> ("query") { "Query" } & ("mutation") { "Mutation" } & ("subscription") { "Subscription" }
}

// The types of these procedures, and of links: the name of the type that has each, and what it asks for.
types_of = (procedures : Array[#About], links : Array[(String, #About)] = arrays.of()) -> #Types {
	known = arrays.map(scalars, ((name : String, description : String, url : Option[String])) -> (String, #Definition) {
		(name, #Definition(name = name, description = description, form = #Scalar(url = url)))
	})
	reserved = arrays.append(arrays.map(known, (entry : (String, #Definition)) -> String { entry.0 }), arrays.of("ID", "Mutation", "Query", "Subscription"))
	start = (
		named  = maps.of_array(known),
		owners = maps.of_array(arrays.map(reserved, (name : String) -> (String, String) { (name, "") })),
		notes  = maps.empty(),
	)
	states.cell(start, (read : () -> Found, write : (Found) -> (), _ : ((Found) -> Found) -> Found) -> #Types {
		making = #Making(read = read, change = (step : (Found) -> Found) { write(step(read())) }, links = links)
		roots = arrays.choose(arrays.of("query", "mutation", "subscription"), (kind : Kind) -> Option[#Definition] {
			own = arrays.filter(procedures, (about : #About) -> Bool { about.kind == kind })
			name = root_of(kind)
			fields = arrays.map(own, (about : #About) -> #Field { field_of(making, about, "") })
			@if(
				arrays.is_empty(own) && kind != "query",
				#None(),
				#Some(#Definition(name = name, description = "", form = #Object(kind = "members", fields = some_fields(name, fields)))),
			)
		})
		arrays.each(links, ((owner : String, about : #About)) {
			@if(
				options.is_some(maps.get(read().named, owner)),
				(),
				panic("graphql: '" <> owner <> "' has a link '" <> about.name <> "', but no procedure answers with one."),
			)
		})
		all = maps.map_values(read().named, (definition : #Definition) -> #Definition {
			// What is said about a type is said about every use of it, so a text for one use is only about that one.
			maps.get(read().notes, definition.name)
			|> (#Some(notes)) {
				@if(arrays.length(notes) == 1, #Definition(..definition, description = arrays.at(notes, 0)), definition)
			}
			 & (#None()) { definition }
		})
		#Types(named = arrays.fold(roots, all, (all : #Map[String, #Definition], root : #Definition) -> #Map[String, #Definition] {
			maps.insert(all, root.name, root)
		}))
	})
}

// The type with this name, which 'make' makes unless it is known. Data of two origins can share a name if it is the
// same.
define = (making : #Making, name : String, owner : String, note : String, make : () -> Form) -> Type {
	making.change((found : Found) -> Found {
		notes = maps.get(found.notes, name) |> options.default_value(arrays.of())
		(
			named  = found.named,
			owners = found.owners,
			notes  = maps.insert(found.notes, name, arrays.distinct(arrays.append(notes, arrays.of(note)))),
		)
	})
	found = making.read()
	maps.get(found.owners, name)
	|> (#Some(known)) {
		is_same = maps.get(found.named, name)
			|> (#Some(definition)) { known == owner || definition.form == make() }
			 & (#None()) { known == owner }
		@if(is_same, (), panic("graphql: two types have the name '" <> name <> "'. Give one of them another name with 'schema.named'."))
	}
	 & (#None()) {
		making.change((found : Found) -> Found {
			(named = found.named, owners = maps.insert(found.owners, name, owner), notes = found.notes)
		})
		form = make()
		making.change((found : Found) -> Found {
			definition = #Definition(name = name, description = "", form = form)
			(named = maps.insert(found.named, name, definition), owners = found.owners, notes = found.notes)
		})
		()
	 }
	#Required(#Name(name))
}

// The fields of a type, which has one at least, and no two with one name.
some_fields = (owner : String, fields : Array[#Field]) -> Array[#Field] {
	distinct_names(owner, arrays.map(fields, (field : #Field) -> String { field.name }))
	@if(arrays.is_empty(fields), arrays.of(#Field(
		name        = "_",
		member      = "",
		description = "Nothing. A type needs a field.",
		arguments   = arrays.of(),
		type        = #Name("Boolean"),
	)), fields)
}

distinct_names = (owner : String, names : Array[String]) -> () {
	arrays.each(names, (name : String) {
		@if(
			regex.is_match(name, "^[_A-Za-z][_0-9A-Za-z]*$"),
			(),
			panic("graphql: '" <> owner <> "' has a member whose name '" <> name <> "' GraphQL cannot write."),
		)
	})
	@if(
		arrays.length(arrays.distinct(names)) == arrays.length(names),
		(),
		panic("graphql: two members of '" <> owner <> "' have the same name in GraphQL."),
	)
}

// The field of a procedure or a link. It can be null only if something can go wrong.
field_of = (making : #Making, about : #About, owner : String) -> #Field {
	name = owner <> type_name(about.name)
	type = output(making, about.output, (name = name, owner = name <> " answer"), "")
	#Field(
		name        = public_name(about.name),
		member      = about.name,
		description = strings.join(arrays.filter(arrays.of(about.summary, failures_of(about)), (text : String) -> Bool { text != "" }), "\n\n"),
		arguments   = arguments_of(making, about.input, name),
		type        = @if(arrays.is_empty(about.errors), type, optional(type)),
	)
}

// What can go wrong, which a type of GraphQL cannot say.
failures_of = (about : #About) -> String {
	names = arrays.flat_map(about.errors, ((status : Int, shape : data.Shape)) -> Array[String] {
		cases = data.plain(shape)
			|> (data.#Union(cases)) { arrays.map(cases, (case : (String, data.Shape)) -> String { case.0 }) }
			 & (_) { arrays.of(data.shape_name(shape)) }
		arrays.map(cases, (name : String) -> String { name <> " (" <> show(status) <> ")" })
	})
	@if(arrays.is_empty(names), "", "Errors: " <> strings.join(names, ", ") <> ".")
}

optional = (type : Type) -> Type { type |> (#Required(inner)) { inner } & (_) { type } }

is_required = (type : Type) -> Bool { type |> (_ : #Required) { #True() } & (_) { #False() } }

// The text that describes this use of the data.
note_of = (shape : data.Shape) -> String {
	shape
	|> (data.#Noted(_, data.#Description(text))) { text }
	 & (data.#Noted(inner, _)) { note_of(inner) }
	 & (data.#Nullable(inner)) { note_of(inner) }
	 & (_) { "" }
}

// ---- Data that is answered ----

output = (making : #Making, shape : data.Shape, place : Place, note : String) -> Type {
	shape
	|> (data.#Object(members)) {
		@if(arrays.is_empty(members), #Required(#Name("JSON")), define(making, place.name, place.owner, note, () -> Form {
			object(making, place.name, "members", members)
		}))
	}
	 & (data.#Tuple(items)) {
		define(making, place.name, place.owner, note, () -> Form { object(making, place.name, "positions", positions(items)) })
	 }
	 & (data.#Union(cases)) {
		@if(all_empty(cases), names_only(making, cases, place, note), define(making, place.name, place.owner, note, () -> Form {
			#Union(cases = arrays.map(cases, ((case : String, shape : data.Shape)) -> (String, String) {
				members = data.members(shape) |> options.default_value(arrays.of())
				type = define(making, type_name(case), place.owner <> "." <> case, "", () -> Form { object(making, type_name(case), "members", members) })
				(case, name_of(type))
			}))
		}))
	 }
	 & (data.#Nullable(inner)) { optional(output(making, inner, place, note)) }
	 & (data.#Sequence(element)) { #Required(#List(output(making, element, place, ""))) }
	 & (data.#Lazy(later)) { output(making, later(), place, note) }
	 & (data.#Named(name, owner, inner)) { output(making, inner, (name = type_name(name), owner = owner), note) }
	 & (data.#Noted(inner, other)) { @if(is_small(shape), #Required(#Name("Int")), output(making, inner, place, text_or(other, note))) }
	 & (other) { plain(making, other, place, note) }
}

object = (making : #Making, name : String, kind : "members" | "positions", members : Array[(String, data.Shape)]) -> #Object {
	own = arrays.map(members, ((member : String, shape : data.Shape)) -> #Field {
		#Field(
			name        = public_name(member),
			member      = member,
			description = note_of(shape),
			arguments   = arrays.of(),
			type        = output(making, shape, within(name, member), ""),
		)
	})
	links = arrays.filter(making.links, (link : (String, #About)) -> Bool { link.0 == name })
	linked = arrays.map(links, (link : (String, #About)) -> #Field { field_of(making, link.1, name) })
	#Object(kind = kind, fields = some_fields(name, arrays.append(own, linked)))
}

within = (name : String, member : String) -> Place { (name = name <> type_name(member), owner = name <> "." <> member) }

positions = (items : Array[data.Shape]) -> Array[(String, data.Shape)] {
	arrays.map_indexed(items, (index : Int, item : data.Shape) -> (String, data.Shape) { (show(index), item) })
}

all_empty = (cases : Array[(String, data.Shape)]) -> Bool {
	arrays.forall(cases, (case : (String, data.Shape)) -> Bool { data.members(case.1) == #Some(arrays.of()) })
}

names_only = (making : #Making, cases : Array[(String, data.Shape)], place : Place, note : String) -> Type {
	enum(making, arrays.map(cases, (case : (String, data.Shape)) -> String { case.0 }), place, note)
}

enum = (making : #Making, values : Array[String], place : Place, note : String) -> Type {
	define(making, place.name, place.owner, note, () -> Form { #Enum(values = values) })
}

// The last text is the one nearest to the type.
text_or = (note : data.Note, text : String) -> String { note |> (data.#Description(own)) { own } & (_) { text } }

// Data without members, which is the same whether it is given or answered.
plain = (making : #Making, shape : data.Shape, place : Place, note : String) -> Type {
	shape
	|> (data.#Boolean()) { #Required(#Name("Boolean")) }
	 & (data.#Integer()) { #Required(#Name("Long")) }
	 & (data.#Number()) { #Required(#Name("Float")) }
	 & (data.#Text()) { #Required(#Name("String")) }
	 & (data.#Anything()) { #Name("JSON") }
	 & (data.#Choice(values)) {
		texts = arrays.choose(values, (value : Json) -> Option[String] { value |> (text : String) { #Some(text) } & (_) { #None() } })
		are_names = arrays.forall(texts, (text : String) -> Bool {
			regex.is_match(text, "^[_A-Za-z][_0-9A-Za-z]*$") && not(arrays.contains(arrays.of("true", "false", "null"), text))
		})
		whole = arrays.forall(values, (value : Json) -> Bool { value |> (_ : Int) { #True() } & (_) { #False() } })
		@if(
			arrays.length(texts) == arrays.length(values),
			@if(are_names, enum(making, texts, place, note), #Required(#Name("String"))),
			#Required(#Name(@if(whole, "Long", "JSON"))),
		)
	 }
	 & (_) { #Required(#Name("JSON")) }
}

// Whether data is an integer whose bounds say that it has 32 bits.
is_small = (shape : data.Shape) -> Bool {
	notes = notes_of(shape)
	data.plain(shape) == data.#Integer()
		&& arrays.exists(notes, (data.#Minimum(bound : Int)) -> Bool { bound >= -2147483648 } & (_) -> Bool { #False() })
		&& arrays.exists(notes, (data.#Maximum(bound : Int)) -> Bool { bound <= 2147483647 } & (_) -> Bool { #False() })
}

notes_of = (shape : data.Shape) -> Array[data.Note] {
	shape
	|> (data.#Noted(inner, note)) { arrays.append(arrays.of(note), notes_of(inner)) }
	 & (data.#Named(_, _, inner)) { notes_of(inner) }
	 & (_) { arrays.of() }
}

// ---- Data that is given ----

input = (making : #Making, shape : data.Shape, place : Place, note : String) -> Type {
	given = (kind : "members" | "positions" | "cases", fields : () -> Array[#Argument]) -> Type {
		name = @if(strings.ends_with(place.name, "Input"), place.name, place.name <> "Input")
		define(making, name, place.owner <> " given", note, () -> Form {
			own = fields()
			distinct_names(name, arrays.map(own, (field : #Argument) -> String { field.name }))
			#Input(kind = kind, fields = own)
		})
	}
	shape
	|> (data.#Object(members)) {
		@if(arrays.is_empty(members), #Required(#Name("JSON")), given("members", () -> Array[#Argument] {
			arrays.map(members, (member : (String, data.Shape)) -> #Argument { argument(making, member, place.name) })
		}))
	}
	 & (data.#Tuple(items)) {
		given("positions", () -> Array[#Argument] {
			arrays.map(positions(items), (item : (String, data.Shape)) -> #Argument { argument(making, item, place.name) })
		})
	 }
	 & (data.#Union(cases)) {
		@if(all_empty(cases), names_only(making, cases, place, note), given("cases", () -> Array[#Argument] {
			arrays.map(cases, ((case : String, shape : data.Shape)) -> #Argument {
				type = @if(
					data.members(shape) == #Some(arrays.of()),
					#Name("Boolean"),
					optional(input(making, shape, (name = type_name(case), owner = place.owner <> "." <> case), "")),
				)
				#Argument(name = case_field(case), member = case, description = "", type = type, default = #None(), is_open = #False())
			})
		}))
	 }
	 & (data.#Nullable(inner)) { optional(input(making, inner, place, note)) }
	 & (data.#Sequence(element)) { #Required(#List(input(making, element, place, ""))) }
	 & (data.#Lazy(later)) { input(making, later(), place, note) }
	 & (data.#Named(name, owner, inner)) { input(making, inner, (name = type_name(name), owner = owner), note) }
	 & (data.#Noted(inner, other)) { @if(is_small(shape), #Required(#Name("Int")), input(making, inner, place, text_or(other, note))) }
	 & (other) { plain(making, other, place, note) }
}

// The arguments that hold an input: its members, or else a single one, 'value'.
arguments_of = (making : #Making, shape : data.Shape, name : String) -> Array[#Argument] {
	members = data.members(shape) |> options.default_value(arrays.of(("value", shape)))
	found = arrays.map(members, (member : (String, data.Shape)) -> #Argument { argument(making, member, name) })
	distinct_names(name, arrays.map(found, (field : #Argument) -> String { field.name }))
	found
}

argument = (making : #Making, member : (String, data.Shape), name : String) -> #Argument {
	(own, shape) = member
	type = input(making, shape, within(name, own), "")
	default = arrays.find(notes_of(shape), (data.#Default(_)) -> Bool { #True() } & (_) -> Bool { #False() })
	#Argument(
		name        = public_name(own),
		member      = own,
		description = note_of(shape),
		type        = @if(data.omissible(shape), optional(type), type),
		default     = default |> (#Some(data.#Default(value))) { #Some(value) } & (_) { #None() },
		is_open     = not(is_required(type)) && not(data.omissible(shape)),
	)
}

// ---- Using types ----

form_of = (types : #Types, name : String) -> Option[Form] {
	options.map(maps.get(types.named, name), (definition : #Definition) -> Form { definition.form })
}

// The fields that every document can ask for, although no type lists them.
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

// The field of a type with this name.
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

// The types without cases that data of this type can have.
objects_in = (types : #Types, name : String) -> Array[String] {
	form_of(types, name)
	|> (#Some(_ : #Object)) { arrays.of(name) }
	 & (#Some(#Union(cases))) { arrays.map(cases, ((_ : String, type : String)) -> String { type }) }
	 & (_) { arrays.of() }
}

// Whether a document has to say which fields it asks for.
has_fields = (types : #Types, name : String) -> Bool {
	form_of(types, name) |> (#Some(_ : #Object | #Union)) { #True() } & (_) { #False() }
}

// Whether data of this type can be given.
is_given = (types : #Types, name : String) -> Bool {
	form_of(types, name) |> (#Some(_ : #Scalar | #Enum | #Input)) { #True() } & (_) { #False() }
}

// The name in a type, whatever is around it.
name_of = (type : Type) -> String {
	type |> (#Name(name)) { name } & (#List(element)) { name_of(element) } & (#Required(inner)) { name_of(inner) }
}
