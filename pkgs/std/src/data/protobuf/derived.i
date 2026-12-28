// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The messages of Protocol Buffers that follow from schemas. A field has the number of its place in the data, from 1.
//
// A nominal type and data that 'schemas.named' names are messages of the package. Other data is defined within the
// message that has it, with the name of its place: the member 'size' of a 'Book' is a 'Book.Size'. What a field cannot
// hold by itself, such as an array of arrays, is a message with the only field 'value'.
//
// Not for other packages: import 'std/data/protobuf'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/collections/sets,
	std/concurrency/states,
	(if, not, show) = std/core,
	(Json) = std/data/json,
	(#Dictionary, #Enum, #Field, #Message, #Reference, #Registry) = std/data/protobuf/definitions,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(#None, #Some, Option) = std/options,
)

(
	#Making,
	making,
	message_of,
)

// The definitions that are known so far. 'owners' says whose each name is, so that two origins cannot share one.
Collected = (definitions = #Registry, owners = #Map[String, String], count = Int)

// A #Making is the definitions of one package while they are made.
#Making = (package = String, read = () -> Collected, change = ((Collected) -> Collected) -> ())

// What data without a name is called, and what tells it apart from other data.
Place = (name = String, owner = String)

// making returns the definitions that 'body' asks for, all in one package, and what 'body' returns.
making = [A, N](package : String, body : (#Making) <- (..N) -> A) -> (#Registry, A) {
	start : Collected = (
		definitions = #Registry(..definitions.nothing, packages = sets.from_array(arrays.of("google.protobuf", package))),
		owners      = maps.empty(),
		count       = 0,
	)
	states.cell(start, (read : () -> Collected, write : (Collected) -> (), _ : ((Collected) -> Collected) -> Collected) {
		change = (step : (Collected) -> Collected) { write(step(read())) }
		result = body(#Making(package = package, read = read, change = change))
		(read().definitions, result)
	})
}

// message_of returns the name of the message that holds data of this shape, which is at the place 'name' of the
// package, and defines it.
message_of = (making : #Making, shape : schemas.Shape, name : String) -> String {
	place = (name = definitions.within(making.package, name), owner = name)
	@if(is_message(shape), value_of(making, shape, place).1, #None())
	|> (#Reference(name)) { name }
	 & (_) { wrapper(making, shape, place) }
}

// Whether data has a message of its own.
is_message = (shape : schemas.Shape) -> Bool {
	bare(shape)
	|> (_ : schemas.#Object | schemas.#Tuple) { #True() }
	 & (schemas.#Union(cases)) { not(is_enum(cases)) }
	 & (_) { #False() }
}

// The shape without its names, its constraints, and what makes it later.
bare = (shape : schemas.Shape) -> schemas.Shape {
	schemas.plain(shape) |> (schemas.#Lazy(later)) { bare(later()) } & (other) { other }
}

// Whether cases without members are an enumeration.
is_enum = (cases : Array[(String, schemas.Shape)]) -> Bool {
	arrays.all(cases, ((_, shape)) { schemas.is_nothing(shape) })
}

// Defines something with this name unless it is known, and returns the name. Data of two origins can share a name if it
// is the same. 'section' gives the definitions of its kind, and 'make' makes it with its order.
define = [A](
	making   : #Making,
	place    : Place,
	section  : (#Registry) -> #Map[String, A],
	make     : (Int) -> A,
	add      : (#Registry, A) -> #Registry,
	is_equal : (A, A) -> Bool,
) -> definitions.Type {
	state = making.read()
	insert = () -> () {
		making.change((now : Collected) {
			(definitions = now.definitions, owners = maps.insert(now.owners, place.name, place.owner), count = now.count + 1)
		})
		made = make(state.count)
		making.change((now : Collected) {
			(definitions = add(now.definitions, made), owners = now.owners, count = now.count)
		})
	}
	maps.get(state.owners, place.name)
	|> (#None()) { insert() }
	 & (#Some(owner) ? owner == place.owner) { () }
	 & (_) {
		is_known = maps.get(section(state.definitions), place.name)
			|> (#Some(other)) { is_equal(other, make(0)) }
			 & (#None()) { #False() }
		@if(
			is_known,
			(),
			panic("protobuf.message: two types have the name '" <> place.name <> "'. Give one of them another name with 'schemas.named'."),
		)
	 }
	#Reference(place.name)
}

define_message = (making : #Making, place : Place, comment : String, fields : () -> Array[#Field]) -> definitions.Type {
	define(
		making,
		place,
		(registry : #Registry) { registry.messages },
		(order : Int) -> #Message {
			made = fields()
			names = arrays.map(made, (field) { field.name })
			@if(
				arrays.length(arrays.distinct(names)) == arrays.length(names),
				(),
				panic("protobuf.message: two members of '" <> place.name <> "' have the same name in Protocol Buffers."),
			)
			#Message(name = place.name, comment = comment, order = order, fields = made)
		},
		(registry : #Registry, made : #Message) {
			#Registry(..registry, messages = maps.insert(registry.messages, place.name, made))
		},
		(first : #Message, second : #Message) { first.fields == second.fields },
	)
}

define_enum = (making : #Making, place : Place, comment : String, names : Array[String]) -> definitions.Type {
	prefix = strings.to_upper(definitions.to_snake_case(definitions.local_name(place.name))) <> "_"
	values = arrays.map(arrays.append(arrays.of("unspecified"), names), (name) {
		prefix <> strings.to_upper(definitions.to_snake_case(name))
	})
	@if(
		arrays.length(arrays.distinct(values)) == arrays.length(values),
		(),
		panic("protobuf.message: two values of '" <> place.name <> "' have the same name in Protocol Buffers."),
	)
	define(
		making,
		place,
		(registry : #Registry) { registry.enums },
		(order : Int) -> #Enum {
			numbered = arrays.map_indexed(values, (index, name) { (name, index) })
			#Enum(name = place.name, comment = comment, order = order, values = numbered)
		},
		(registry : #Registry, made : #Enum) { #Registry(..registry, enums = maps.insert(registry.enums, place.name, made)) },
		(first : #Enum, second : #Enum) { first.values == second.values },
	)
}

// The text that describes this use of data.
comment_of : (schemas.Shape) -> String =
	  (schemas.#Noted(_, schemas.#Description(text))) { text }
	& (schemas.#Noted(inner, _)) { comment_of(inner) }
	& (schemas.#Nullable(inner)) { comment_of(inner) }
	& (_) { "" }

// A field for data of this shape, which is a member of the message at 'owner'. 'choice' is the group of fields of which
// one at most is there, if it is in one.
field_of = (
	making : #Making,
	owner  : Place,
	member : String,
	number : Int,
	shape  : schemas.Shape,
	choice : Option[String] = #None(),
) -> #Field {
	place = (name = owner.name <> "." <> definitions.to_pascal_case(member), owner = owner.owner <> "." <> member)
	(label, type) = value_of(making, shape, place)
	(own_label, own_type) = @if(
		options.is_some(choice) || has_presence(shape),
		with_presence(making, label, type, shape, place),
		(label, type),
	)
	#Field(
		name      = definitions.to_snake_case(member),
		number    = number,
		type      = own_type,
		label     = own_label,
		is_packed = own_label == "repeated" && is_number(own_type),
		choice    = choice,
		comment   = comment_of(shape),
	)
}

is_number : (definitions.Type) -> Bool =
	  (_ : "string" | "bytes" | #Reference | #Dictionary) { #False() }
	& (_ : definitions.Scalar) { #True() }

// Whether the data differs when a member is left out from when it has the value that Protocol Buffers takes then.
has_presence = (shape : schemas.Shape) -> Bool {
	schemas.is_omissible(shape) && not(arrays.exists(defaults_of(shape), (value) { value == arrays.of[Json]() }))
}

defaults_of : (schemas.Shape) -> Array[Json] =
	  (schemas.#Noted(inner, note)) {
		own = note |> (schemas.#Default(value)) { arrays.of(value) } & (_) { arrays.of() }
		arrays.append(own, defaults_of(inner))
	  }
	& (schemas.#Named(shape = inner, ..)) { defaults_of(inner) }
	& (_) { arrays.of() }

// A field of the type that can say that it is not there. Several values cannot, so a message holds them.
with_presence = (
	making : #Making,
	label  : definitions.Label,
	type   : definitions.Type,
	shape  : schemas.Shape,
	place  : Place,
) -> (definitions.Label, definitions.Type) {
	@if(label == "repeated", ("optional", #Reference(wrapper(making, required(shape), place))), ("optional", type))
}

// The shape without what allows null.
required : (schemas.Shape) -> schemas.Shape =
	  (schemas.#Nullable(inner)) { required(inner) }
	& (schemas.#Noted(inner, schemas.#Default(_))) { required(inner) }
	& (schemas.#Noted(inner, note)) { schemas.#Noted(required(inner), note) }
	& (shape) { shape }

// The message that holds data in its only field.
wrapper = (making : #Making, shape : schemas.Shape, place : Place) -> String {
	define_message(making, place, comment = "", () -> Array[#Field] { arrays.of(field_of(making, place, "value", 1, shape)) })
	|> (#Reference(name)) { name }
	 & (_) { place.name }
}

// The type of a value among others, which cannot be several values itself, and has to be there.
element_of = (making : #Making, shape : schemas.Shape, place : Place) -> definitions.Scalar | #Reference {
	is_plain = bare(shape)
		|> (_ : schemas.#Nullable | schemas.#Sequence | schemas.#Dictionary) { #False() }
		 & (_) { #True() }
	@if(is_plain, value_of(making, shape, place).1, #Reference(wrapper(making, shape, place)))
	|> (_ : #Dictionary) { panic("protobuf.message: a value is several.") }
	 & (type : definitions.Scalar | #Reference) { type }
}

value_of = (
	making  : #Making,
	shape   : schemas.Shape,
	place   : Place,
	comment : String = "",
) -> (definitions.Label, definitions.Type) {
	shape
	|> (schemas.#Named(name, identity = owner, shape = inner)) {
		named = (name = definitions.within(making.package, definitions.to_pascal_case(name)), owner = owner)
		value_of(making, inner, named, comment = comment_of(inner))
	}
	 & (schemas.#Noted(schemas.#Text(), schemas.#Format("byte"))) { ("plain", "bytes") }
	 & (schemas.#Noted(schemas.#Text(), schemas.#Format("date-time"))) { ("plain", timestamp(making)) }
	 & (schemas.#Noted(inner, _)) {
		@if(schemas.is_small(shape), ("plain", "int32"), value_of(making, inner, place, comment = comment))
	 }
	 & (schemas.#Lazy(later)) { value_of(making, later(), place, comment = comment) }
	 & (schemas.#Nullable(inner)) {
		(label, type) = value_of(making, inner, place, comment = comment)
		with_presence(making, label, type, inner, place)
	 }
	 & (schemas.#Sequence(element)) { ("repeated", element_of(making, element, place)) }
	 & (schemas.#Dictionary(element)) { ("repeated", #Dictionary(key = "string", value = element_of(making, element, place))) }
	 & (schemas.#Object(members)) {
		("plain", define_message(making, place, comment, () -> Array[#Field] {
			arrays.map_indexed(members, (index, (member, shape)) { field_of(making, place, member, index + 1, shape) })
		}))
	 }
	 & (schemas.#Tuple(items)) {
		("plain", define_message(making, place, comment, () -> Array[#Field] {
			arrays.map_indexed(items, (index, shape) {
				field_of(making, place, "item_" <> show(index + 1), index + 1, shape)
			})
		}))
	 }
	 & (schemas.#Union(cases)) {
		names = arrays.map(cases, ((name, _)) { name })
		// The name of the choice is one that no field has.
		choice = free_name("kind", arrays.map(names, definitions.to_snake_case))
		type = @if(
			is_enum(cases),
			define_enum(making, place, comment, names),
			define_message(making, place, comment, () -> Array[#Field] {
				arrays.map_indexed(cases, (index, (case, shape)) {
					field_of(making, place, case, index + 1, shape, choice = #Some(choice))
				})
			}),
		)
		("plain", type)
	 }
	 & (schemas.#Choice(values)) {
		texts = arrays.choose(values, (value) { value |> (text : String) { #Some(text) } & (_) { #None() } })
		are_names = arrays.length(texts) == arrays.length(values)
			&& arrays.all(texts, (text) { regex.is_match(text, "^[A-Za-z][0-9A-Za-z_-]*$") })
			&& arrays.length(arrays.distinct(arrays.map(texts, definitions.to_snake_case))) == arrays.length(texts)
		is_whole = arrays.all(values, (value) { value |> (_ : Int) { #True() } & (_) { #False() } })
		("plain", @if(are_names, define_enum(making, place, comment, texts), @if(is_whole, "int64", "string")))
	 }
	 & (schemas.#Boolean()) { ("plain", "bool") }
	 & (schemas.#Integer()) { ("plain", "int64") }
	 & (schemas.#Number()) { ("plain", "double") }
	 & (schemas.#Text()) { ("plain", "string") }
	 & (schemas.#Anything()) { ("plain", "string") }
}

free_name = (name : String, taken : Array[String]) -> String {
	@if(arrays.contains(taken, name), free_name(name <> "_", taken), name)
}

// The message of Protocol Buffers for a moment.
timestamp = (making : #Making) -> definitions.Type {
	field = (name : String, number : Int, type : definitions.Scalar) -> #Field {
		#Field(
			name      = name,
			number    = number,
			type      = type,
			label     = "plain",
			is_packed = #False(),
			choice    = #None(),
			comment   = "",
		)
	}
	place = (name = "google.protobuf.Timestamp", owner = "google.protobuf")
	define_message(making, place, comment = "", () -> Array[#Field] {
		arrays.of(field("seconds", 1, "int64"), field("nanos", 2, "int32"))
	})
}
