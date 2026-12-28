// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Whether a document can be answered, before any of it is: the rules of Section 5 of the specification of GraphQL, and
// limits, so that a short request cannot ask for an answer without end.
//
// Not for other packages: import 'std/rpc/graphql'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Set) = std/collections/sets,
	std/concurrency/coroutines,
	std/concurrency/states,
	(if, not, show) = std/core,
	(Json) = std/data/json,
	std/data/math,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Field, #Inline, #List, #Name, #Required, #Spread) = std/rpc/graphql/documents,
	std/rpc/graphql/types,
	std/rpc/graphql/values,
)

(
	#Problem(..),
	#Limits(..),
	condition,
	fragments_by_name,
	validate,
)

// A #Problem is what is wrong with a document, with the indexes in its text at which it is. 'is_missing' says that the
// document asks for what is not there.
#Problem = (message = String, at = Array[Int], is_missing = Bool)

// #Limits are the most fields that a document can ask for, with those of a fragment at every use of it, and the most
// levels of fields within each other.
#Limits = (fields = Int, levels = Int)

// known_directives are the directives that a document can have.
known_directives = arrays.of("include", "skip")

// condition is the arguments of the directives that a document can have.
condition = arrays.of(types.#Argument(
	name        = "if",
	member      = "if",
	description = "",
	type        = #Required(#Name("Boolean")),
	default     = #None(),
	is_open     = #False(),
))

// A #Usage is a variable at a place where a type is expected.
#Usage = (name = String, type = documents.Type, at = Int)

// Finding is what a definition has: problems, variables, and the names of fragments.
Finding = #Problem | #Usage | #Spread

// A #Context is what the checks of a definition know. 'spreads' has those in each fragment.
#Context = (
	schema    = types.#Types,
	fragments = #Map[String, documents.#Fragment],
	spreads   = #Map[String, Array[#Spread]],
	emit      = (Finding) -> (),
)

// fragments_by_name returns the fragments of a document by their names.
fragments_by_name = (document : documents.#Document) -> #Map[String, documents.#Fragment] {
	named = (fragment : documents.#Fragment) -> (String, documents.#Fragment) { (fragment.name, fragment) }
	maps.from_array(arrays.map(document.fragments, named))
}

// validate returns everything that is wrong with a document. Later rules need what earlier ones make sure of, so that
// problems of different kinds can need several looks.
validate = (schema : types.#Types, document : documents.#Document, limits : #Limits) -> Array[#Problem] {
	fragments = fragments_by_name(document)
	spreads = maps.map(fragments, (fragment : documents.#Fragment) -> Array[#Spread] { spreads_in(fragment.selections) })
	findings_of = (check : (#Context) -> ()) -> Array[Finding] {
		coroutines.collect((emit : (Finding) -> ()) {
			check(#Context(schema = schema, fragments = fragments, spreads = spreads, emit = emit))
		})
	}
	// The size comes first after the names, so that the rest takes no longer than what it allows.
	first_problems(arrays.of(
		() -> Array[#Problem] { problems_in(findings_of((context) { check_names(context, document) })) },
		() -> Array[#Problem] { problems_in(findings_of((context) { check_size(context, document, limits) })) },
		() -> Array[#Problem] {
			in_fragments = maps.map(fragments, (fragment : documents.#Fragment) -> Array[Finding] {
				findings_of((context) { check_fragment(context, fragment) })
			})
			in_operations = arrays.map(document.operations, (operation : documents.#Operation) -> (documents.#Operation, Array[Finding]) {
				(operation, findings_of((context) { check_operation(context, operation) }))
			})
			problems_in(arrays.concat(arrays.of(
				arrays.flat_map(in_operations, ((_, findings)) { findings }),
				arrays.concat(maps.values(in_fragments)),
				arrays.flat_map(in_operations, ((operation : documents.#Operation, findings : Array[Finding])) -> Array[Finding] {
					findings_of((context) { check_variables(context, operation, findings, in_fragments) })
				}),
			)))
		},
		() -> Array[#Problem] { problems_in(findings_of((context) { check_merging(context, document) })) },
	))
}

// first_problems returns what the first of the checks says that finds something.
first_problems = (checks : Array[() -> Array[#Problem]]) -> Array[#Problem] {
	arrays.fold(checks, arrays.of(), (problems : Array[#Problem], check : () -> Array[#Problem]) -> Array[#Problem] {
		@if(arrays.is_empty(problems), check(), problems)
	})
}

problems_in = (findings : Array[Finding]) -> Array[#Problem] {
	arrays.choose(findings, (finding : Finding) -> Option[#Problem] { finding |> (problem : #Problem) { #Some(problem) } & (_) { #None() } })
}

refuse = (context : #Context, index : Int, message : String, is_missing : Bool = #False()) -> () {
	context.emit(#Problem(message = message, at = arrays.of(index), is_missing = is_missing))
}

// ---- Names ----

// check_unique refuses each name that several of the items have, at all of them.
check_unique = [A](context : #Context, items : Array[A], key : (A) -> String, index : (A) -> Int, message : (String) -> String) -> () {
	arrays.each(arrays.group_by(items, key), ((name : String, same : Array[A])) {
		@if(
			arrays.length(same) > 1,
			context.emit(#Problem(message = message(name), at = arrays.map(same, index), is_missing = #False())),
			(),
		)
	})
}

check_names = (context : #Context, document : documents.#Document) -> () {
	(anonymous, named) = arrays.partition(document.operations, (operation : documents.#Operation) -> Bool { options.is_none(operation.name) })
	arrays.each(anonymous, (operation) {
		@if(arrays.length(document.operations) > 1, refuse(context, operation.at, "An operation without a name has to be the only one."), ())
	})
	check_unique(
		context,
		named,
		(operation : documents.#Operation) -> String { options.default_value(operation.name, "") },
		(operation : documents.#Operation) -> Int { operation.at },
		(name : String) -> String { "There are several operations with the name '" <> name <> "'." },
	)
	check_unique(
		context,
		document.fragments,
		(fragment : documents.#Fragment) -> String { fragment.name },
		(fragment : documents.#Fragment) -> Int { fragment.at },
		(name : String) -> String { "There are several fragments with the name '" <> name <> "'." },
	)
	check_cycles(context, document)
	used = arrays.fold(document.operations, sets.empty(), (used : #Set[String], operation : documents.#Operation) -> #Set[String] {
		reached(context, operation.selections, used)
	})
	arrays.each(document.fragments, (fragment) {
		@if(sets.contains(used, fragment.name), (), refuse(context, fragment.at, "Nothing uses the fragment '" <> fragment.name <> "'."))
	})
}

// check_cycles refuses the fragments that contain themselves. Each is looked at once: 'known' has those that were, and
// 'path' those that lead to it.
check_cycles = (context : #Context, document : documents.#Document) -> () {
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
	_ = arrays.fold(document.fragments, sets.empty(), (known : #Set[String], fragment : documents.#Fragment) -> #Set[String] {
		@if(sets.contains(known, fragment.name), known, look(known, sets.empty(), fragment.name))
	})
	()
}

spreads_in = (selections : Array[documents.Selection]) -> Array[#Spread] {
	arrays.flat_map(
		selections,
		  (spread : #Spread) -> Array[#Spread] { arrays.of(spread) }
		& (#Field(selections, ..)) -> Array[#Spread] { spreads_in(selections) }
		& (#Inline(selections, ..)) -> Array[#Spread] { spreads_in(selections) },
	)
}

spreads_of = (context : #Context, name : String) -> Array[#Spread] { maps.get_or(context.spreads, name, arrays.of()) }

// reached returns the names of the fragments that selections reach, with 'known', which have been looked at.
reached = (context : #Context, selections : Array[documents.Selection], known : #Set[String] = sets.empty()) -> #Set[String] {
	follow = (known : #Set[String], spreads : Array[#Spread]) -> #Set[String] {
		arrays.fold(spreads, known, (known : #Set[String], spread : #Spread) -> #Set[String] {
			@if(sets.contains(known, spread.name), known, follow(sets.add(known, spread.name), spreads_of(context, spread.name)))
		})
	}
	follow(known, spreads_in(selections))
}

// ---- Fields ----

check_operation = (context : #Context, operation : documents.#Operation) -> () {
	root = types.root_of(operation.kind)
	check_directives(context, operation.directives, is_allowed = #False())
	check_definitions(context, operation.variables)
	@if(
		options.is_none(types.form_of(context.schema, root)),
		refuse(context, operation.at, "There is no " <> operation.kind <> " here.", is_missing = #True()),
		check_selections(context, operation.selections, root),
	)
	@if(operation.kind == "subscription", check_subscription(context, operation), ())
}

check_fragment = (context : #Context, fragment : documents.#Fragment) -> () {
	check_directives(context, fragment.directives, is_allowed = #False())
	@if(check_condition(context, fragment.on, fragment.at), check_selections(context, fragment.selections, fragment.on), ())
}

// check_condition reports whether a fragment can be of this type, and refuses it where it cannot.
check_condition = (context : #Context, type : String, index : Int) -> Bool {
	is_right = types.has_fields(context.schema, type)
	message = @if(
		options.is_none(types.form_of(context.schema, type)),
		"There is no type '" <> type <> "'.",
		"A fragment cannot be of the type '" <> type <> "', which has no fields.",
	)
	@if(is_right, (), refuse(context, index, message))
	is_right
}

check_selections = (context : #Context, selections : Array[documents.Selection], owner : String) -> () {
	arrays.each(
		selections,
		  (field : #Field) {
			check_directives(context, field.directives, is_allowed = #True())
			types.field_in(context.schema, owner, field.name)
			|> (#Some(declared)) { check_field(context, field, declared) }
			 & (#None()) { refuse(context, field.at, "'" <> owner <> "' has no field '" <> field.name <> "'.", is_missing = #True()) }
		  }
		& (inline : #Inline) {
			check_directives(context, inline.directives, is_allowed = #True())
			type = options.default_value(inline.on, owner)
			@if(check_condition(context, type, inline.at), {
				check_overlap(context, owner, type, inline.at)
				check_selections(context, inline.selections, type)
			}, ())
		}
		& (spread : #Spread) {
			check_directives(context, spread.directives, is_allowed = #True())
			context.emit(spread)
			maps.get(context.fragments, spread.name)
			|> (#Some(fragment)) {
				@if(types.has_fields(context.schema, fragment.on), check_overlap(context, owner, fragment.on, spread.at), ())
			}
			 & (#None()) { refuse(context, spread.at, "There is no fragment '" <> spread.name <> "'.") }
		},
	)
}

check_overlap = (context : #Context, owner : String, type : String, index : Int) -> () {
	possible = types.objects_in(context.schema, owner)
	@if(
		arrays.exists(types.objects_in(context.schema, type), (name) { arrays.contains(possible, name) }),
		(),
		refuse(context, index, "A '" <> owner <> "' is never a '" <> type <> "'."),
	)
}

check_field = (context : #Context, field : #Field, declared : types.#Field) -> () {
	check_arguments(context, declared.arguments, field.arguments, "'" <> field.name <> "'", field.at)
	type = types.name_of(declared.type)
	written = documents.type_text(declared.type)
	(types.has_fields(context.schema, type), field.is_leaf)
	|> ((#True(), #True())) {
		refuse(context, field.at, "'" <> field.name <> "' is a '" <> written <> "', of which a document has to select fields.")
	}
	 & ((#False(), #False())) { refuse(context, field.at, "'" <> field.name <> "' is a '" <> written <> "', which has no fields.") }
	 & ((_, #False())) { check_selections(context, field.selections, type) }
	 & (_) { () }
}

// check_arguments checks what is given, and emits the variables in it.
check_arguments = (
	context   : #Context,
	declared  : Array[types.#Argument],
	arguments : Array[documents.#Argument],
	owner     : String,
	index     : Int,
) -> () {
	reader = values.#Reader(
		schema = context.schema,
		use = (name : String, type : documents.Type, _ : String) -> Option[Json] {
			context.emit(#Usage(name = name, type = type, at = index))
			// A value that fits everywhere, because the variables are checked later.
			#Some(json.#Null())
		},
		is_json = #False(),
	)
	members = arrays.map(arguments, (argument : documents.#Argument) -> (String, documents.Value) { (argument.name, argument.value) })
	catch(() { values.read_members(reader, owner, declared, members, "") })
	|> (#Ok(_)) { () }
	 & (#Error(values.#Misfit(message))) { refuse(context, index, message) }
}

check_directives = (context : #Context, applied : Array[documents.#Directive], is_allowed : Bool) -> () {
	arrays.each(applied, (directive) {
		is_known = arrays.contains(known_directives, directive.name)
		@if(
			is_known && is_allowed,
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
		applied,
		(directive : documents.#Directive) -> String { directive.name },
		(directive : documents.#Directive) -> Int { directive.at },
		(name : String) -> String { "'@" <> name <> "' can be here only once." },
	)
}

// check_subscription refuses a subscription that does not have exactly one field, whatever its variables are.
check_subscription = (context : #Context, operation : documents.#Operation) -> () {
	fields = (selections : Array[documents.Selection]) -> Array[#Field] {
		arrays.flat_map(selections, (selection : documents.Selection) -> Array[#Field] {
			applied = selection
				|> (#Field(directives, ..)) { directives }
				 & (#Inline(directives, ..)) { directives }
				 & (#Spread(directives, ..)) { directives }
			arrays.each(applied, (directive) {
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
	selected = fields(operation.selections)
	keys = arrays.distinct(arrays.map(selected, (field) { field.key }))
	@if(arrays.length(keys) != 1, refuse(context, operation.at, "A subscription has exactly one field."), ())
	arrays.each(selected, (field) {
		@if(strings.starts_with(field.name, "__"), refuse(context, field.at, "A subscription cannot ask for '" <> field.name <> "'."), ())
	})
}

// ---- Variables ----

check_definitions = (context : #Context, variables : Array[documents.#Variable]) -> () {
	check_unique(
		context,
		variables,
		(variable : documents.#Variable) -> String { variable.name },
		(variable : documents.#Variable) -> Int { variable.at },
		(name : String) -> String { "There are several variables with the name '$" <> name <> "'." },
	)
	arrays.each(variables, (variable) {
		check_directives(context, variable.directives, is_allowed = #False())
		type = types.name_of(variable.type)
		@if(
			types.can_be_given(context.schema, type),
			variable.default
			|> (#Some(value)) {
				use = (_ : String, _ : documents.Type, _ : String) -> Option[Json] { #None() }
				reader = values.#Reader(schema = context.schema, use = use, is_json = #False())
				catch(() { values.read(reader, variable.type, value, "$" <> variable.name) })
				|> (#Ok(_)) { () }
				 & (#Error(values.#Misfit(message))) { refuse(context, variable.at, message) }
			}
			 & (#None()) { () },
			refuse(context, variable.at, @if(
				options.is_none(types.form_of(context.schema, type)),
				"There is no type '" <> type <> "'.",
				"A variable cannot be of the type '" <> type <> "', which is one of answers.",
			)),
		)
	})
}

// check_variables refuses the variables that an operation uses, also in fragments, and does not have, and those that it
// has and does not use.
check_variables = (
	context      : #Context,
	operation    : documents.#Operation,
	findings     : Array[Finding],
	in_fragments : #Map[String, Array[Finding]],
) -> () {
	names = sets.to_array(reached(context, operation.selections))
	with_fragments = arrays.append(findings, arrays.flat_map(names, (name) { maps.get_or(in_fragments, name, arrays.of()) }))
	usages = arrays.choose(with_fragments, (finding : Finding) -> Option[#Usage] {
		finding |> (usage : #Usage) { #Some(usage) } & (_) { #None() }
	})
	// The first of the variables with one name counts.
	declared = maps.from_array(arrays.map(arrays.reverse(operation.variables), (variable) { (variable.name, variable) }))
	arrays.each(usages, (usage) {
		maps.get(declared, usage.name)
		|> (#None()) { refuse(context, usage.at, "There is no variable '$" <> usage.name <> "'.") }
		 & (#Some(variable)) {
			@if(can_use(variable, usage.type), (), {
				written = documents.type_text(variable.type)
				expected = documents.type_text(usage.type)
				refuse(context, usage.at, "'$" <> usage.name <> "' is of the type '" <> written <> "', but '" <> expected <> "' is expected.")
			})
		 }
	})
	used = sets.from_array(arrays.map(usages, (usage) { usage.name }))
	arrays.each(operation.variables, (variable) {
		@if(sets.contains(used, variable.name), (), refuse(context, variable.at, "Nothing uses the variable '$" <> variable.name <> "'."))
	})
}

// can_use reports whether a variable can be where a type is expected. One that can be null, but has a default, can be
// where null cannot.
can_use = (variable : documents.#Variable, expected : documents.Type) -> Bool {
	has_default = variable.default
		|> (#Some(documents.#Literal(json.#Null()))) { #False() }
		 & (#Some(_)) { #True() }
		 & (#None()) { #False() }
	(variable.type, expected)
	|> ((#Required(_), _)) { fits(variable.type, expected) }
	 & ((_, #Required(needed))) { has_default && fits(variable.type, needed) }
	 & (_) { fits(variable.type, expected) }
}

fits = (type : documents.Type, expected : documents.Type) -> Bool {
	(type, expected)
	|> ((#Required(inner), #Required(needed))) { fits(inner, needed) }
	 & ((_, #Required(_))) { #False() }
	 & ((#Required(inner), _)) { fits(inner, expected) }
	 & ((#List(element), #List(needed))) { fits(element, needed) }
	 & ((#Name(name), #Name(needed))) { name == needed }
	 & (_) { #False() }
}

// ---- Size ----

// Size is how many fields selections ask for, where a use of a fragment is one as well, how many levels they have, and
// how often a list of the types themselves is in another one, each of which has all of the types again.
Size = (fields = Int, levels = Int, lists = Int)

no_size = (fields = 0, levels = 0, lists = 0)

check_size = (context : #Context, document : documents.#Document, limits : #Limits) -> () {
	Sizes = #Map[String, Size]
	states.cell(maps.empty(), (read : () -> Sizes, write : (Sizes) -> (), _ : ((Sizes) -> Sizes) -> Sizes) {
		// The size of a fragment is found once, however often it is used.
		size_of = (spread : #Spread) -> Size {
			maps.get(read(), spread.name)
			|> (#Some(size)) { size }
			 & (#None()) {
				size = maps.get(context.fragments, spread.name)
					|> (#Some(fragment)) { total(fragment.selections) }
					 & (#None()) { no_size }
				write(maps.insert(read(), spread.name, size))
				size
			 }
		}
		total = (selections : Array[documents.Selection]) -> Size {
			arrays.fold(selections, no_size, (sum : Size, selection : documents.Selection) -> Size {
				size = selection
					|> (spread : #Spread) {
						inner = size_of(spread)
						(..inner, fields = inner.fields + 1)
					}
					 & (inline : #Inline) { total(inline.selections) }
					 & (field : #Field) {
						inner = total(field.selections)
						is_schema = field.name == "__schema" || field.name == "__type"
						is_list = arrays.contains(arrays.of("fields", "inputFields", "interfaces", "possibleTypes"), field.name)
						@if(
							is_schema && inner.lists > 2,
							refuse(context, field.at, "'" <> field.name <> "' cannot ask for lists of types within each other this often."),
							(),
						)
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
		sizes = arrays.map(document.operations, (operation : documents.#Operation) -> (documents.#Operation, Size) {
			(operation, total(operation.selections))
		})
		arrays.each(sizes, ((operation : documents.#Operation, size : Size)) {
			@if(
				size.levels > limits.levels,
				refuse(context, operation.at, "The document asks for more than " <> show(limits.levels) <> " levels of fields."),
				(),
			)
		})
		field_count = arrays.sum(arrays.map(sizes, ((_, size)) { size.fields }))
		@if(field_count > limits.fields, context.emit(#Problem(
			message    = "The document asks for more than " <> show(limits.fields) <> " fields.",
			at         = arrays.of(),
			is_missing = #False(),
		)), ())
	})
}

// ---- Merging ----

// Asked is a field where it is asked for: the type that has it, and its own type.
Asked = (owner = String, field = #Field, type = documents.Type)

// check_merging checks that fields with one name in the answer are one field, or have answers of one form where they
// are of types that one value cannot both have.
check_merging = (context : #Context, document : documents.#Document) -> () {
	states.cell(sets.empty(), (read : () -> #Set[Int], write : (#Set[Int]) -> (), _ : ((#Set[Int]) -> #Set[Int]) -> #Set[Int]) {
		// What a field asks for is checked once, however often its fragment is used.
		is_new = (field : #Field) -> Bool {
			is_known = sets.contains(read(), field.at)
			@if(is_known, (), write(sets.add(read(), field.at)))
			not(is_known)
		}
		arrays.each(document.operations, (operation) {
			fields = asked(context, operation.selections, types.root_of(operation.kind))
			check_groups(context, is_new, fields, has_forms = #True())
		})
	})
}

asked = (context : #Context, selections : Array[documents.Selection], owner : String) -> Array[Asked] {
	arrays.flat_map(selections, (selection : documents.Selection) -> Array[Asked] {
		selection
		|> (field : #Field) {
			types.field_in(context.schema, owner, field.name)
			|> (#Some(declared)) { arrays.of((owner = owner, field = field, type = declared.type)) }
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

inside = (context : #Context, group : Array[Asked]) -> Array[Asked] {
	arrays.flat_map(group, (one : Asked) -> Array[Asked] { asked(context, one.field.selections, types.name_of(one.type)) })
}

groups_of = (fields : Array[Asked]) -> Array[(String, Array[Asked])] {
	arrays.group_by(fields, (one : Asked) -> String { one.field.key })
}

refuse_conflict = (context : #Context, key : String, group : Array[Asked], difference : String) -> () {
	context.emit(#Problem(
		message    = "There are several fields with the name '" <> key <> "', which have different " <> difference <> ". Give one of them another name.",
		at         = arrays.map(group, (one : Asked) -> Int { one.field.at }),
		is_missing = #False(),
	))
}

// check_groups checks the fields with each name in the answer. 'has_forms' says that the forms of the answers are to be
// compared as well, which nothing around these fields has done.
check_groups = (context : #Context, is_new : (#Field) -> Bool, fields : Array[Asked], has_forms : Bool) -> () {
	arrays.each(groups_of(fields), ((key : String, group : Array[Asked])) { check_same(context, is_new, key, group, has_forms) })
}

is_single = (group : Array[Asked]) -> Bool {
	first = arrays.at(group, 0).field.at
	arrays.all(group, (one : Asked) -> Bool { one.field.at == first })
}

check_same = (context : #Context, is_new : (#Field) -> Bool, key : String, group : Array[Asked], has_forms : Bool) -> () {
	first = arrays.at(group, 0)
	@if(
		is_single(group),
		@if(is_new(first.field), check_groups(context, is_new, inside(context, arrays.of(first)), has_forms = #True()), ()),
		check_several(context, is_new, key, group, has_forms),
	)
}

check_several = (context : #Context, is_new : (#Field) -> Bool, key : String, group : Array[Asked], has_forms : Bool) -> () {
	// What is asked for of a type with cases can meet every other field.
	(open, own) = arrays.partition(group, (one : Asked) -> Bool {
		types.form_of(context.schema, one.owner) |> (#Some(_ : types.#Union)) { #True() } & (_) { #False() }
	})
	by_owner = arrays.group_by(own, (one : Asked) -> String { one.owner })
	@if(arrays.length(by_owner) > 1, {
		@if(has_forms, check_forms(context, key, group), ())
		arrays.each(by_owner, ((_ : String, same : Array[Asked])) {
			check_same(context, is_new, key, arrays.append(same, open), has_forms = #False())
		})
	}, check_one_value(context, is_new, key, group, has_forms))
}

// check_one_value checks fields with one name that one value can have at once, which have to ask for one thing.
check_one_value = (context : #Context, is_new : (#Field) -> Bool, key : String, group : Array[Asked], has_forms : Bool) -> () {
	first = arrays.at(group, 0).field
	arguments = arguments_text(first.arguments)
	has_one_name = arrays.all(group, (one : Asked) -> Bool { one.field.name == first.name })
	has_same_arguments = arrays.all(group, (one : Asked) -> Bool { arguments_text(one.field.arguments) == arguments })
	(has_one_name, has_same_arguments)
	|> ((#False(), _)) { refuse_conflict(context, key, group, "meanings") }
	 & ((_, #False())) { refuse_conflict(context, key, group, "arguments") }
	 & (_) { check_groups(context, is_new, inside(context, group), has_forms) }
}

check_forms = (context : #Context, key : String, group : Array[Asked]) -> () {
	form = form_text(context, arrays.at(group, 0).type)
	@if(
		arrays.all(group, (one : Asked) -> Bool { form_text(context, one.type) == form }),
		arrays.each(groups_of(inside(context, group)), ((name : String, fields : Array[Asked])) {
			@if(is_single(fields), (), check_forms(context, name, fields))
		}),
		refuse_conflict(context, key, group, "types"),
	)
}

// form_text returns a type without the name of one that has fields, because its fields are compared.
form_text = (context : #Context, type : documents.Type) -> String {
	type
	|> (#Name(name)) { @if(types.has_fields(context.schema, name), "{}", name) }
	 & (#List(element)) { "[" <> form_text(context, element) <> "]" }
	 & (#Required(inner)) { form_text(context, inner) <> "!" }
}

// arguments_text returns the arguments as they are written, in the order of their names, which has no meaning.
arguments_text = (arguments : Array[documents.#Argument]) -> String {
	arrays.map(arguments, (argument : documents.#Argument) -> (String, documents.Value) { (argument.name, argument.value) })
	|> documents.#Members
	|> sort_members
	|> documents.value_text
}

// sort_members returns a value in which the members of each value are in the order of their names.
sort_members : (documents.Value) -> documents.Value =
	  (documents.#Members(members)) {
		documents.#Members(
			arrays.map(members, ((name : String, member : documents.Value)) -> (String, documents.Value) { (name, sort_members(member)) })
			|> arrays.sort_by(((name, _)) { name }),
		)
	  }
	& (documents.#Items(items)) { documents.#Items(arrays.map(items, sort_members)) }
	& (value : documents.#Use | documents.#Literal | documents.#Constant) { value }
