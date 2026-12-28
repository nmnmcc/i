// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// How a document is answered. All values at one place of the answer are written together, so that a link is asked once
// for everything that the place needs, however many values there are: the authors of a hundred books are one question.
//
// A document becomes functions first, which reads everything that it gives. Whatever is wrong with that is said before
// anything is done.
//
// Not for other packages: import 'std/rpc/graphql'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(#Set) = std/collections/sets,
	std/concurrency/states,
	std/concurrency/tasks,
	(bound, if, not, show) = std/core,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc,
	(#Field, #Inline, #List, #Name, #Required, #Spread) = std/rpc/graphql/documents,
	std/rpc/graphql/introspection,
	std/rpc/graphql/types,
	std/rpc/graphql/validation,
	std/rpc/graphql/values,
)

(
	#Link(..),
	#Server(..),
	#Request(..),
	#Answer(..),
	#Refused(..),
	#Prepared(..),
	memory,
	refusal_text,
	prepare,
)

// A #Link is a member of a type that is loaded when a document asks for it. 'accept' reads what is given, and the
// function that it returns loads the member for all of these values, in their order.
#Link = [N](
	owner  = String,
	about  = rpc.#About,
	accept = (Json) <- (#Fail[schemas.#Invalid]) -> { (Array[Json]) <- (..N) -> Array[Json] },
)

// A #Server is what answers documents: the types, the procedures that answer their fields, the links, the limits, how
// many values a link loads at once, and the documents that are known.
#Server = [N](
	types      = types.#Types,
	procedures = #Map[String, rpc.#Handler[(..N)]],
	links      = Array[#Link[(..N)]],
	limits     = validation.#Limits,
	batch      = Int,
	known      = #Known,
)

// #Known remembers the documents that have been read and found right, by their texts, because clients ask with the same
// ones again and again.
#Known = (find = (String) -> Option[documents.#Document], keep = (String, documents.#Document) -> ())

// memory returns a store of documents whose texts have at most 'size' characters together. It begins again when there
// would be more.
memory = (size : Int) -> #Known {
	states.cell((documents = maps.empty(), used = 0), (read : () -> Kept, _ : (Kept) -> (), change : ((Kept) -> Kept) -> Kept) -> #Known {
		#Known(
			find = (source : String) -> Option[documents.#Document] { maps.get(read().documents, source) },
			keep = (source : String, document : documents.#Document) -> () {
				length = strings.length(source)
				_ = change((kept : Kept) -> Kept {
					is_full = kept.used + length > size
					remembered = @if(is_full, maps.empty(), kept.documents)
					@if(
						length > size || maps.contains_key(remembered, source),
						kept,
						(documents = maps.insert(remembered, source, document), used = length + @if(is_full, 0, kept.used)),
					)
				})
				()
			},
		)
	})
}

Kept = (documents = #Map[String, documents.#Document], used = Int)

// A #Request is what a client asks: a document, the name of the operation that it wants, if it says, and the values of
// the variables.
#Request = (query = String, operation = Option[String], variables = #Map[String, Json])

// An #Answer is the text of an answer, and the status of HTTP that says whether all of it is there, a part of it, or
// nothing.
#Answer = (text = String, status = Int)

// A #Refused says why a request is not answered, with the status of HTTP that says so.
#Refused = (status = Int, errors = Array[Json])

// A #Prepared is a request that can be answered. 'run' passes every answer to its argument: a subscription has any
// number of them, and the others have one.
#Prepared = [N](kind = documents.Kind, run = ((#Answer) -> ()) <- (..N) -> ())

// refusal_text returns the answer that says why there is none.
refusal_text = (refused : #Refused) -> String { "{\"errors\":" <> json.stringify(refused.errors) <> "}" }

// ---- Preparing ----

// prepare returns what answers a request. It raises '#Refused' for a document that is wrong, or that asks for what is
// not there.
prepare = [N](server : #Server[(..N)], request : #Request) -> #Prepared[(..N)] {
	refuse = (problems : Array[validation.#Problem], status : Int) {
		raise(#Refused(status = status, errors = arrays.map(problems, (problem : validation.#Problem) -> Json {
			maps.from_array(arrays.concat(arrays.of(
				arrays.of(("message", problem.message)),
				@if(arrays.is_empty(problem.at), arrays.of(), arrays.of(("locations", locations(request.query, problem.at)))),
				@if(problem.is_missing, arrays.of(("extensions", json.object(status = 404))), arrays.of()),
			)))
		})))
	}
	refuse_one = (message : String, indexes : Array[Int], status : Int = 422) {
		refuse(arrays.of(validation.#Problem(message = message, at = indexes, is_missing = #False())), status = status)
	}
	document = server.known.find(request.query)
		|> (#Some(document)) { document }
		 & (#None()) {
			document = catch(() { documents.parse(request.query) })
				|> (#Ok(document)) { document }
				 & (#Error(documents.#InvalidDocument(message, at))) { refuse_one(message, arrays.of(at), status = 400) }
			problems = validation.validate(server.types, document, server.limits)
			@if(arrays.is_empty(problems), server.known.keep(request.query, document), refuse(problems, status = 422))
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
			fragments = validation.fragments_by_name(document),
			variables = variables_of(server, operation, request.variables),
		)
		run = @if(operation.kind == "subscription", subscribed(plan, operation), answered(plan, operation))
		#Prepared(kind = operation.kind, run = run)
	})
	|> (#Ok(prepared)) { prepared }
	 & (#Error(values.#Misfit(message))) { refuse_one(message, arrays.of(operation.at)) }
	 & (#Error(refused : #Refused)) { raise(refused) }
}

locations = (source : String, indexes : Array[Int]) -> Json {
	arrays.map(indexes, (index : Int) -> Json {
		(line, column) = documents.place_in(source, index)
		json.object(line = line, column = column)
	})
}

chosen = (document : documents.#Document, name : Option[String]) -> Option[documents.#Operation] {
	name
	|> (#None()) { @if(arrays.length(document.operations) == 1, arrays.first(document.operations), #None()) }
	 & (_) { arrays.find(document.operations, (operation : documents.#Operation) -> Bool { operation.name == name }) }
}

// variables_of returns the data of the variables. One that is not given, and has no default, is not there.
variables_of = [N](
	server    : #Server[(..N)],
	operation : documents.#Operation,
	variables : #Map[String, Json],
) -> #Map[String, Json] {
	reader = (is_json : Bool) -> values.#Reader[()] {
		use = (_ : String, _ : documents.Type, _ : String) -> Option[Json] { #None() }
		values.#Reader(schema = server.types, use = use, is_json = is_json)
	}
	arrays.choose(operation.variables, (variable : documents.#Variable) -> Option[(String, Json)] {
		place = "$" <> variable.name
		(maps.get(variables, variable.name), variable.default)
		|> ((#Some(value), _)) { values.read(reader(is_json = #True()), variable.type, values.from_json(value), place) }
		 & ((#None(), #Some(default))) { values.read(reader(is_json = #False()), variable.type, default, place) }
		 & ((#None(), #None())) {
			@if(types.is_required(variable.type), values.misfit(place, "This variable is required."), #None())
		 }
		|> options.map((value) { (variable.name, value) })
	})
	|> maps.from_array
}

#Plan = [N](
	server    = #Server[(..N)],
	source    = String,
	fragments = #Map[String, documents.#Fragment],
	variables = #Map[String, Json],
)

// given_to returns the data that is given to a field or a directive, whose arguments are 'declared'.
given_to = [N](
	plan      : #Plan[(..N)],
	declared  : Array[types.#Argument],
	arguments : Array[documents.#Argument],
	owner     : String,
) -> #Map[String, Json] {
	use = (name : String, type : documents.Type, place : String) -> Option[Json] {
		(maps.get(plan.variables, name), type)
		|> ((#Some(json.#Null()), _ : #Required)) { values.misfit(place, "'$" <> name <> "' is null, but a value is required.") }
		 & ((value, _)) { value }
	}
	members = arrays.map(arguments, (argument : documents.#Argument) -> (String, documents.Value) { (argument.name, argument.value) })
	values.read_members(values.#Reader(schema = plan.server.types, use = use, is_json = #False()), owner, declared, members, "")
}

// ---- Selecting ----

// selected returns the fields that these selections ask of a type, by their names in the answer.
selected = [N](plan : #Plan[(..N)], owner : String, selections : Array[documents.Selection]) -> Array[(String, Array[#Field])] {
	is_included = (directives : Array[documents.#Directive]) -> Bool {
		arrays.all(directives, (directive : documents.#Directive) -> Bool {
			data = given_to(plan, validation.condition, directive.arguments, "'@" <> directive.name <> "'")
			maps.get(data, "if") == #Some(directive.name == "include")
		})
	}
	applies = (type : String) -> Bool { arrays.contains(types.objects_in(plan.server.types, type), owner) }
	// The fragments that the fields come from already.
	Seen = #Set[String]
	states.cell(sets.empty[String](), (read : () -> Seen, write : (Seen) -> (), _ : ((Seen) -> Seen) -> Seen) {
		fields = (selections : Array[documents.Selection]) -> Array[#Field] {
			arrays.flat_map(
				selections,
				  (field : #Field) -> Array[#Field] { @if(is_included(field.directives), arrays.of(field), arrays.of()) }
				& (inline : #Inline) -> Array[#Field] {
					type = options.default_value(inline.on, owner)
					@if(is_included(inline.directives) && applies(type), fields(inline.selections), arrays.of())
				}
				& (spread : #Spread) -> Array[#Field] {
					@if(is_included(spread.directives) && not(sets.contains(read(), spread.name)), {
						write(sets.add(read(), spread.name))
						fragment = options.or_panic(maps.get(plan.fragments, spread.name))
						@if(applies(fragment.on), fields(fragment.selections), arrays.of())
					}, arrays.of())
				},
			)
		}
		arrays.group_by(fields(selections), (field : #Field) -> String { field.key })
	})
}

inside = (fields : Array[#Field]) -> Array[documents.Selection] {
	arrays.flat_map(fields, (field : #Field) -> Array[documents.Selection] { field.selections })
}

// ---- Writing ----

// A #Writer writes all values at one place. 'waits' says whether this asks a link, and so can take a while.
#Writer = [N](write = Write[(..N)], waits = Bool)

Write = [N](Array[Json]) <- (..N, #Fail[#Refused]) -> Array[String]

// most_at_once is how many links are asked at the same time for one place of the answer.
most_at_once = 16

// several returns what 'ask' gives for each part. It asks them at the same time if more than one of them can take a
// while.
several = [A, B, N](parts : Array[A], waits : (A) -> Bool, ask : (A) <- (..N) -> B) -> Array[B] {
	@if(arrays.count(parts, waits) > 1, tasks.map(parts, ask, concurrency = most_at_once), arrays.map(parts, ask))
}

writer = [N](plan : #Plan[(..N)], type : documents.Type, selections : Array[documents.Selection]) -> #Writer[(..N)] {
	type
	|> (#Required(inner)) { writer(plan, inner, selections) }
	 & (#List(element)) {
		inner = writer(plan, element, selections)
		present(#Writer(write = (items : Array[Json]) -> Array[String] { write_lists(items, inner.write) }, waits = inner.waits))
	 }
	 & (#Name(name)) {
		types.form_of(plan.server.types, name)
		|> (#Some(types.#Union(cases))) {
			groups = arrays.map(cases, ((case : String, type : String)) -> Group[(..N)] {
				(is_in = (value : Json) -> Bool { case_of(value) == case }, writer = object_writer(plan, type, selections))
			})
			present(#Writer(
				write = (items : Array[Json]) -> Array[String] { write_groups(items, groups) },
				waits = arrays.exists(groups, (group : Group[(..N)]) -> Bool { group.writer.waits }),
			))
		}
		 & (#Some(_ : types.#Object)) { present(object_writer(plan, name, selections)) }
		 & (#Some(_ : types.#Scalar | types.#Enum | types.#Input)) { text_writer() }
		 & (#None()) { text_writer() }
	 }
}

// text_writer returns the writer of values that are written as their JSON.
text_writer = [N]() -> #Writer[(..N)] {
	write = (items : Array[Json]) -> Array[String] { arrays.map(items, (item) { json.stringify(item) }) }
	#Writer(write = write, waits = #False())
}

// Group is values that have a writer of their own.
Group = [N](is_in = (Json) -> Bool, writer = #Writer[(..N)])

// case_of returns the name of the case that a value is written as, or "" for a value that is not a case.
case_of : (Json) -> String =
	  (name : String) { name }
	& (value) { json.get(value, "$type") |> (#Some(name : String)) { name } & (_) { "" } }

// present returns the writer for values of which some are null.
present = [N](inner : #Writer[(..N)]) -> #Writer[(..N)] {
	is_null = (value : Json) -> Bool { value == json.#Null() }
	nulls = #Writer(write = (items : Array[Json]) -> Array[String] { arrays.map(items, (_) { "null" }) }, waits = #False())
	groups = arrays.of[Group[(..N)]](
		(is_in = (value : Json) -> Bool { not(is_null(value)) }, writer = inner),
		(is_in = is_null, writer = nulls),
	)
	#Writer(
		write = (items : Array[Json]) -> Array[String] {
			@if(arrays.exists(items, is_null), write_groups(items, groups), inner.write(items))
		},
		waits = inner.waits,
	)
}

// write_groups writes the values of each group together, and returns the texts in the order of the values.
write_groups = [N](items : Array[Json], groups : Array[Group[(..N)]]) -> Array[String] {
	numbered = arrays.indexed(items)
	several(groups, (group : Group[(..N)]) -> Bool { group.writer.waits }, (group : Group[(..N)]) -> Array[(Int, String)] {
		(positions, members) = arrays.unzip(arrays.filter(numbered, ((_, value)) { group.is_in(value) }))
		@if(arrays.is_empty(members), arrays.of(), arrays.zip(positions, group.writer.write(members)))
	})
	|> arrays.concat
	|> arrays.sort_by(((position, _)) { position })
	|> arrays.map(((_, text)) { text })
}

// write_lists writes the elements of all lists together, and returns the text of each list.
write_lists = [N](items : Array[Json], write : Write[(..N)]) -> Array[String] {
	lists = arrays.map(items, (item : Json) -> Array[Json] { item |> (elements : Array[Json]) { elements } & (_) { arrays.of() } })
	texts = write(arrays.concat(lists))
	states.cell(0, (read : () -> Int, move : (Int) -> (), _ : ((Int) -> Int) -> Int) -> Array[String] {
		arrays.map(lists, (list : Array[Json]) -> String {
			start = read()
			move(start + arrays.length(list))
			"[" <> strings.join(arrays.slice(texts, start, arrays.length(list)), ",") <> "]"
		})
	})
}

object_writer = [N](plan : #Plan[(..N)], owner : String, selections : Array[documents.Selection]) -> #Writer[(..N)] {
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

// column_writer returns the writer of one field of each value, with its name.
column_writer = [N](plan : #Plan[(..N)], owner : String, fields : Array[#Field], name : String) -> #Writer[(..N)] {
	first = arrays.at(fields, 0)
	declared = options.or_panic(types.field_in(plan.server.types, owner, first.name))
	inner = writer(plan, declared.type, inside(fields))
	each = (member : (Json) -> Json) -> #Writer[(..N)] {
		#Writer(write = (rows : Array[Json]) -> Array[String] {
			arrays.map(inner.write(arrays.map(rows, member)), (text : String) -> String { name <> text })
		}, waits = inner.waits)
	}
	is_wanted = (link : #Link[(..N)]) -> Bool { link.owner == owner && link.about.name == declared.member }
	arrays.find(plan.server.links, is_wanted)
	|> (#Some(link)) {
		load = accepted(plan, link.about, declared.arguments, first, link.accept)
		#Writer(write = (rows : Array[Json]) -> Array[String] {
			// Lists of lists grow with every level, so the size of the document does not limit them.
			@if(arrays.length(rows) > plan.server.batch, raise(#Refused(status = 422, errors = arrays.of(json.object(
				message   = "'" <> first.name <> "' is asked for more than " <> show(plan.server.batch) <> " times. Ask for shorter lists.",
				locations = locations(plan.source, arrays.of(first.at)),
			)))), ())
			loaded = load(rows)
			@if(arrays.length(loaded) == arrays.length(rows), (), {
				counts = show(arrays.length(loaded)) <> " answers for " <> show(arrays.length(rows)) <> " values."
				panic("graphql.link: the link '" <> link.about.name <> "' of '" <> owner <> "' has " <> counts)
			})
			arrays.map(inner.write(loaded), (text : String) -> String { name <> text })
		}, waits = #True())
	}
	 & (#None()) {
		@if(first.name == "__typename", each((_ : Json) -> Json { owner }), @if(
			owner == "__Type",
			each((type : Json) -> Json { introspection.type_member(plan.server.types, schemas.to_text(type), declared.member) }),
			each(member_in(declared.member)),
		))
	 }
}

member_in = (member : String) -> { (Json) -> Json } {
	position = strings.parse_int(member)
	(value : Json) {
		(value, position)
		|> ((items : Array[Json], #Some(index))) { arrays.at(items, index) }
		 & (_) { json.get(value, member) |> options.default_value(json.#Null()) }
	}
}

// ---- Asking ----

// accepted returns what 'accept' makes of the arguments of a field. It refuses the request where they are wrong.
accepted = [A, N](
	plan     : #Plan[(..N)],
	about    : rpc.#About,
	declared : Array[types.#Argument],
	field    : #Field,
	accept   : (Json) <- (#Fail[schemas.#Invalid]) -> A,
) -> A {
	data = given_to(plan, declared, field.arguments, "'" <> field.name <> "'")
	is_record = options.is_some(schemas.members(about.input))
	input = @if(is_record, data, maps.get(data, "value") |> options.default_value(json.#Null()))
	catch(() { accept(input) })
	|> (#Ok(work)) { work }
	 & (#Error(schemas.#Invalid(issues))) {
		public_issues = arrays.map(issues, (issue : schemas.#Issue) -> schemas.#Issue {
			path = values.public_path(plan.server.types, declared, is_record, issue.path)
			schemas.#Issue(path = path, message = issue.message)
		})
		raise(#Refused(status = 422, errors = arrays.of(json.object(
			message   = schemas.report(public_issues),
			locations = locations(plan.source, arrays.of(field.at)),
			extensions = json.object(code = "Invalid", issues = arrays.map(public_issues, (issue : schemas.#Issue) -> Json {
				json.object(path = issue.path, message = issue.message)
			})),
		))))
	 }
}

// Part is one field of the answer: its name, and what finds its text, and what went wrong with it.
Part = [N](key = String, ask = () <- (..N, #Fail[#Refused]) -> (String, Array[Json]))

// answered returns what answers a query or a mutation: the fields of a query are asked at the same time, those of a
// mutation one after the other.
answered = [N](plan : #Plan[(..N)], operation : documents.#Operation) -> { ((#Answer) -> ()) <- (..N) -> () } {
	owner = types.root_of(operation.kind)
	parts = arrays.map(selected(plan, owner, operation.selections), ((key : String, fields : Array[#Field])) -> Part[(..N)] {
		root_part(plan, owner, key, fields)
	})
	ask = (part : Part[(..N)]) -> (String, Array[Json]) { part.ask() }
	(emit : (#Answer) -> ()) {
		catch(() {
			// One change after the other, but questions at the same time.
			answers = @if(
				operation.kind == "mutation" || arrays.length(parts) < 2,
				arrays.map(parts, ask),
				tasks.map(parts, ask, concurrency = most_at_once),
			)
			members = arrays.map(arrays.zip(parts, answers), ((part : Part[(..N)], (text : String, _ : Array[Json]))) -> String {
				"\"" <> part.key <> "\":" <> text
			})
			errors = arrays.flat_map(answers, ((_, errors)) { errors })
			answer_of("{" <> strings.join(members, ",") <> "}", errors)
		})
		|> results.default_with(no_answer)
		|> emit
	}
}

// no_answer returns the answer of a request that is refused.
no_answer = (refused : #Refused) -> #Answer { #Answer(text = refusal_text(refused), status = refused.status) }

// answer_of returns the answer with the data 'text' and these errors. Its status is 294 where some of the data is
// missing.
answer_of = (text : String, errors : Array[Json]) -> #Answer {
	@if(
		arrays.is_empty(errors),
		#Answer(text = "{\"data\":" <> text <> "}", status = 200),
		#Answer(text = "{\"errors\":" <> json.stringify(errors) <> ",\"data\":" <> text <> "}", status = 294),
	)
}

root_part = [N](plan : #Plan[(..N)], owner : String, key : String, fields : Array[#Field]) -> Part[(..N)] {
	first = arrays.at(fields, 0)
	declared = options.or_panic(types.field_in(plan.server.types, owner, first.name))
	write = writer(plan, declared.type, inside(fields)).write
	constant = (value : Json) -> Part[(..N)] {
		(key = key, ask = () -> (String, Array[Json]) { (arrays.at(write(arrays.of(value)), 0), arrays.of()) })
	}
	(first.name, maps.get(plan.server.procedures, declared.member))
	|> (("__typename", _)) { constant(owner) }
	 & (("__schema", _)) { constant(introspection.schema_data(plan.server.types)) }
	 & (("__type", _)) {
		data = given_to(plan, declared.arguments, first.arguments, "'__type'")
		constant(introspection.type_data(plan.server.types, schemas.to_text(options.or_panic(maps.get(data, "name")))))
	 }
	 & ((_, #None())) { constant(json.#Null()) }
	 & ((_, #Some(handler))) {
		work = accepted(plan, handler.about, declared.arguments, first, handler.accept)
		(key = key, ask = () -> (String, Array[Json]) {
			states.cell(json.#Null(), (read : () -> Json, write_json : (Json) -> (), _ : ((Json) -> Json) -> Json) -> (String, Array[Json]) {
				catch(() { work(write_json) })
				|> (#Ok(_)) { (arrays.at(write(arrays.of(read())), 0), arrays.of()) }
				 & (#Error(failed : rpc.#Failed)) { ("null", arrays.of(failure(plan, handler.about, first, failed))) }
			})
		})
	 }
}

// subscribed returns what answers a subscription, with an answer for each item.
subscribed = [N](plan : #Plan[(..N)], operation : documents.#Operation) -> { ((#Answer) -> ()) <- (..N) -> () } {
	owner = types.root_of(operation.kind)
	(key, fields) = arrays.at(selected(plan, owner, operation.selections), 0)
	first = arrays.at(fields, 0)
	declared = options.or_panic(types.field_in(plan.server.types, owner, first.name))
	handler = options.or_panic(maps.get(plan.server.procedures, declared.member))
	write = writer(plan, declared.type, inside(fields)).write
	work = accepted(plan, handler.about, declared.arguments, first, handler.accept)
	(emit : (#Answer) -> ()) {
		catch(() {
			work(bound((item : Json) { emit(answer_of("{\"" <> key <> "\":" <> arrays.at(write(arrays.of(item)), 0) <> "}", arrays.of())) }))
		})
		|> (#Ok(_)) { () }
		 & (#Error(failed : rpc.#Failed)) {
			refused = #Refused(status = 422, errors = arrays.of(failure(plan, handler.about, first, failed)))
			emit(no_answer(refused))
		 }
		 & (#Error(refused : #Refused)) { emit(no_answer(refused)) }
	}
}

// failure returns an error of a procedure as GraphQL writes it. 'code' is the name of its case, and 'error' is as the
// schema writes it, as with every other protocol.
failure = [N](plan : #Plan[(..N)], about : rpc.#About, field : #Field, failed : rpc.#Failed) -> Json {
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
				|> options.flat_map(((_, shape)) { schemas.shape_name(shape) })
				|> options.default_value(""),
			),
			status = failed.status,
			error  = failed.error,
		),
	)
}
