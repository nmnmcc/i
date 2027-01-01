// SPDX-License-Identifier: GPL-3.0-or-later

// Which key of a set goes to which key of a set pattern, or of the input of a function type (Section 4.16 of SPEC.md): a
// label goes to the key that it is, or else to the position that it names, and the positions fill, in order, the positions
// that are left.

(
	(Key) = compiler/core,
	(#OpenSets, #Parameter, #Sets, Type) = compiler/types,
)

(
	#Others(..),
	#Case(..),
	place,
	cases,
)

// #Others says what happens with the keys that are left over: whether positions and labels are taken as they are, and
// whether there can be any others, which nothing takes.
#Others = (any = Bool, positions = Bool, labels = Bool)

// A #Case is the sets of a type that are taken in the same way, told apart by their keys.
#Case = (
	keys = Array[Key],
	// The key that receives each key, if one does.
	targets = Array[Option[Key]],
	// The labels that a set can have or lack, each with the key that receives it.
	optional = Array[(String, Key)],
	// The labels that no set has, because its value would go where another one is.
	absent = Array[String],
	// Whether the sets can have further positions, and other labels.
	has_positions = Bool,
	has_labels    = Bool,
)

// place returns the key of 'wanted' that receives each of the 'given' keys, if one does, or nothing if the set is not taken.
// 'parameters' has the names of the wanted keys, and says which of them can be left out.
place = (parameters : Array[#Parameter], wanted : Array[Key], others : #Others, given : Array[Key]) -> Option[Array[Option[Key]]] {
	count = types.position_count(wanted)
	labeled = arrays.map(types.labels_of(given), (label) { target(parameters, wanted, others, label) })
	free = arrays.filter(arrays.range(0, count), (index) { not(arrays.contains(labeled, #Some(index))) })
	left = arrays.length(free)
	filled = arrays.map(arrays.range(0, types.position_count(given)), (index) -> Option[Key] {
		@if(index < left, #Some(arrays.at(free, index)), @if(others.positions, #Some(count + index - left), #None()))
	})
	targets = arrays.append(filled, labeled)
	is_complete = arrays.all(wanted, (key) { arrays.contains(targets, #Some(key)) || is_optional(parameters, key) })
	@if(is_complete && { others.any || not(arrays.contains(targets, #None())) }, #Some(targets), #None())
}

// The key that receives a label: the label itself, the position with this name, or none.
target = (parameters : Array[#Parameter], wanted : Array[Key], others : #Others, label : String) -> Option[Key] {
	named = arrays.find(parameters, (one) {
		types.is_position(one.key) && one.name == #Some(label) && arrays.contains(wanted, one.key)
	})
	named
	|> (_ ? arrays.contains(wanted, label)) { #Some(label) }
	 & (#Some(one)) { #Some(one.key) }
	 & (#None()) { @if(others.labels, #Some(label), #None()) }
}

is_optional = (parameters : Array[#Parameter], key : Key) -> Bool {
	arrays.exists(parameters, (one) { one.key == key && one.is_optional })
}

// cases returns how the sets of a plain set type, or those of a constructor, are taken.
cases = (parameters : Array[#Parameter], wanted : Array[Key], others : #Others, given : Type) -> Array[#Case] {
	given
	|> (#Sets(keys, ..)) {
		place(parameters, wanted, others, keys)
		|> options.to_array
		|> arrays.map((targets) { #Case(..nothing, keys = keys, targets = targets) })
	}
	 & (sets : #OpenSets) { open_cases(parameters, wanted, others, sets) }
	 & (_) { arrays.of() }
}

nothing = #Case(
	keys          = arrays.of(),
	targets       = arrays.of(),
	optional      = arrays.of(),
	absent        = arrays.of(),
	has_positions = #False(),
	has_labels    = #False(),
)

open_cases = (parameters : Array[#Parameter], wanted : Array[Key], others : #Others, given : #OpenSets) -> Array[#Case] {
	own = types.labels_of(given.keys)
	count = types.position_count(wanted)
	can_have = (label : String) -> Bool { arrays.contains(own, label) || types.further_at(given, label) != types.never }
	receiver = (label : String) -> Option[Key] { target(parameters, wanted, others, label) }
	(optional, certain) = types.labels_of(wanted)
		|> arrays.filter((label) { not(arrays.contains(own, label)) })
		|> arrays.partition((label) { is_optional(parameters, label) })
	is_taken = arrays.all(certain, can_have) && { others.any || arrays.all(own, (label) { options.is_some(receiver(label)) }) }

	least = types.position_count(given.keys)
	has_further = given.positions != types.never
	// From this number of positions on, every number is taken alike.
	most = @if(has_further, math.max(least, count) + 1, least)
	arrays.flat_map(@if(is_taken, arrays.range(least, most + 1), arrays.of()), (number) {
		arrays.map(filled(parameters, wanted, others, given, 0, number), (case) {
			labels = arrays.sort(arrays.concat(arrays.of(own, certain, types.labels_of(case.keys))))
			#Case(
				keys    = types.keys_of(number, labels),
				targets = arrays.append(case.targets, arrays.map(labels, receiver)),
				optional = arrays.append(
					arrays.map(arrays.filter(optional, can_have), (label) { (label, label) }),
					case.optional,
				),
				absent        = case.absent,
				has_positions = has_further && number == most,
				has_labels    = given.labels != types.never && { others.any || others.labels },
			)
		})
	})
}

// The ways in which the positions from 'index' on receive their values, if 'left' positions of the set are left: from one of
// them, and otherwise from a label with the name of the position. The keys of these cases are only such labels.
filled = (
	parameters : Array[#Parameter],
	wanted     : Array[Key],
	others     : #Others,
	given      : #OpenSets,
	index      : Int,
	left       : Int,
) -> Array[#Case] {
	rest = (left : Int, change : (#Case) -> #Case) -> Array[#Case] {
		arrays.map(filled(parameters, wanted, others, given, index + 1, left), change)
	}
	name = arrays.find(parameters, (one) { one.key == index })
		|> options.flat_map((one) { one.name })
		|> options.filter((name) { not(arrays.contains(wanted, name)) })
	name
	|> (_ ? index == types.position_count(wanted)) {
		targets = arrays.map(arrays.range(index, index + left), (position) -> Option[Key] {
			@if(others.positions, #Some(position), #None())
		})
		@if(left == 0 || others.any || others.positions, arrays.of(#Case(..nothing, targets = targets)), arrays.of())
	}
	 & (#Some(name) ? arrays.contains(given.keys, name)) { rest(left, (case) { case }) }
	 & (_) {
		possible = options.filter(name, (name) { types.further_at(given, name) != types.never }) |> options.to_array
		by_name = () -> Array[#Case] {
			arrays.flat_map(possible, (name) {
				rest(left, (case) { #Case(..case, keys = arrays.append(arrays.of(name), case.keys)) })
			})
		}
		by_position = () -> Array[#Case] {
			rest(left - 1, (case) {
				targets = arrays.append(arrays.of(#Some(index)), case.targets)
				#Case(..case, targets = targets, absent = arrays.append(possible, case.absent))
			})
		}
		without = () -> Array[#Case] {
			own = arrays.map(possible, (name) { (name, index) })
			rest(0, (case) { #Case(..case, optional = arrays.append(own, case.optional)) })
		}
		@if(left > 0, arrays.append(by_position(), by_name()), @if(is_optional(parameters, index), without(), by_name()))
	 }
}
