// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Whether a document can be answered, before any of it is: the rules of Section 5 of the specification of GraphQL, and
// limits, so that a short request cannot ask for an answer without end.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Set) = std/collections/sets,
	std/concurrency/coroutines,
	std/concurrency/states,
	(if, not, show) = std/core,
	(#Null, Json) = std/data/json,
	std/data/math,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Argument, #Directive, #Document, #Field, #Fragment, #Inline, #List, #Name, #Operation, #Required, #Spread, #Variable, Selection, Type, type_text) =
		std/rpc/graphql/documents,
	(#Types, #Union, field_in, form_of, has_fields, is_given, name_of, objects_in, root_of) = std/rpc/graphql/types,
	(#Misfit, #Reader, read, read_members) = std/rpc/graphql/values,
)

(
	#Problem(..),
	#Limits(..),
	condition,
	validate,
	fragments_by_name,
	directives,
)

// What is wrong with a document, and the indexes in its text at which it is. 'is_missing' says that the document asks for
// what is not there.
#Problem = (message = String, at = Array[Int], is_missing = Bool)

// The most fields that a document can ask for, with those of a fragment at every use of it, and the most levels of
// fields within each other.
#Limits = (fields = Int, levels = Int)

// The arguments of the directives that a document can have.
directives = arrays.of("include", "skip")

condition = arrays.of(types.#Argument(
	name        = "if",
	member      = "if",
	description = "",
	type        = #Required(#Name("Boolean")),
	default     = #None(),
	is_open     = #False(),
))

// A variable at a place where a type is expected.
#Usage = (name = String, type = Type, at = Int)

// What a definition has: problems, variables, and the names of fragments.
Finding = #Problem | #Usage | #Spread

// 'spreads' has those in each fragment.
#Context = (
	types     = #Types,
	fragments = #Map[String, #Fragment],
	spreads   = #Map[String, Array[#Spread]],
	emit      = (Finding) -> (),
)

fragments_by_name = (document : #Document) -> #Map[String, #Fragment] {
	maps.of_array(arrays.map(document.fragments, (fragment : #Fragment) -> (String, #Fragment) { (fragment.name, fragment) }))
}

// Everything that is wrong with a document. Later rules need what earlier ones make sure of, so that problems of
// different kinds can need several looks.
validate = (types : #Types, document : #Document, limits : #Limits) -> Array[#Problem] {
	fragments = fragments_by_name(document)
	spreads = maps.map_values(fragments, (fragment : #Fragment) -> Array[#Spread] { spreads_in(fragment.selections) })
	find = [A](look : (#Context) -> ()) -> Array[Finding] {
		coroutines.collect((emit : (Finding) -> ()) { look(#Context(types = types, fragments = fragments, spreads = spreads, emit = emit)) })
	}
	// The size comes first after the names, so that the rest takes no longer than what it allows.
	in_order(arrays.of(
		() -> Array[#Problem] { problems_in(find((context : #Context) { check_names(context, document) })) },
		() -> Array[#Problem] { problems_in(find((context : #Context) { check_size(context, document, limits) })) },
		() -> Array[#Problem] {
			in_fragments = maps.map_values(fragments, (fragment : #Fragment) -> Array[Finding] {
				find((context : #Context) { check_fragment(context, fragment) })
			})
			in_operations = arrays.map(document.operations, (operation : #Operation) -> (#Operation, Array[Finding]) {
				(operation, find((context : #Context) { check_operation(context, operation) }))
			})
			problems_in(arrays.concat(arrays.of(
				arrays.flat_map(in_operations, (entry : (#Operation, Array[Finding])) -> Array[Finding] { entry.1 }),
				arrays.flat_map(maps.values(in_fragments), (found : Array[Finding]) -> Array[Finding] { found }),
				arrays.flat_map(in_operations, ((operation : #Operation, found : Array[Finding])) -> Array[Finding] {
					find((context : #Context) { check_variables(context, operation, found, in_fragments) })
				}),
			)))
		},
		() -> Array[#Problem] { problems_in(find((context : #Context) { check_merging(context, document) })) },
	))
}

// What the first check says that finds something.
in_order = (checks : Array[() -> Array[#Problem]]) -> Array[#Problem] {
	arrays.fold(checks, arrays.of(), (found : Array[#Problem], check : () -> Array[#Problem]) -> Array[#Problem] {
		@if(arrays.is_empty(found), check(), found)
	})
}

problems_in = (found : Array[Finding]) -> Array[#Problem] {
	arrays.choose(found, (finding : Finding) -> Option[#Problem] { finding |> (problem : #Problem) { #Some(problem) } & (_) { #None() } })
}

refuse = (context : #Context, at : Int, message : String, is_missing : Bool = #False()) -> () {
	context.emit(#Problem(message = message, at = arrays.of(at), is_missing = is_missing))
}

// ---- Names ----

// The first of each group of things with one name, and where the others are.
check_unique = [A](context : #Context, items : Array[A], name : (A) -> String, at : (A) -> Int, message : (String) -> String) -> () {
	arrays.each(arrays.group_by(items, name), ((own : String, same : Array[A])) {
		@if(arrays.length(same) > 1, context.emit(#Problem(message = message(own), at = arrays.map(same, at), is_missing = #False())), ())
	})
}

check_names = (context : #Context, document : #Document) -> () {
	(anonymous, named) = arrays.partition(document.operations, (operation : #Operation) -> Bool { options.is_none(operation.name) })
	arrays.each(anonymous, (operation : #Operation) {
		@if(arrays.length(document.operations) > 1, refuse(context, operation.at, "An operation without a name has to be the only one."), ())
	})
	check_unique(
		context,
		named,
		(operation : #Operation) -> String { options.default_value(operation.name, "") },
		(operation : #Operation) -> Int { operation.at },
		(name : String) -> String { "There are several operations with the name '" <> name <> "'." },
	)
	check_unique(
		context,
		document.fragments,
		(fragment : #Fragment) -> String { fragment.name },
		(fragment : #Fragment) -> Int { fragment.at },
		(name : String) -> String { "There are several fragments with the name '" <> name <> "'." },
	)
	check_cycles(context, document)
	used = arrays.fold(document.operations, sets.empty(), (used : #Set[String], operation : #Operation) -> #Set[String] {
		reached(context, operation.selections, used)
	})
	arrays.each(document.fragments, (fragment : #Fragment) {
		@if(sets.contains(used, fragment.name), (), refuse(context, fragment.at, "Nothing uses the fragment '" <> fragment.name <> "'."))
	})
}

// No fragment contains itself. Each is looked at once: 'known' has those that were, and 'path' those that lead to it.
check_cycles = (context : #Context, document : #Document) -> () {
	look = (known : #Set[String], path : #Set[String], name : String) -> #Set[String] {
		here = sets.add(path, name)
		arrays.fold(spreads_of(context, name), sets.add(known, name), (known : #Set[String], spread : #Spread) -> #Set[String] {
			@if(
				sets.contains(here, spread.name),
				{
					refuse(context, spread.at, "The fragment '" <> spread.name <> "' contains itself.")
					known
				},
				@if(sets.contains(known, spread.name), known, look(known, here, spread.name)),
			)
		})
	}
	_ = arrays.fold(document.fragments, sets.empty(), (known : #Set[String], fragment : #Fragment) -> #Set[String] {
		@if(sets.contains(known, fragment.name), known, look(known, sets.empty(), fragment.name))
	})
	()
}

spreads_in = (selections : Array[Selection]) -> Array[#Spread] {
	arrays.flat_map(selections, (selection : Selection) -> Array[#Spread] {
		selection
		|> (spread : #Spread) { arrays.of(spread) }
		 & (#Field(selections, ..)) { spreads_in(selections) }
		 & (#Inline(selections, ..)) { spreads_in(selections) }
	})
}

spreads_of = (context : #Context, name : String) -> Array[#Spread] {
	maps.get(context.spreads, name) |> options.default_value(arrays.of())
}

// The names of the fragments that selections reach, with 'known', which have been looked at.
reached = (context : #Context, selections : Array[Selection], known : #Set[String] = sets.empty()) -> #Set[String] {
	follow = (known : #Set[String], spreads : Array[#Spread]) -> #Set[String] {
		arrays.fold(spreads, known, (known : #Set[String], spread : #Spread) -> #Set[String] {
			@if(sets.contains(known, spread.name), known, follow(sets.add(known, spread.name), spreads_of(context, spread.name)))
		})
	}
	follow(known, spreads_in(selections))
}

// ---- Fields ----

check_operation = (context : #Context, operation : #Operation) -> () {
	root = root_of(operation.kind)
	check_directives(context, operation.directives, #False())
	check_definitions(context, operation.variables)
	@if(
		options.is_none(form_of(context.types, root)),
		refuse(context, operation.at, "There is no " <> operation.kind <> " here.", is_missing = #True()),
		check_selections(context, operation.selections, root),
	)
	@if(operation.kind == "subscription", check_subscription(context, operation), ())
}

check_fragment = (context : #Context, fragment : #Fragment) -> () {
	check_directives(context, fragment.directives, #False())
	@if(check_condition(context, fragment.on, fragment.at), check_selections(context, fragment.selections, fragment.on), ())
}

// Whether a fragment can be of this type.
check_condition = (context : #Context, type : String, at : Int) -> Bool {
	is_right = has_fields(context.types, type)
	message = @if(
		options.is_none(form_of(context.types, type)),
		"There is no type '" <> type <> "'.",
		"A fragment cannot be of the type '" <> type <> "', which has no fields.",
	)
	@if(is_right, (), refuse(context, at, message))
	is_right
}

check_selections = (context : #Context, selections : Array[Selection], owner : String) -> () {
	arrays.each(
		selections,
		  (field : #Field) {
			check_directives(context, field.directives, #True())
			field_in(context.types, owner, field.name)
			|> (#Some(found)) { check_field(context, field, found) }
			 & (#None()) { refuse(context, field.at, "'" <> owner <> "' has no field '" <> field.name <> "'.", is_missing = #True()) }
		  }
		& (inline : #Inline) {
			check_directives(context, inline.directives, #True())
			type = options.default_value(inline.on, owner)
			@if(check_condition(context, type, inline.at), {
				check_overlap(context, owner, type, inline.at)
				check_selections(context, inline.selections, type)
			}, ())
		}
		& (spread : #Spread) {
			check_directives(context, spread.directives, #True())
			context.emit(spread)
			maps.get(context.fragments, spread.name)
			|> (#Some(fragment)) { @if(has_fields(context.types, fragment.on), check_overlap(context, owner, fragment.on, spread.at), ()) }
			 & (#None()) { refuse(context, spread.at, "There is no fragment '" <> spread.name <> "'.") }
		},
	)
}

check_overlap = (context : #Context, owner : String, type : String, at : Int) -> () {
	here = objects_in(context.types, owner)
	@if(
		arrays.exists(objects_in(context.types, type), (name : String) -> Bool { arrays.contains(here, name) }),
		(),
		refuse(context, at, "A '" <> owner <> "' is never a '" <> type <> "'."),
	)
}

check_field = (context : #Context, field : #Field, found : types.#Field) -> () {
	check_arguments(context, found.arguments, field.arguments, "'" <> field.name <> "'", field.at)
	type = name_of(found.type)
	(has_fields(context.types, type), field.is_leaf)
	|> ((#True(), #True())) {
		refuse(context, field.at, "'" <> field.name <> "' is a '" <> type_text(found.type) <> "', of which a document has to select fields.")
	}
	 & ((#False(), #False())) {
		refuse(context, field.at, "'" <> field.name <> "' is a '" <> type_text(found.type) <> "', which has no fields.")
	 }
	 & ((_, #False())) { check_selections(context, field.selections, type) }
	 & (_) { () }
}

// Checks what is given, and emits the variables in it.
check_arguments = (context : #Context, wanted : Array[types.#Argument], given : Array[#Argument], owner : String, at : Int) -> () {
	reader = #Reader(
		types = context.types,
		use = (name : String, type : Type, _ : String) -> Option[Json] {
			context.emit(#Usage(name = name, type = type, at = at))
			// A value that fits everywhere, because the variables are checked later.
			#Some(#Null())
		},
		is_json = #False(),
	)
	members = arrays.map(given, (argument : #Argument) -> (String, documents.Value) { (argument.name, argument.value) })
	catch(() { read_members(reader, owner, wanted, members, "") })
	|> (#Ok(_)) { () }
	 & (#Error(#Misfit(message))) { refuse(context, at, message) }
}

check_directives = (context : #Context, found : Array[#Directive], are_allowed : Bool) -> () {
	arrays.each(found, (directive : #Directive) {
		is_known = arrays.contains(directives, directive.name)
		@if(
			is_known && are_allowed,
			check_arguments(context, condition, directive.arguments, "'@" <> directive.name <> "'", directive.at),
			refuse(context, directive.at, @if(
				is_known || arrays.contains(arrays.of("deprecated", "oneOf", "specifiedBy"), directive.name),
				"'@" <> directive.name <> "' cannot be here.",
				"There is no directive '@" <> directive.name <> "'.",
			)),
		)
	})
	check_unique(
		context,
		found,
		(directive : #Directive) -> String { directive.name },
		(directive : #Directive) -> Int { directive.at },
		(name : String) -> String { "'@" <> name <> "' can be here only once." },
	)
}

// A subscription has exactly one field, whatever its variables are.
check_subscription = (context : #Context, operation : #Operation) -> () {
	fields = (selections : Array[Selection]) -> Array[#Field] {
		arrays.flat_map(selections, (selection : Selection) -> Array[#Field] {
			given = selection |> (#Field(directives, ..)) { directives } & (#Inline(directives, ..)) { directives } & (#Spread(directives, ..)) { directives }
			arrays.each(given, (directive : #Directive) {
				refuse(context, directive.at, "A field of a subscription cannot depend on '@" <> directive.name <> "'.")
			})
			selection
			|> (field : #Field) { arrays.of(field) }
			 & (inline : #Inline) { fields(inline.selections) }
			 & (spread : #Spread) {
				maps.get(context.fragments, spread.name) |> (#Some(fragment)) { fields(fragment.selections) } & (#None()) { arrays.of() }
			 }
		})
	}
	found = fields(operation.selections)
	keys = arrays.distinct(arrays.map(found, (field : #Field) -> String { field.key }))
	@if(arrays.length(keys) != 1, refuse(context, operation.at, "A subscription has exactly one field."), ())
	arrays.each(found, (field : #Field) {
		@if(strings.starts_with(field.name, "__"), refuse(context, field.at, "A subscription cannot ask for '" <> field.name <> "'."), ())
	})
}

// ---- Variables ----

check_definitions = (context : #Context, variables : Array[#Variable]) -> () {
	check_unique(
		context,
		variables,
		(variable : #Variable) -> String { variable.name },
		(variable : #Variable) -> Int { variable.at },
		(name : String) -> String { "There are several variables with the name '$" <> name <> "'." },
	)
	arrays.each(variables, (variable : #Variable) {
		check_directives(context, variable.directives, #False())
		type = name_of(variable.type)
		@if(
			is_given(context.types, type),
			variable.default
			|> (#Some(value)) {
				reader = #Reader(types = context.types, use = (_ : String, _ : Type, _ : String) -> Option[Json] { #None() }, is_json = #False())
				catch(() { read(reader, variable.type, value, "$" <> variable.name) })
				|> (#Ok(_)) { () }
				 & (#Error(#Misfit(message))) { refuse(context, variable.at, message) }
			}
			 & (#None()) { () },
			refuse(context, variable.at, @if(
				options.is_none(form_of(context.types, type)),
				"There is no type '" <> type <> "'.",
				"A variable cannot be of the type '" <> type <> "', which is one of answers.",
			)),
		)
	})
}

// The variables that an operation uses, also in fragments, are those that it has.
check_variables = (
	context      : #Context,
	operation    : #Operation,
	found        : Array[Finding],
	in_fragments : #Map[String, Array[Finding]],
) -> () {
	all = arrays.append(found, arrays.flat_map(sets.to_array(reached(context, operation.selections)), (name : String) -> Array[Finding] {
		maps.get(in_fragments, name) |> options.default_value(arrays.of())
	}))
	usages = arrays.choose(all, (finding : Finding) -> Option[#Usage] { finding |> (usage : #Usage) { #Some(usage) } & (_) { #None() } })
	arrays.each(usages, (usage : #Usage) {
		arrays.find(operation.variables, (variable : #Variable) -> Bool { variable.name == usage.name })
		|> (#None()) { refuse(context, usage.at, "There is no variable '$" <> usage.name <> "'.") }
		 & (#Some(variable)) {
			@if(
				can_use(variable, usage.type),
				(),
				refuse(context, usage.at, "'$" <> usage.name <> "' is of the type '" <> type_text(variable.type) <> "', but '" <> type_text(usage.type) <> "' is expected."),
			)
		 }
	})
	arrays.each(operation.variables, (variable : #Variable) {
		is_used = arrays.exists(usages, (usage : #Usage) -> Bool { usage.name == variable.name })
		@if(is_used, (), refuse(context, variable.at, "Nothing uses the variable '$" <> variable.name <> "'."))
	})
}

// Whether a variable can be where a type is expected. One that can be null, but has a default, can be where null cannot.
can_use = (variable : #Variable, wanted : Type) -> Bool {
	has_default = variable.default |> (#Some(documents.#Literal(#Null()))) { #False() } & (#Some(_)) { #True() } & (#None()) { #False() }
	(variable.type, wanted)
	|> ((#Required(_), _)) { fits(variable.type, wanted) }
	 & ((_, #Required(needed))) { has_default && fits(variable.type, needed) }
	 & (_) { fits(variable.type, wanted) }
}

fits = (type : Type, wanted : Type) -> Bool {
	(type, wanted)
	|> ((#Required(own), #Required(needed))) { fits(own, needed) }
	 & ((_, #Required(_))) { #False() }
	 & ((#Required(own), _)) { fits(own, wanted) }
	 & ((#List(own), #List(needed))) { fits(own, needed) }
	 & ((#Name(own), #Name(needed))) { own == needed }
	 & (_) { #False() }
}

// ---- Size ----

// How many fields selections ask for, where a use of a fragment is one as well, how many levels they have, and how often a
// list of the types themselves is in another one, each of which has all of the types again.
Size = (fields = Int, levels = Int, lists = Int)

check_size = (context : #Context, document : #Document, limits : #Limits) -> () {
	states.cell(maps.empty(), (read : () -> #Map[String, Size], write : (#Map[String, Size]) -> (), _ : ((#Map[String, Size]) -> #Map[String, Size]) -> #Map[String, Size]) {
		// The size of a fragment is found once, however often it is used.
		size_of = (spread : #Spread) -> Size {
			maps.get(read(), spread.name)
			|> (#Some(size)) { size }
			 & (#None()) {
				size = maps.get(context.fragments, spread.name)
					|> (#Some(fragment)) { total(fragment.selections) }
					 & (#None()) { (fields = 0, levels = 0, lists = 0) }
				write(maps.insert(read(), spread.name, size))
				size
			 }
		}
		total = (selections : Array[Selection]) -> Size {
			arrays.fold(selections, (fields = 0, levels = 0, lists = 0), (sum : Size, selection : Selection) -> Size {
				size = selection
					|> (spread : #Spread) {
						inner = size_of(spread)
						(fields = inner.fields + 1, levels = inner.levels, lists = inner.lists)
					}
					 & (inline : #Inline) { total(inline.selections) }
					 & (field : #Field) {
						inner = total(field.selections)
						is_schema = field.name == "__schema" || field.name == "__type"
						is_list = arrays.contains(arrays.of("fields", "inputFields", "interfaces", "possibleTypes"), field.name)
						@if(is_schema && inner.lists > 2, refuse(context, field.at, "'" <> field.name <> "' cannot ask for lists of types within each other this often."), ())
						(
							fields = inner.fields + 1,
							levels = @if(is_schema, 1, inner.levels + 1),
							lists  = inner.lists + @if(is_list, 1, 0),
						)
					 }
				(
					fields = math.min(sum.fields + size.fields, limits.fields + 1),
					levels = math.max(sum.levels, size.levels),
					lists  = math.max(sum.lists, size.lists),
				)
			})
		}
		sizes = arrays.map(document.operations, (operation : #Operation) -> (#Operation, Size) { (operation, total(operation.selections)) })
		arrays.each(sizes, ((operation : #Operation, size : Size)) {
			@if(size.levels > limits.levels, refuse(context, operation.at, "The document asks for more than " <> show(limits.levels) <> " levels of fields."), ())
		})
		all = arrays.sum(arrays.map(sizes, ((_ : #Operation, size : Size)) -> Int { size.fields }))
		@if(all > limits.fields, context.emit(#Problem(
			message    = "The document asks for more than " <> show(limits.fields) <> " fields.",
			at         = arrays.of(),
			is_missing = #False(),
		)), ())
	})
}

// ---- Merging ----

// A field where it is asked for: the type that has it, and its own type.
Asked = (owner = String, field = #Field, type = Type)

// Fields with one name in the answer have to be one field, or to have answers of one form where they are of types that
// one value cannot both have.
check_merging = (context : #Context, document : #Document) -> () {
	states.cell(sets.empty(), (read : () -> #Set[Int], write : (#Set[Int]) -> (), _ : ((#Set[Int]) -> #Set[Int]) -> #Set[Int]) {
		// What a field asks for is checked once, however often its fragment is used.
		is_new = (field : #Field) -> Bool {
			is_known = sets.contains(read(), field.at)
			@if(is_known, (), write(sets.add(read(), field.at)))
			not(is_known)
		}
		arrays.each(document.operations, (operation : #Operation) {
			check_groups(context, is_new, asked(context, operation.selections, root_of(operation.kind)), #True())
		})
	})
}

asked = (context : #Context, selections : Array[Selection], owner : String) -> Array[Asked] {
	arrays.flat_map(selections, (selection : Selection) -> Array[Asked] {
		selection
		|> (field : #Field) {
			field_in(context.types, owner, field.name)
			|> (#Some(found)) { arrays.of((owner = owner, field = field, type = found.type)) }
			 & (#None()) { arrays.of() }
		}
		 & (inline : #Inline) { asked(context, inline.selections, options.default_value(inline.on, owner)) }
		 & (spread : #Spread) {
			maps.get(context.fragments, spread.name)
			|> (#Some(fragment)) { asked(context, fragment.selections, fragment.on) }
			 & (#None()) { arrays.of() }
		 }
	})
}

within = (context : #Context, group : Array[Asked]) -> Array[Asked] {
	arrays.flat_map(group, (one : Asked) -> Array[Asked] { asked(context, one.field.selections, name_of(one.type)) })
}

groups_of = (all : Array[Asked]) -> Array[(String, Array[Asked])] {
	arrays.group_by(all, (one : Asked) -> String { one.field.key })
}

conflict = (context : #Context, key : String, group : Array[Asked], what : String) -> () {
	context.emit(#Problem(
		message    = "There are several fields with the name '" <> key <> "', which have different " <> what <> ". Give one of them another name.",
		at         = arrays.map(group, (one : Asked) -> Int { one.field.at }),
		is_missing = #False(),
	))
}

// 'has_forms' says that the forms of the answers are to be compared as well, which nothing around these fields has done.
check_groups = (context : #Context, is_new : (#Field) -> Bool, all : Array[Asked], has_forms : Bool) -> () {
	arrays.each(groups_of(all), ((key : String, group : Array[Asked])) { check_same(context, is_new, key, group, has_forms) })
}

is_one = (group : Array[Asked]) -> Bool {
	first = arrays.at(group, 0).field.at
	arrays.forall(group, (one : Asked) -> Bool { one.field.at == first })
}

check_same = (context : #Context, is_new : (#Field) -> Bool, key : String, group : Array[Asked], has_forms : Bool) -> () {
	first = arrays.at(group, 0)
	@if(is_one(group), @if(is_new(first.field), check_groups(context, is_new, within(context, arrays.of(first)), #True()), ()), {
		// What is asked for of a type with cases can meet every other field.
		(open, own) = arrays.partition(group, (one : Asked) -> Bool {
			form_of(context.types, one.owner) |> (#Some(_ : #Union)) { #True() } & (_) { #False() }
		})
		by_owner = arrays.group_by(own, (one : Asked) -> String { one.owner })
		@if(
			arrays.length(by_owner) > 1,
			{
				@if(has_forms, check_forms(context, key, group), ())
				arrays.each(by_owner, ((_ : String, same : Array[Asked])) {
					check_same(context, is_new, key, arrays.append(same, open), #False())
				})
			},
			@if(
				not(arrays.forall(group, (one : Asked) -> Bool { one.field.name == first.field.name })),
				conflict(context, key, group, "meanings"),
				{
					arguments = given_text(first.field.arguments)
					@if(
						arrays.forall(group, (one : Asked) -> Bool { given_text(one.field.arguments) == arguments }),
						check_groups(context, is_new, within(context, group), has_forms),
						conflict(context, key, group, "arguments"),
					)
				},
			),
		)
	})
}

check_forms = (context : #Context, key : String, group : Array[Asked]) -> () {
	form = form_text(context, arrays.at(group, 0).type)
	@if(
		arrays.forall(group, (one : Asked) -> Bool { form_text(context, one.type) == form }),
		arrays.each(groups_of(within(context, group)), ((inner : String, fields : Array[Asked])) {
			@if(is_one(fields), (), check_forms(context, inner, fields))
		}),
		conflict(context, key, group, "types"),
	)
}

// A type without the name of one that has fields, because its fields are compared.
form_text = (context : #Context, type : Type) -> String {
	type
	|> (#Name(name)) { @if(has_fields(context.types, name), "{}", name) }
	 & (#List(element)) { "[" <> form_text(context, element) <> "]" }
	 & (#Required(inner)) { form_text(context, inner) <> "!" }
}

// The arguments in the order of their names, which has no meaning.
given_text = (arguments : Array[#Argument]) -> String {
	arrays.map(arguments, (argument : #Argument) -> (String, documents.Value) { (argument.name, argument.value) })
	|> documents.#Members
	|> sorted
	|> documents.value_text
}

sorted = (value : documents.Value) -> documents.Value {
	value
	|> (documents.#Members(members)) {
		documents.#Members(
			arrays.map(members, ((name : String, member : documents.Value)) -> (String, documents.Value) { (name, sorted(member)) })
			|> arrays.sort_by((member : (String, documents.Value)) -> String { member.0 }),
		)
	}
	 & (documents.#Items(items)) { documents.#Items(arrays.map(items, sorted)) }
	 & (_) { value }
}
