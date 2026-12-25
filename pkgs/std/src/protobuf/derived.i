// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The messages of Protocol Buffers that follow from schemas. A field has the number of its place in the data, from 1.
//
// A nominal type and data that 'schema.named' names are messages of the package. Other data is defined within the message
// that has it, with the name of its place: the member 'size' of a 'Book' is a 'Book.Size'. What a field cannot hold by
// itself, such as an array of arrays, is a message with the only field 'value'.

(
	std/arrays,
	(if, not, show) = std/core,
	(Json) = std/json,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(#Definitions, #Dictionary, #Enum, #Field, #Message, #Reference, Label, Scalar, Type, nothing, pascal_case, snake_case) = std/protobuf/definitions,
	std/regex,
	data = std/schema,
	std/sets,
	std/states,
	std/strings,
)

(
	#Making(..),
	making,
	message_of,
	within,
)

// The definitions that are known so far. 'owners' says whose each name is, so that two origins cannot share one.
Known = (definitions = #Definitions, owners = #Map[String, String], count = Int)

#Making = (package = String, read = () -> Known, change = ((Known) -> Known) -> ())

// What data without a name is called, and what tells it apart from other data.
Place = (name = String, owner = String)

// The definitions that 'body' asks for, all in one package.
making = [A, N](package : String, body : (#Making) <- (..N) -> A) -> (#Definitions, A) {
	start : Known = (
		definitions = #Definitions(..nothing, packages = sets.of_array(arrays.of("google.protobuf", package))),
		owners      = maps.empty(),
		count       = 0,
	)
	states.cell(start, (read : () -> Known, write : (Known) -> (), _ : ((Known) -> Known) -> Known) -> (#Definitions, A) {
		result = body(#Making(package = package, read = read, change = (step : (Known) -> Known) { write(step(read())) }))
		(read().definitions, result)
	})
}

within = (owner : String, name : String) -> String { @if(owner == "", name, owner <> "." <> name) }

// The name of the message that holds data of this shape, which is at this place.
message_of = (making : #Making, shape : data.Shape, name : String) -> String {
	place = (name = within(making.package, name), owner = name)
	@if(is_message(shape), value_of(making, shape, place).1, #None())
	|> (#Reference(name)) { name }
	 & (_) { wrapper(making, shape, place) }
}

// Whether data has a message of its own.
is_message = (shape : data.Shape) -> Bool {
	seen(shape) |> (_ : data.#Object | data.#Tuple) { #True() } & (data.#Union(cases)) { not(all_empty(cases)) } & (_) { #False() }
}

// The shape without its names, its constraints, and what makes it later.
seen = (shape : data.Shape) -> data.Shape {
	data.plain(shape) |> (data.#Lazy(later)) { seen(later()) } & (found) { found }
}

all_empty = (cases : Array[(String, data.Shape)]) -> Bool {
	arrays.forall(cases, (case : (String, data.Shape)) -> Bool { data.members(case.1) == #Some(arrays.of()) })
}

// Defines something with this name unless it is known, and returns the name. Data of two origins can share a name if it
// is the same.
define = [A](
	making   : #Making,
	place    : Place,
	known    : (#Definitions) -> #Map[String, A],
	make     : (Int) -> A,
	add      : (#Definitions, A) -> #Definitions,
	is_equal : (A, A) -> Bool,
) -> Type {
	state = making.read()
	insert = () -> () {
		making.change((now : Known) -> Known {
			(definitions = now.definitions, owners = maps.insert(now.owners, place.name, place.owner), count = now.count + 1)
		})
		made = make(state.count)
		making.change((now : Known) -> Known { (definitions = add(now.definitions, made), owners = now.owners, count = now.count) })
	}
	maps.get(state.owners, place.name)
	|> (#None()) { insert() }
	 & (#Some(owner) ? owner == place.owner) { () }
	 & (_) {
		is_known = maps.get(known(state.definitions), place.name) |> (#Some(found)) { is_equal(found, make(0)) } & (#None()) { #False() }
		@if(is_known, (), panic("protobuf: two types have the name '" <> place.name <> "'. Give one of them another name with 'schema.named'."))
	 }
	#Reference(place.name)
}

define_message = (making : #Making, place : Place, comment : String, fields : () -> Array[#Field]) -> Type {
	define(
		making,
		place,
		(known : #Definitions) -> #Map[String, #Message] { known.messages },
		(order : Int) -> #Message {
			made = fields()
			names = arrays.map(made, (field : #Field) -> String { field.name })
			@if(
				arrays.length(arrays.distinct(names)) == arrays.length(names),
				(),
				panic("protobuf: two members of '" <> place.name <> "' have the same name in Protocol Buffers."),
			)
			#Message(name = place.name, comment = comment, order = order, fields = made)
		},
		(known : #Definitions, made : #Message) -> #Definitions { #Definitions(..known, messages = maps.insert(known.messages, place.name, made)) },
		(a : #Message, b : #Message) -> Bool { a.fields == b.fields },
	)
}

define_enum = (making : #Making, place : Place, comment : String, names : Array[String]) -> Type {
	prefix = strings.to_upper(snake_case(options.default_value(arrays.last(strings.split(place.name, ".")), ""))) <> "_"
	values = arrays.map(arrays.append(arrays.of("unspecified"), names), (name : String) -> String { prefix <> strings.to_upper(snake_case(name)) })
	@if(
		arrays.length(arrays.distinct(values)) == arrays.length(values),
		(),
		panic("protobuf: two values of '" <> place.name <> "' have the same name in Protocol Buffers."),
	)
	define(
		making,
		place,
		(known : #Definitions) -> #Map[String, #Enum] { known.enums },
		(order : Int) -> #Enum {
			#Enum(name = place.name, comment = comment, order = order, values = arrays.map_indexed(values, (index : Int, name : String) -> (String, Int) { (name, index) }))
		},
		(known : #Definitions, made : #Enum) -> #Definitions { #Definitions(..known, enums = maps.insert(known.enums, place.name, made)) },
		(a : #Enum, b : #Enum) -> Bool { a.values == b.values },
	)
}

// The text that describes this use of data.
comment_of = (shape : data.Shape) -> String {
	shape
	|> (data.#Noted(_, data.#Description(text))) { text }
	 & (data.#Noted(inner, _)) { comment_of(inner) }
	 & (data.#Nullable(inner)) { comment_of(inner) }
	 & (_) { "" }
}

// A field for data of this shape, which is a member of the message at 'owner'.
field_of = (making : #Making, owner : Place, member : String, number : Int, shape : data.Shape, choice : String) -> #Field {
	place = (name = owner.name <> "." <> pascal_case(member), owner = owner.owner <> "." <> member)
	(label, type) = value_of(making, shape, place)
	(own_label, own_type) = @if(choice != "" || has_presence(shape), optional(making, label, type, shape, place), (label, type))
	#Field(
		name      = snake_case(member),
		number    = number,
		type      = own_type,
		label     = own_label,
		is_packed = own_label == "repeated" && is_number(own_type),
		choice    = choice,
		comment   = comment_of(shape),
	)
}

is_number = (type : Type) -> Bool {
	type |> (_ : "string" | "bytes" | #Reference | #Dictionary) { #False() } & (_ : Scalar) { #True() }
}

// Whether the data differs when a member is left out from when it has the value that Protocol Buffers takes then.
has_presence = (shape : data.Shape) -> Bool {
	data.omissible(shape) && not(arrays.exists(defaults_of(shape), (value : Json) -> Bool { value == arrays.of[Json]() }))
}

defaults_of = (shape : data.Shape) -> Array[Json] {
	shape
	|> (data.#Noted(inner, note)) { arrays.append(note |> (data.#Default(value)) { arrays.of(value) } & (_) { arrays.of() }, defaults_of(inner)) }
	 & (data.#Named(_, _, inner)) { defaults_of(inner) }
	 & (_) { arrays.of() }
}

// A field of the type that can say that it is not there. Several values cannot, so a message holds them.
optional = (making : #Making, label : Label, type : Type, shape : data.Shape, place : Place) -> (Label, Type) {
	@if(label == "repeated", ("optional", #Reference(wrapper(making, required(shape), place))), ("optional", type))
}

// The shape without what allows null.
required = (shape : data.Shape) -> data.Shape {
	shape
	|> (data.#Nullable(inner)) { required(inner) }
	 & (data.#Noted(inner, data.#Default(_))) { required(inner) }
	 & (data.#Noted(inner, note)) { data.#Noted(required(inner), note) }
	 & (other) { other }
}

// The message that holds data in its only field.
wrapper = (making : #Making, shape : data.Shape, place : Place) -> String {
	define_message(making, place, "", () -> Array[#Field] { arrays.of(field_of(making, place, "value", 1, shape, "")) })
	|> (#Reference(name)) { name }
	 & (_) { place.name }
}

// The type of a value among others, which cannot be several values itself, and has to be there.
element_of = (making : #Making, shape : data.Shape, place : Place) -> Scalar | #Reference {
	is_plain = seen(shape) |> (_ : data.#Nullable | data.#Sequence | data.#Dictionary) { #False() } & (_) { #True() }
	@if(is_plain, value_of(making, shape, place).1, #Reference(wrapper(making, shape, place)))
	|> (_ : #Dictionary) { panic("protobuf: a value is several.") }
	 & (type : Scalar | #Reference) { type }
}

value_of = (making : #Making, shape : data.Shape, place : Place, comment : String = "") -> (Label, Type) {
	shape
	|> (data.#Named(name, owner, inner)) {
		value_of(making, inner, (name = within(making.package, pascal_case(name)), owner = owner), comment_of(inner))
	}
	 & (data.#Noted(data.#Text(), data.#Format("byte"))) { ("plain", "bytes") }
	 & (data.#Noted(data.#Text(), data.#Format("date-time"))) { ("plain", timestamp(making)) }
	 & (data.#Noted(inner, _)) { @if(is_small(shape), ("plain", "int32"), value_of(making, inner, place, comment)) }
	 & (data.#Lazy(later)) { value_of(making, later(), place, comment) }
	 & (data.#Nullable(inner)) {
		(label, type) = value_of(making, inner, place, comment)
		optional(making, label, type, inner, place)
	 }
	 & (data.#Sequence(element)) { ("repeated", element_of(making, element, place)) }
	 & (data.#Dictionary(element)) { ("repeated", #Dictionary(key = "string", value = element_of(making, element, place))) }
	 & (data.#Object(members)) {
		("plain", define_message(making, place, comment, () -> Array[#Field] {
			arrays.map_indexed(members, (index : Int, (member : String, shape : data.Shape)) -> #Field {
				field_of(making, place, member, index + 1, shape, "")
			})
		}))
	 }
	 & (data.#Tuple(items)) {
		("plain", define_message(making, place, comment, () -> Array[#Field] {
			arrays.map_indexed(items, (index : Int, shape : data.Shape) -> #Field {
				field_of(making, place, "item_" <> show(index + 1), index + 1, shape, "")
			})
		}))
	 }
	 & (data.#Union(cases)) {
		names = arrays.map(cases, (case : (String, data.Shape)) -> String { case.0 })
		// The name of the choice is one that no field has.
		choice = free("kind", arrays.map(names, snake_case))
		("plain", @if(all_empty(cases), define_enum(making, place, comment, names), define_message(making, place, comment, () -> Array[#Field] {
			arrays.map_indexed(cases, (index : Int, (case : String, shape : data.Shape)) -> #Field {
				field_of(making, place, case, index + 1, shape, choice)
			})
		})))
	 }
	 & (data.#Choice(values)) {
		texts = arrays.choose(values, (value : Json) -> Option[String] { value |> (text : String) { #Some(text) } & (_) { #None() } })
		are_names = arrays.length(texts) == arrays.length(values)
			&& arrays.forall(texts, (text : String) -> Bool { regex.is_match(text, "^[A-Za-z][0-9A-Za-z_-]*$") })
			&& arrays.length(arrays.distinct(arrays.map(texts, snake_case))) == arrays.length(texts)
		whole = arrays.forall(values, (value : Json) -> Bool { value |> (_ : Int) { #True() } & (_) { #False() } })
		("plain", @if(are_names, define_enum(making, place, comment, texts), @if(whole, "int64", "string")))
	 }
	 & (data.#Boolean()) { ("plain", "bool") }
	 & (data.#Integer()) { ("plain", "int64") }
	 & (data.#Number()) { ("plain", "double") }
	 & (data.#Text()) { ("plain", "string") }
	 & (data.#Anything()) { ("plain", "string") }
}

free = (name : String, taken : Array[String]) -> String { @if(arrays.contains(taken, name), free(name <> "_", taken), name) }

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

// The message of Protocol Buffers for a moment.
timestamp = (making : #Making) -> Type {
	field = (name : String, number : Int, type : Scalar) -> #Field {
		#Field(name = name, number = number, type = type, label = "plain", is_packed = #False(), choice = "", comment = "")
	}
	define_message(making, (name = "google.protobuf.Timestamp", owner = "google.protobuf"), "", () -> Array[#Field] {
		arrays.of(field("seconds", 1, "int64"), field("nanos", 2, "int32"))
	})
}
