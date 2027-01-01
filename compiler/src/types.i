// SPDX-License-Identifier: GPL-3.0-or-later

// What a type consists of (Section 4 of SPEC.md). A type is a value like any other: '==' says whether two types are written
// alike, and 'compare' puts them in an order. Whether they have the same values is a question for 'compiler/algebra'.
//
// A type names a definition by a '#Definition', and so do a type parameter and its declaration by number. What a definition
// stands for, and what is known about a parameter, is in the service '#Algebra', because it is found out later.

(
	(Key, Literal) = compiler/core,
)

(
	Type,
	#Top(..),
	#Data(..),
	#Atom(..),
	#Single(..),
	#Sets(..),
	#OpenSets(..),
	#Named(..),
	#Arrays(..),
	#Union(..),
	#Where(..),
	#Functions(..),
	#TypeParameter(..),
	#Need(..),
	#Definition(..),
	#Signature(..),
	#Parameter(..),
	int,
	float,
	string,
	bytes,
	never,
	unit,
	no_need,
	base_of,
	need_of,
	plain_set,
	open_set,
	where_of,
	function,
	position_count,
	labels_of,
	keys_of,
	is_position,
	optional_of,
	further_at,
	part_at,
	type_at,
	parts_at,
	positions_from,
	labels_beside,
	parts_of,
	free_parameters,
	mentions,
	is_flexible,
	has_flexible,
	kind_of,
	data_like,
)

// Type is a set of values. Types order by their cases as they stand here.
Type = #Top | #Data | #Atom | #Single | #Sets | #OpenSets | #Named | #Arrays | #Union | #Where | #Functions | #TypeParameter | #Need

// Every value: 'Any' [4.1].
#Top = ()

// The values without functions in them: 'Data' [4.1].
#Data = ()

// A type of the runtime that no other type is a part of, except literals: 'Int', 'Float', 'String', and 'Bytes'. Its values
// are data.
#Atom = (name = String)

// The type that holds exactly the value of a literal [4.1].
#Single = (value = Literal)

// The sets of a constructor, or the plain ones without one, that have exactly these keys, which are sorted, with values in
// these types.
#Sets = (constructor = Option[#Definition], keys = Array[Key], parts = Array[Type])

// The plain sets with these keys and any number of others: further positions, each in 'positions', and further labels, each
// in 'labels', or in a type of its own if it is one of 'optional'. 'Never' says that there are none. 'open_set' makes them,
// so that at least one of these types has values, and equal types are written alike.
#OpenSets = (
	keys      = Array[Key],
	parts     = Array[Type],
	positions = Type,
	labels    = Type,
	optional  = Array[(String, Type)],
)

// A named type with arguments, not yet expanded. The argument for a parameter that stands for needs is a '#Need'.
#Named = (definition = #Definition, arguments = Array[Type])

#Arrays = (element = Type)

#Union = (members = Array[Type])

// The values that are in each type of 'inside' and in no type of 'outside': 'A & B' and 'A - B' [4.1].
#Where = (inside = Array[Type], outside = Array[Type])

#Functions = (parameters = Array[#TypeParameter], branches = Array[#Signature])

// A type parameter. Its number tells it from every other. While a function is applied, a flexible instance stands for each of
// its parameters, whose number is then 'origin' [4.10]. The compiler has added a parameter if no code declares it.
#TypeParameter = (number = Int, name = String, origin = Int, is_added = Bool)

// Services, sorted by definition, and the parameters after '..', sorted by number [4.6]. As a type it occurs only among the
// arguments of '#Named', and as the argument for a parameter that stands for needs.
#Need = (services = Array[(#Definition, Type)], parameters = Array[#TypeParameter])

// A #Definition is the name of a type definition. Two definitions are different types even if their names are equal, so the
// number tells them apart.
#Definition = (name = String, number = Int)

// A #Signature is one branch of a function type. 'input' is the set type with every key; 'parameters' says which of its
// positions have names and which of its keys can be left out [4.16].
#Signature = (input = Type, needs = #Need, output = Type, parameters = Array[#Parameter])

// A #Parameter is a key that a set can give by another route than the key itself. 'name' is that of a position.
#Parameter = (key = Key, name = Option[String], is_optional = Bool)

// ---- Making types ----

// int is the type 'Int'.
int : Type = #Atom(name = "Int")

// float is the type 'Float'.
float : Type = #Atom(name = "Float")

// string is the type 'String'.
string : Type = #Atom(name = "String")

// bytes is the type 'Bytes'.
bytes : Type = #Atom(name = "Bytes")

// never is the type without values.
never : Type = #Union(members = arrays.of())

// unit is the type of the empty set.
unit : Type = plain_set(arrays.of(), arrays.of())

// no_need is the need of what requires nothing.
no_need : #Need = #Need(services = arrays.of(), parameters = arrays.of())

// base_of returns the name of the base type that holds a literal.
base_of : (Literal) -> String = (_ : Int) { "Int" } & (_ : Float) { "Float" } & (_ : String) { "String" }

// need_of returns the need of these services and parameters, whatever their order is.
need_of = (services : Array[(#Definition, Type)], parameters : Array[#TypeParameter]) -> #Need {
	#Need(services = arrays.sort_by(services, ((definition, _)) { definition }), parameters = arrays.distinct(arrays.sort(parameters)))
}

// plain_set returns the type of the plain sets with exactly these keys, which are sorted.
plain_set = (keys : Array[Key], parts : Array[Type]) -> Type { #Sets(constructor = #None(), keys = keys, parts = parts) }

// open_set returns the type of the sets with these keys, any number of further positions in 'positions', and of further labels
// in 'labels', where those of 'optional' have types of their own. The first type of a label counts.
open_set = (keys : Array[Key], parts : Array[Type], positions : Type, labels : Type, optional : Array[(String, Type)]) -> Type {
	own = arrays.reverse(optional)
		|> maps.from_array
		|> maps.to_array
		|> arrays.filter(((label, type)) { type != labels && not(arrays.contains(keys, label)) })
	@if(
		positions == never && labels == never && arrays.is_empty(own),
		plain_set(keys, parts),
		#OpenSets(keys = keys, parts = parts, positions = positions, labels = labels, optional = own),
	)
}

// where_of returns the type of the values that are in each type of 'inside' and in no type of 'outside'.
where_of = (inside : Array[Type], outside : Array[Type]) -> Type {
	(arrays.length(inside), arrays.length(outside))
	|> ((1, 0)) { arrays.at(inside, 0) }
	 & (_) { #Where(inside = inside, outside = outside) }
}

// function returns the type of a function with these branches that has no type parameters.
function = (..branches : #Signature) -> Type { #Functions(parameters = arrays.of(), branches = arrays.of(..branches)) }

// ---- Keys ----

// is_position reports whether a key is a position.
is_position : (Key) -> Bool = (_ : Int) { #True() } & (_ : String) { #False() }

// position_count returns how many of the keys are positions.
position_count = (keys : Array[Key]) -> Int { arrays.count(keys, is_position) }

// labels_of returns the labels among the keys.
labels_of = (keys : Array[Key]) -> Array[String] {
	arrays.choose(keys, (label : String) { #Some(label) } & (_ : Int) { #None() })
}

// keys_of returns the keys of a set with 'count' positions and these labels.
keys_of = (count : Int, labels : Array[String]) -> Array[Key] { arrays.append(arrays.range(0, count), labels) }

// ---- What sets have at their keys ----

// optional_of returns the labels of a member that have types of their own, and that a set can lack.
optional_of : (Type) -> Array[(String, Type)] = (#OpenSets(optional, ..)) { optional } & (_) { arrays.of() }

// further_at returns the type of a position or a label that a member allows and does not ask for. The label "" stands for all
// those that the member does not name.
further_at = (sets : Type, key : Key) -> Type {
	(sets, key)
	|> ((#OpenSets(positions, ..), _ : Int)) { positions }
	 & ((#OpenSets(labels, optional, ..), label : String)) {
		arrays.find(optional, ((own, _)) { own == label }) |> (#Some((_, type))) { type } & (#None()) { labels }
	 }
	 & (_) { never }
}

// part_at returns the type of a set member at a key, if every value of the member has the key.
part_at = (sets : Type, key : Key) -> Option[Type] {
	sets
	|> (#Sets(keys, parts, ..)) { at(keys, parts, key) }
	 & (#OpenSets(keys, parts, ..)) { at(keys, parts, key) }
	 & (_) { #None() }
}

at = (keys : Array[Key], parts : Array[Type], key : Key) -> Option[Type] {
	arrays.find_index(keys, (own) { own == key }) |> options.map((index) { arrays.at(parts, index) })
}

// type_at returns the type of a set member at a key that it has, or can have as one of the others.
type_at = (sets : Type, key : Key) -> Type { part_at(sets, key) |> options.default_with(() { further_at(sets, key) }) }

// parts_at returns the types of a plain set member at these keys, if it has values with exactly them.
parts_at = (sets : Type, keys : Array[Key]) -> Option[Array[Type]] {
	sets
	|> (#Sets(constructor = #None(), keys = own, parts)) { @if(own == keys, #Some(parts), #None()) }
	 & (#OpenSets(keys = own, ..) ? arrays.all(own, (key) { arrays.contains(keys, key) })) {
		found = arrays.map(keys, (key) { (part_at(sets, key), further_at(sets, key)) })
		@if(
			arrays.contains(found, (#None(), never)),
			#None(),
			#Some(arrays.map(found, ((part, further)) { options.default_value(part, further) })),
		)
	 }
	 & (_) { #None() }
}

// positions_from returns the types of the positions of a set member from 'first' on. The last one is that of the further
// positions, if the member is open.
positions_from = (sets : Type, first : Int) -> Array[Type] {
	from = (keys : Array[Key], parts : Array[Type]) { arrays.slice(parts, first, position_count(keys) - first) }
	sets
	|> (#Sets(keys, parts, ..)) { from(keys, parts) }
	 & (#OpenSets(keys, parts, positions, ..)) { arrays.append(from(keys, parts), arrays.of(positions)) }
	 & (_) { arrays.of() }
}

// labels_beside returns the labels of a set member other than these: those that every set has, those with types of their own,
// and the type of all others.
labels_beside = (sets : Type, labels : Array[String]) -> (own = Array[(String, Type)], optional = Array[(String, Type)], further = Type) {
	beside = (all : Array[(Key, Type)]) -> Array[(String, Type)] {
		arrays.choose(all, ((label : String, type) ? not(arrays.contains(labels, label))) { #Some((label, type)) } & (_) { #None() })
	}
	own = sets
		|> (#Sets(keys, parts, ..)) { arrays.zip(keys, parts) }
		 & (#OpenSets(keys, parts, ..)) { arrays.zip(keys, parts) }
		 & (_) { arrays.of() }
	(own = beside(own), optional = beside(optional_of(sets)), further = further_at(sets, ""))
}

// ---- What a type consists of ----

// parts_of returns the types of which a type consists. The body of a name is not one of them, but its arguments are.
parts_of : (Type) -> Array[Type] =
	  (#Sets(parts, ..)) { parts }
	& (#OpenSets(parts, positions, labels, optional, ..)) {
		arrays.concat(arrays.of(parts, arrays.of(positions, labels), arrays.map(optional, ((_, type)) { type })))
	}
	& (#Named(arguments, ..)) { arguments }
	& (#Arrays(element)) { arrays.of(element) }
	& (#Union(members)) { members }
	& (#Where(inside, outside)) { arrays.append(inside, outside) }
	& (#Functions(branches, ..)) {
		arrays.flat_map(branches, (branch) { arrays.append(arrays.of(branch.input, branch.output), parts_of(branch.needs)) })
	}
	& (#Need(services, ..)) { arrays.map(services, ((_, type)) { type }) }
	& (_ : #Top | #Data | #Atom | #Single | #TypeParameter) { arrays.of() }

// free_parameters returns the type parameters that a type mentions and does not declare.
free_parameters = (type : Type) -> #Set[#TypeParameter] {
	type
	|> (parameter : #TypeParameter) { sets.from_array(arrays.of(parameter)) }
	 & (#Functions(parameters, branches)) { sets.difference(free_in(type, branches), sets.from_array(parameters)) }
	 & (#Need(parameters, ..)) { sets.union(free_in(type, arrays.of()), sets.from_array(parameters)) }
	 & (_) { free_in(type, arrays.of()) }
}

free_in = (type : Type, branches : Array[#Signature]) -> #Set[#TypeParameter] {
	needs = arrays.map(branches, (branch) { branch.needs })
	arrays.fold(arrays.append(parts_of(type), needs), sets.empty(), (found, part) { sets.union(found, free_parameters(part)) })
}

// mentions reports whether a type mentions a type parameter that it does not declare and that is wanted.
mentions = (type : Type, wanted : (#TypeParameter) -> Bool) -> Bool {
	type
	|> (parameter : #TypeParameter) { wanted(parameter) }
	 & (#Functions(parameters, branches)) {
		is_free = (parameter : #TypeParameter) -> Bool { wanted(parameter) && not(arrays.contains(parameters, parameter)) }
		arrays.exists(branches, (branch) {
			mentions(branch.input, is_free) || mentions(branch.needs, is_free) || mentions(branch.output, is_free)
		})
	 }
	 & (#Need(parameters, ..)) { arrays.exists(parameters, wanted) || arrays.exists(parts_of(type), (part) { mentions(part, wanted) }) }
	 & (_) { arrays.exists(parts_of(type), (part) { mentions(part, wanted) }) }
}

// is_flexible reports whether a type parameter is an instance that is being determined [4.10].
is_flexible = (parameter : #TypeParameter) -> Bool { parameter.number != parameter.origin }

// has_flexible reports whether a type mentions a type parameter that is being determined.
has_flexible = (type : Type) -> Bool { mentions(type, is_flexible) }

// kind_of returns what the values of a member of a type are, without the values that it does not have and without what is not
// known: 'Int' for 'Int - 0' and for 'A & Int'.
kind_of : (Type) -> Type =
	  (#Where(inside, ..)) {
		known = arrays.find(inside, (_ : #Top | #TypeParameter) { #False() } & (_) { #True() })
		options.default_with(known, () { arrays.at(inside, 0) })
	  }
	& (type) { type }

// data_like returns the sets or the arrays of 'Data' that are like those of a member, if it has sets or arrays.
data_like : (Type) -> Option[Type] =
	  (#Arrays(..)) { #Some(#Arrays(element = #Data())) }
	& (#Sets(constructor = #Some(definition), keys, ..)) {
		#Some(#Sets(constructor = #Some(definition), keys = keys, parts = arrays.map(keys, (_) { #Data() })))
	}
	& (_ : #Sets | #OpenSets) {
		#Some(#OpenSets(keys = arrays.of(), parts = arrays.of(), positions = #Data(), labels = #Data(), optional = arrays.of()))
	}
	& (_) { #None() }
