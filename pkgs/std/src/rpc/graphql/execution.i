// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// How a document is answered. All values at one place of the answer are written together, so that a link is asked once
// for everything that the place needs, however many values there are: the authors of a hundred books are one question.
//
// A document becomes functions first, which reads everything that it gives. Whatever is wrong with that is said before
// anything is done.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, not, show) = std/core,
	(#Null, Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#About, #Failed, #Handler) = std/rpc,
	(#Directive, #Document, #Field, #Fragment, #Inline, #InvalidDocument, #List, #Name, #Operation, #Required, #Spread, #Variable, Kind, Selection, Type, Value, parse, place_in) =
		std/rpc/graphql/documents,
	(schema_data, type_data, type_member) = std/rpc/graphql/introspection,
	(#Union, field_in, form_of, objects_in, root_of) = std/rpc/graphql/types,
	(#Limits, #Problem, condition, fragments_by_name, validate) = std/rpc/graphql/validation,
	(#Misfit, #Reader, public_path, read, read_members, value_of) = std/rpc/graphql/values,
)

(
	#Link(..),
	#Server(..),
	#Request(..),
	#Answer(..),
	#Refused(..),
	#Prepared(..),
	memory,
	prepare,
	refusal_text,
)

// A member of a type that is loaded when a document asks for it. 'accept' reads what is given, and the function that it
// returns loads the member for all of these values, in their order.
#Link = [N](
	owner  = String,
	about  = #About,
	accept = (Json) <- (#Fail[schemas.#Invalid]) -> { (Array[Json]) <- (..N) -> Array[Json] },
)

#Server = [N](
	types      = types.#Types,
	procedures = #Map[String, #Handler[(..N)]],
	links      = Array[#Link[(..N)]],
	limits     = #Limits,
	batch      = Int,
	known      = #Known,
)

// The documents that have been read and found right, by their texts, because clients ask with the same ones again and
// again.
#Known = (find = (String) -> Option[#Document], keep = (String, #Document) -> ())

// Remembers documents whose texts have at most 'size' characters together, and begins again when there are more.
memory = (size : Int) -> #Known {
	states.cell((documents = maps.empty(), used = 0), (read : () -> Kept, _ : (Kept) -> (), change : ((Kept) -> Kept) -> Kept) -> #Known {
		#Known(
			find = (source : String) -> Option[#Document] { maps.get(read().documents, source) },
			keep = (source : String, document : #Document) -> () {
				length = strings.length(source)
				_ = change((kept : Kept) -> Kept {
					is_full = kept.used + length > size
					before = @if(is_full, maps.empty(), kept.documents)
					@if(
						length > size || maps.contains_key(before, source),
						kept,
						(documents = maps.insert(before, source, document), used = length + @if(is_full, 0, kept.used)),
					)
				})
				()
			},
		)
	})
}

Kept = (documents = #Map[String, #Document], used = Int)

#Request = (query = String, operation = Option[String], variables = #Map[String, Json])

// The text of an answer, and the status of HTTP that says whether all of it is there, a part of it, or nothing.
#Answer = (text = String, status = Int)

// Why a request is not answered, and the status of HTTP that says so.
#Refused = (status = Int, errors = Array[Json])

// A request that can be answered. 'run' passes every answer to its argument: a subscription has any number of them, and
// the others have one.
#Prepared = [N](kind = Kind, run = ((#Answer) -> ()) <- (..N) -> ())

// The answer that says why there is none.
refusal_text = (refused : #Refused) -> String { "{\"errors\":" <> json.stringify(refused.errors) <> "}" }

// ---- Preparing ----

prepare = [N](server : #Server[(..N)], request : #Request) -> #Prepared[(..N)] {
	refuse = (problems : Array[#Problem], status : Int) {
		raise(#Refused(status = status, errors = arrays.map(problems, (problem : #Problem) -> Json {
			maps.from_array(arrays.concat(arrays.of(
				arrays.of(("message", problem.message)),
				@if(arrays.is_empty(problem.at), arrays.of(), arrays.of(("locations", locations(request.query, problem.at)))),
				@if(problem.is_missing, arrays.of(("extensions", json.object(status = 404))), arrays.of()),
			)))
		})))
	}
	refuse_one = (message : String, at : Array[Int], status : Int = 422) {
		refuse(arrays.of(#Problem(message = message, at = at, is_missing = #False())), status)
	}
	document = server.known.find(request.query)
		|> (#Some(document)) { document }
		 & (#None()) {
			document = catch(() { parse(request.query) })
				|> (#Ok(document)) { document }
				 & (#Error(#InvalidDocument(message, at))) { refuse_one(message, arrays.of(at), status = 400) }
			problems = validate(server.types, document, server.limits)
			@if(arrays.is_empty(problems), server.known.keep(request.query, document), refuse(problems, 422))
			document
		 }
	operation = chosen(document, request.operation)
		|> (#Some(operation)) { operation }
		 & (#None()) {
			message = @if(
				options.is_some(request.operation),
				"The document has no operation with this name.",
				"The request has to name one of the operations of the document.",
			)
			refuse_one(message, arrays.of())
		 }
	catch(() {
		plan = #Plan(
			server    = server,
			source    = request.query,
			fragments = fragments_by_name(document),
			variables = variables_of(server, operation, request.variables),
		)
		run = @if(operation.kind == "subscription", subscribed(plan, operation), answered(plan, operation))
		#Prepared(kind = operation.kind, run = run)
	})
	|> (#Ok(prepared)) { prepared }
	 & (#Error(#Misfit(message))) { refuse_one(message, arrays.of(operation.at)) }
	 & (#Error(refused : #Refused)) { raise(refused) }
}

locations = (source : String, at : Array[Int]) -> Json {
	arrays.map(at, (index : Int) -> Json {
		(line, column) = place_in(source, index)
		json.object(line = line, column = column)
	})
}

chosen = (document : #Document, name : Option[String]) -> Option[#Operation] {
	name
	|> (#None()) { @if(arrays.length(document.operations) == 1, arrays.first(document.operations), #None()) }
	 & (_) { arrays.find(document.operations, (operation : #Operation) -> Bool { operation.name == name }) }
}

// The data of the variables. One that is not given, and has no default, is not there.
variables_of = [N](server : #Server[(..N)], operation : #Operation, variables : #Map[String, Json]) -> #Map[String, Json] {
	reader = (is_json : Bool) -> #Reader[()] {
		#Reader(types = server.types, use = (_ : String, _ : Type, _ : String) -> Option[Json] { #None() }, is_json = is_json)
	}
	arrays.choose(operation.variables, (variable : #Variable) -> Option[(String, Json)] {
		place = "$" <> variable.name
		(maps.get(variables, variable.name), variable.default)
		|> ((#Some(value), _)) { read(reader(#True()), variable.type, value_of(value), place) }
		 & ((#None(), #Some(default))) { read(reader(#False()), variable.type, default, place) }
		 & ((#None(), #None())) {
			@if(types.is_required(variable.type), values.misfit(place, "This variable is required."), #None())
		 }
		|> (#Some(value)) { #Some((variable.name, value)) }
		 & (#None()) { #None() }
	})
	|> maps.from_array
}

#Plan = [N](
	server    = #Server[(..N)],
	source    = String,
	fragments = #Map[String, #Fragment],
	variables = #Map[String, Json],
)

// The data that is given to a field or a directive.
given_to = [N](plan : #Plan[(..N)], wanted : Array[types.#Argument], arguments : Array[documents.#Argument], owner : String) -> #Map[String, Json] {
	use = (name : String, type : Type, place : String) -> Option[Json] {
		(maps.get(plan.variables, name), type)
		|> ((#Some(#Null()), _ : #Required)) { values.misfit(place, "'$" <> name <> "' is null, but a value is required.") }
		 & ((found, _)) { found }
	}
	members = arrays.map(arguments, (argument : documents.#Argument) -> (String, Value) { (argument.name, argument.value) })
	read_members(#Reader(types = plan.server.types, use = use, is_json = #False()), owner, wanted, members, "")
}

// ---- Selecting ----

// The fields that these selections ask of a type, by their names in the answer.
selected = [N](plan : #Plan[(..N)], owner : String, selections : Array[Selection]) -> Array[(String, Array[#Field])] {
	is_included = (directives : Array[#Directive]) -> Bool {
		arrays.all(directives, (directive : #Directive) -> Bool {
			given = given_to(plan, condition, directive.arguments, "'@" <> directive.name <> "'")
			maps.get(given, "if") == #Some(@if(directive.name == "include", #True(), #False()))
		})
	}
	applies = (type : String) -> Bool { arrays.contains(objects_in(plan.server.types, type), owner) }
	states.cell(arrays.of(), (read : () -> Array[String], write : (Array[String]) -> (), _ : ((Array[String]) -> Array[String]) -> Array[String]) {
		fields = (selections : Array[Selection]) -> Array[#Field] {
			arrays.flat_map(
				selections,
				  (field : #Field) -> Array[#Field] { @if(is_included(field.directives), arrays.of(field), arrays.of()) }
				& (inline : #Inline) -> Array[#Field] {
					type = options.default_value(inline.on, owner)
					@if(is_included(inline.directives) && applies(type), fields(inline.selections), arrays.of())
				}
				& (spread : #Spread) -> Array[#Field] {
					@if(is_included(spread.directives) && not(arrays.contains(read(), spread.name)), {
						write(arrays.append(read(), arrays.of(spread.name)))
						fragment = options.or_panic(maps.get(plan.fragments, spread.name))
						@if(applies(fragment.on), fields(fragment.selections), arrays.of())
					}, arrays.of())
				},
			)
		}
		arrays.group_by(fields(selections), (field : #Field) -> String { field.key })
	})
}

inside = (fields : Array[#Field]) -> Array[Selection] {
	arrays.flat_map(fields, (field : #Field) -> Array[Selection] { field.selections })
}

// ---- Writing ----

// Writes all values at one place. 'waits' says whether this asks a link, and so can take a while.
#Writer = [N](write = Write[(..N)], waits = Bool)

Write = [N](Array[Json]) <- (..N, #Fail[#Refused]) -> Array[String]

// How many links are asked at the same time for one place of the answer.
most_at_once = 16

// Several parts, at the same time if more than one of them can take a while.
several = [A, B, N](parts : Array[A], waits : (A) -> Bool, ask : (A) <- (..N) -> B) -> Array[B] {
	@if(arrays.count(parts, waits) > 1, tasks.map(parts, ask, most_at_once), arrays.map(parts, ask))
}

writer = [N](plan : #Plan[(..N)], type : Type, selections : Array[Selection]) -> #Writer[(..N)] {
	type
	|> (#Required(inner)) { writer(plan, inner, selections) }
	 & (#List(element)) {
		inner = writer(plan, element, selections)
		present(#Writer(write = (values : Array[Json]) -> Array[String] { write_lists(values, inner.write) }, waits = inner.waits))
	 }
	 & (#Name(name)) {
		form_of(plan.server.types, name)
		|> (#Some(#Union(cases))) {
			groups = arrays.map(cases, ((case : String, type : String)) -> Group[(..N)] {
				(is_in = (value : Json) -> Bool { case_of(value) == case }, writer = object_writer(plan, type, selections))
			})
			present(#Writer(
				write = (values : Array[Json]) -> Array[String] { write_groups(values, groups) },
				waits = arrays.exists(groups, (group : Group[(..N)]) -> Bool { group.writer.waits }),
			))
		}
		 & (#Some(_ : types.#Object)) { present(object_writer(plan, name, selections)) }
		 & (_) { #Writer(write = (values : Array[Json]) -> Array[String] { arrays.map(values, (value : Json) -> String { json.stringify(value) }) }, waits = #False()) }
	 }
}

// Values that have a writer of their own.
Group = [N](is_in = (Json) -> Bool, writer = #Writer[(..N)])

case_of = (value : Json) -> String {
	value |> (name : String) { name } & (_) { json.get(value, "$type") |> (#Some(name : String)) { name } & (_) { "" } }
}

// The writer for values of which some are null.
present = [N](inner : #Writer[(..N)]) -> #Writer[(..N)] {
	is_null = (value : Json) -> Bool { value |> (#Null()) { #True() } & (_) { #False() } }
	nulls = #Writer(write = (values : Array[Json]) -> Array[String] { arrays.map(values, (_ : Json) -> String { "null" }) }, waits = #False())
	groups = arrays.of[Group[(..N)]](
		(is_in = (value : Json) -> Bool { not(is_null(value)) }, writer = inner),
		(is_in = is_null, writer = nulls),
	)
	#Writer(
		write = (values : Array[Json]) -> Array[String] {
			@if(arrays.exists(values, is_null), write_groups(values, groups), inner.write(values))
		},
		waits = inner.waits,
	)
}

// Writes the values of each group together, and puts the texts in the order of the values.
write_groups = [N](values : Array[Json], groups : Array[Group[(..N)]]) -> Array[String] {
	numbered = arrays.indexed(values)
	several(groups, (group : Group[(..N)]) -> Bool { group.writer.waits }, (group : Group[(..N)]) -> Array[(Int, String)] {
		(places, own) = arrays.unzip(arrays.filter(numbered, ((_ : Int, value : Json)) -> Bool { group.is_in(value) }))
		@if(arrays.is_empty(own), arrays.of(), arrays.zip(places, group.writer.write(own)))
	})
	|> arrays.concat
	|> arrays.sort_by(((place : Int, _ : String)) -> Int { place })
	|> arrays.map(((_ : Int, text : String)) -> String { text })
}

// Writes the elements of all lists together.
write_lists = [N](values : Array[Json], write : Write[(..N)]) -> Array[String] {
	lists = arrays.map(values, (value : Json) -> Array[Json] { value |> (items : Array[Json]) { items } & (_) { arrays.of() } })
	texts = write(arrays.concat(lists))
	states.cell(0, (read : () -> Int, move : (Int) -> (), _ : ((Int) -> Int) -> Int) -> Array[String] {
		arrays.map(lists, (list : Array[Json]) -> String {
			start = read()
			move(start + arrays.length(list))
			"[" <> strings.join(arrays.slice(texts, start, arrays.length(list)), ",") <> "]"
		})
	})
}

object_writer = [N](plan : #Plan[(..N)], owner : String, selections : Array[Selection]) -> #Writer[(..N)] {
	columns = arrays.map(selected(plan, owner, selections), ((key : String, fields : Array[#Field])) -> #Writer[(..N)] {
		column_writer(plan, owner, fields, "\"" <> key <> "\":")
	})
	waits = (column : #Writer[(..N)]) -> Bool { column.waits }
	#Writer(
		write = (rows : Array[Json]) -> Array[String] {
			@if(arrays.is_empty(rows), arrays.of(), {
				texts = several(columns, waits, (column : #Writer[(..N)]) -> Array[String] { column.write(rows) })
				arrays.init(arrays.length(rows), (row : Int) -> String {
					"{" <> strings.join(arrays.map(texts, (column : Array[String]) -> String { arrays.at(column, row) }), ",") <> "}"
				})
			})
		},
		waits = arrays.exists(columns, waits),
	)
}

// Writes one field of each of these values, with its name.
column_writer = [N](plan : #Plan[(..N)], owner : String, fields : Array[#Field], name : String) -> #Writer[(..N)] {
	first = arrays.at(fields, 0)
	found = options.or_panic(field_in(plan.server.types, owner, first.name))
	inner = writer(plan, found.type, inside(fields))
	each = (member : (Json) -> Json) -> #Writer[(..N)] {
		#Writer(write = (rows : Array[Json]) -> Array[String] {
			arrays.map(inner.write(arrays.map(rows, member)), (text : String) -> String { name <> text })
		}, waits = inner.waits)
	}
	is_wanted = (link : #Link[(..N)]) -> Bool { link.owner == owner && link.about.name == found.member }
	arrays.find(plan.server.links, is_wanted)
	|> (#Some(link)) {
		load = accepted(plan, link.about, found.arguments, first, link.accept)
		#Writer(write = (rows : Array[Json]) -> Array[String] {
			// Lists of lists grow with every level, so the size of the document does not limit them.
			@if(arrays.length(rows) > plan.server.batch, raise(#Refused(status = 422, errors = arrays.of(json.object(
				message   = "'" <> first.name <> "' is asked for more than " <> show(plan.server.batch) <> " times. Ask for shorter lists.",
				locations = locations(plan.source, arrays.of(first.at)),
			)))), ())
			loaded = load(rows)
			@if(
				arrays.length(loaded) == arrays.length(rows),
				(),
				panic("graphql: the link '" <> link.about.name <> "' of '" <> owner <> "' has " <> show(arrays.length(loaded)) <> " answers for " <> show(arrays.length(rows)) <> " values."),
			)
			arrays.map(inner.write(loaded), (text : String) -> String { name <> text })
		}, waits = #True())
	}
	 & (#None()) {
		@if(first.name == "__typename", each((_ : Json) -> Json { owner }), @if(
			owner == "__Type",
			each((type : Json) -> Json { type_member(plan.server.types, schemas.to_text(type), found.member) }),
			each(member_in(found.member)),
		))
	 }
}

member_in = (member : String) -> { (Json) -> Json } {
	position = strings.parse_int(member)
	(value : Json) {
		(value, position)
		|> ((items : Array[Json], #Some(index))) { arrays.at(items, index) }
		 & (_) { json.get(value, member) |> options.default_value(#Null()) }
	}
}

// ---- Asking ----

// What 'accept' makes of the arguments of a field, which says what is wrong with them.
accepted = [A, N](
	plan   : #Plan[(..N)],
	about  : #About,
	wanted : Array[types.#Argument],
	field  : #Field,
	accept : (Json) <- (#Fail[schemas.#Invalid]) -> A,
) -> A {
	given = given_to(plan, wanted, field.arguments, "'" <> field.name <> "'")
	is_record = options.is_some(schemas.members(about.input))
	input = @if(is_record, given, maps.get(given, "value") |> options.default_value(#Null()))
	catch(() { accept(input) })
	|> (#Ok(work)) { work }
	 & (#Error(schemas.#Invalid(issues))) {
		found = arrays.map(issues, (issue : schemas.#Issue) -> schemas.#Issue {
			schemas.#Issue(path = public_path(plan.server.types, wanted, is_record, issue.path), message = issue.message)
		})
		raise(#Refused(status = 422, errors = arrays.of(json.object(
			message   = schemas.report(found),
			locations = locations(plan.source, arrays.of(field.at)),
			extensions = json.object(code = "Invalid", issues = arrays.map(found, (issue : schemas.#Issue) -> Json {
				json.object(path = issue.path, message = issue.message)
			})),
		))))
	 }
}

// One field of the answer: its name, and what finds its text, and what went wrong with it.
Part = [N](key = String, ask = () <- (..N, #Fail[#Refused]) -> (String, Array[Json]))

answered = [N](plan : #Plan[(..N)], operation : #Operation) -> { ((#Answer) -> ()) <- (..N) -> () } {
	owner = root_of(operation.kind)
	parts = arrays.map(selected(plan, owner, operation.selections), ((key : String, fields : Array[#Field])) -> Part[(..N)] {
		root_part(plan, owner, key, fields)
	})
	ask = (part : Part[(..N)]) -> (String, Array[Json]) { part.ask() }
	(emit : (#Answer) -> ()) {
		catch(() {
			// One change after the other, but questions at the same time.
			found = @if(
				operation.kind == "mutation" || arrays.length(parts) < 2,
				arrays.map(parts, ask),
				tasks.map(parts, ask, most_at_once),
			)
			members = arrays.map(arrays.zip(parts, found), ((part : Part[(..N)], (text : String, _ : Array[Json]))) -> String {
				"\"" <> part.key <> "\":" <> text
			})
			answer_of("{" <> strings.join(members, ",") <> "}", arrays.flat_map(found, ((_ : String, errors : Array[Json])) -> Array[Json] { errors }))
		})
		|> (#Ok(answer)) { answer } & (#Error(refused)) { no_answer(refused) }
		|> emit
	}
}

no_answer = (refused : #Refused) -> #Answer { #Answer(text = refusal_text(refused), status = refused.status) }

answer_of = (text : String, errors : Array[Json]) -> #Answer {
	@if(
		arrays.is_empty(errors),
		#Answer(text = "{\"data\":" <> text <> "}", status = 200),
		#Answer(text = "{\"errors\":" <> json.stringify(errors) <> ",\"data\":" <> text <> "}", status = 294),
	)
}

root_part = [N](plan : #Plan[(..N)], owner : String, key : String, fields : Array[#Field]) -> Part[(..N)] {
	first = arrays.at(fields, 0)
	found = options.or_panic(field_in(plan.server.types, owner, first.name))
	one = writer(plan, found.type, inside(fields)).write
	constant = (value : Json) -> Part[(..N)] {
		(key = key, ask = () -> (String, Array[Json]) { (arrays.at(one(arrays.of(value)), 0), arrays.of()) })
	}
	(first.name, maps.get(plan.server.procedures, found.member))
	|> (("__typename", _)) { constant(owner) }
	 & (("__schema", _)) { constant(schema_data(plan.server.types)) }
	 & (("__type", _)) {
		given = given_to(plan, found.arguments, first.arguments, "'__type'")
		constant(type_data(plan.server.types, schemas.to_text(options.or_panic(maps.get(given, "name")))))
	 }
	 & ((_, #None())) { constant(#Null()) }
	 & ((_, #Some(handler))) {
		work = accepted(plan, handler.about, found.arguments, first, handler.accept)
		(key = key, ask = () -> (String, Array[Json]) {
			states.cell(#Null(), (read : () -> Json, write : (Json) -> (), _ : ((Json) -> Json) -> Json) -> (String, Array[Json]) {
				catch(() { work(write) })
				|> (#Ok(_)) { (arrays.at(one(arrays.of(read())), 0), arrays.of()) }
				 & (#Error(failed : #Failed)) { ("null", arrays.of(failure(plan, handler.about, first, failed))) }
			})
		})
	 }
}

// Each item of a subscription is an answer.
subscribed = [N](plan : #Plan[(..N)], operation : #Operation) -> { ((#Answer) -> ()) <- (..N) -> () } {
	owner = root_of(operation.kind)
	(key, fields) = arrays.at(selected(plan, owner, operation.selections), 0)
	first = arrays.at(fields, 0)
	found = options.or_panic(field_in(plan.server.types, owner, first.name))
	handler = options.or_panic(maps.get(plan.server.procedures, found.member))
	one = writer(plan, found.type, inside(fields)).write
	work = accepted(plan, handler.about, found.arguments, first, handler.accept)
	(emit : (#Answer) -> ()) {
		catch(() {
			work(bound((item : Json) { emit(answer_of("{\"" <> key <> "\":" <> arrays.at(one(arrays.of(item)), 0) <> "}", arrays.of())) }))
		})
		|> (#Ok(_)) { () }
		 & (#Error(failed : #Failed)) {
			refused = #Refused(status = 422, errors = arrays.of(failure(plan, handler.about, first, failed)))
			emit(no_answer(refused))
		 }
		 & (#Error(refused : #Refused)) { emit(no_answer(refused)) }
	}
}

// An error of a procedure. 'code' is the name of its case, and 'error' is as the schema writes it, as with every other
// protocol.
failure = [N](plan : #Plan[(..N)], about : #About, field : #Field, failed : #Failed) -> Json {
	code = case_of(failed.error)
	json.object(
		message   = failed.message,
		locations = locations(plan.source, arrays.of(field.at)),
		path      = arrays.of(field.key),
		extensions = json.object(
			code = @if(
				code != "",
				code,
				arrays.find(about.errors, ((status : Int, _ : schemas.Shape)) -> Bool { status == failed.status })
				|> (#Some((_, shape))) { schemas.shape_name(shape) }
				 & (#None()) { "" },
			),
			status = failed.status,
			error  = failed.error,
		),
	)
}
