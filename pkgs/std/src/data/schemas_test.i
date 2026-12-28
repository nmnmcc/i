// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/schemas,
	std/data/strings,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/system/time,
	std/testing,
)

(
	simple_values_are_read_and_written,
	integers_are_numbers_without_a_fraction,
	members_are_read_and_written,
	everything_that_is_wrong_is_reported,
	an_absent_member_has_a_default,
	sets_are_objects_and_arrays,
	a_nominal_type_with_one_position_is_what_it_holds,
	constraints_are_checked,
	a_dictionary_has_any_names,
	values_are_transformed,
	cases_are_told_apart,
	generic_data_has_a_schema,
	data_can_contain_data_of_its_own_kind,
	a_schema_follows_from_a_type,
	a_schema_of_a_type_reads_and_writes,
	a_part_of_a_type_has_a_schema,
	recursive_types_have_a_schema,
	what_cannot_be_decoded_is_raised,
	a_schema_describes_its_shape,
	named_data_is_defined_once,
	cases_are_described,
	text_becomes_json_by_the_shape,
	a_value_of_another_kind_is_named,
	a_choice_can_be_of_any_simple_kind,
	a_sequence_describes_its_size,
	two_kinds_of_data_can_have_one_name,
	text_becomes_a_tuple,
	members_have_other_names_in_json,
	a_schema_has_any_keyword,
	time_is_written_as_in_iso_8601,
)

#User = (name = String, born = Int, tags = Array[String], nickname = Option[String], role = "admin" | "member")

user = @schemas.of(#User(
	name     = schemas.string |> schemas.min_length(1) |> schemas.describe("How to address them"),
	born     = schemas.int |> schemas.minimum(1800) |> schemas.maximum(2100),
	tags     = schemas.array(schemas.string) |> schemas.max_items(3),
	nickname = schemas.optional(schemas.string),
	role     = schemas.default(schemas.one_of("admin", "member"), "member"),
))

#Circle = (radius = Float)
#Rectangle = (width = Float, height = Float)
#Nowhere = ()

shape = @schemas.of(
	#Circle(radius = schemas.float),
	#Rectangle(width = schemas.float, height = schemas.float),
	#Nowhere(),
)

#Page = [A](items = Array[A], next = Option[String])

page = [A](item : schemas.#Schema[A]) {
	@schemas.of(#Page(items = schemas.array(item), next = schemas.optional(schemas.string)))
}

#Loaded = [A](value = A)
#Missing = (message = String)

outcome = [A](item : schemas.#Schema[A]) {
	@schemas.of(#Loaded(value = item), #Missing(message = schemas.string))
}

#Tree = (value = Int, children = Array[#Tree])

tree = () -> schemas.#Schema[#Tree] {
	@schemas.of(#Tree(value = schemas.int, children = schemas.array(schemas.lazy(tree))))
}

#Meter = (Float)

point = @schemas.of((x = schemas.int, y = schemas.int))

// The JSON that a schema writes for what it has read, or what is wrong. Both have ' where JSON has ".
through = [A](codec : schemas.#Schema[A], text : String) -> String {
	schemas.validate(codec, json.parse(strings.replace(text, "'", "\"")))
	|> (#Ok(value)) { strings.replace(schemas.stringify(codec, value), "\"", "'") }
	 & (#Error(issues)) { strings.replace(schemas.report(issues), "\"", "'") }
}

simple_values_are_read_and_written = () {
	testing.equal(through(schemas.string, "'a'"), "'a'")
	testing.equal(through(schemas.bool, "true"), "true")
	testing.equal(through(schemas.float, "2"), "2.0")
	testing.equal(through(schemas.anything, "{'a': [null]}"), "{'a':[null]}")
	testing.equal(through(schemas.bytes, "'aGk='"), "'aGk='")
	testing.equal(schemas.parse(schemas.bytes, "\"aGk=\""), encoding.to_utf8("hi"))
	testing.equal(through(schemas.bytes, "'!'"), "$: Expected bytes in Base64.")
	testing.equal(through(schemas.string, "null"), "$: Expected a string, but found null.")
	testing.equal(through(schemas.nothing, "{}"), "{}")
}

integers_are_numbers_without_a_fraction = () {
	testing.equal(through(schemas.int, "-9223372036854775808"), "-9223372036854775808")
	testing.equal(through(schemas.int, "2.0"), "2")
	testing.equal(through(schemas.int, "1.5"), "$: Expected an integer, but found '1.5'.")
	testing.equal(through(schemas.int, "1e30"), "$: Expected an integer, but found '1.0e30'.")
	testing.equal(through(schemas.int, "9223372036854775808"), "$: Expected an integer, but found '9.223372036854776e18'.")
}

members_are_read_and_written = () {
	text = "{\"name\": \"Ada\", \"born\": 1815, \"tags\": [\"math\"], \"extra\": 1}"
	ada = schemas.parse(user, text)
	testing.equal(ada, #User(name = "Ada", born = 1815, tags = arrays.of("math"), nickname = #None(), role = "member"))
	testing.equal(
		schemas.encode(user, ada),
		json.object(name = "Ada", born = 1815, tags = arrays.of("math"), role = "member"),
	)
}

everything_that_is_wrong_is_reported = () {
	testing.equal(
		strings.lines(through(user, "{'name': '', 'born': 'x', 'tags': [1, 'a', 2], 'role': 'root'}")),
		arrays.of(
			"$.name: Expected at least 1 character.",
			"$.born: Expected an integer, but found a string.",
			"$.tags[0]: Expected a string, but found an integer.",
			"$.tags[2]: Expected a string, but found an integer.",
			"$.role: Expected one of 'admin', 'member'.",
		),
	)
	testing.equal(
		strings.lines(through(user, "{'born': 3000, 'tags': ['a', 'b', 'c', 'd'], 'nickname': null}")),
		arrays.of(
			"$.name: This member is required.",
			"$.born: Expected at most 2100.",
			"$.tags: Expected at most 3 elements.",
		),
	)
	testing.equal(through(user, "[]"), "$: Expected an object, but found an array.")
}

an_absent_member_has_a_default = () {
	codec = @schemas.of((size = schemas.default(schemas.int, 10), note = schemas.optional(schemas.string)))
	testing.equal(through(codec, "{}"), "{'size':10}")
	testing.equal(through(codec, "{'size': null, 'note': null}"), "{'size':10}")
	testing.equal(through(codec, "{'size': 1, 'note': 'x'}"), "{'note':'x','size':1}")
	// An absent element of an array has a place.
	testing.equal(through(schemas.array(schemas.optional(schemas.int)), "[1, null]"), "[1,null]")
}

sets_are_objects_and_arrays = () {
	testing.equal(schemas.parse(point, "{\"y\": 2, \"x\": 1.0}"), (x = 1, y = 2))
	pair = @schemas.of((schemas.int, schemas.string))
	testing.equal(schemas.parse(pair, "[1, \"one\"]"), (1, "one"))
	testing.equal(through(pair, "[1, 'one']"), "[1,'one']")
	testing.equal(through(pair, "[1]"), "$: Expected 2 elements, but found 1.")
	testing.equal(
		through(pair, "['one', 1]"),
		"$[0]: Expected an integer, but found a string.\n$[1]: Expected a string, but found an integer.",
	)
}

a_nominal_type_with_one_position_is_what_it_holds = () {
	meter = @schemas.of(#Meter(schemas.float))
	testing.equal(schemas.parse(meter, "3"), #Meter(3.0))
	testing.equal(through(meter, "3"), "3.0")
}

constraints_are_checked = () {
	id = schemas.string |> schemas.pattern("^[a-z]+-[0-9]+$")
	testing.equal(through(id, "'user-12'"), "'user-12'")
	testing.equal(through(id, "'12'"), "$: Expected a string that matches ^[a-z]+-[0-9]+$.")
	testing.equal(
		schemas.validate(id, "user-12\n"),
		#Error(arrays.of(schemas.#Issue(path = "$", message = "Expected a string that matches ^[a-z]+-[0-9]+$."))),
	)
	// A pair of surrogates is one character.
	testing.equal(through(schemas.string |> schemas.max_length(1), "'😀'"), "'😀'")
	testing.equal(through(schemas.string |> schemas.max_length(1), "'ab'"), "$: Expected at most 1 character.")
	testing.equal(through(schemas.array(schemas.int) |> schemas.min_items(2), "[1]"), "$: Expected at least 2 elements.")
	even = schemas.check(schemas.int, "Expected an even number.", (n) { n % 2 == 0 })
	testing.equal((through(even, "4"), through(even, "5")), ("4", "$: Expected an even number."))
}

a_dictionary_has_any_names = () {
	scores = schemas.dictionary(schemas.int)
	testing.equal(schemas.parse(scores, "{\"b\": 2, \"a\": 1}"), maps.from_array(arrays.of(("a", 1), ("b", 2))))
	testing.equal(
		through(scores, "{'ada': 1, 'grace hopper': '2'}"),
		"$['grace hopper']: Expected an integer, but found a string.",
	)
}

values_are_transformed = () {
	doubled = schemas.transform(schemas.int, (n) { n * 2 }, (n) { n / 2 })
	testing.equal(schemas.parse(doubled, "4"), 8)
	testing.equal(through(doubled, "4"), "4")
	positive = schemas.transform_or_fail(
		schemas.int,
		(n) { @if(n > 0, #Ok(n), #Error("Expected a positive number.")) },
		(n : Int) { n },
	)
	testing.equal((through(positive, "4"), through(positive, "-4")), ("4", "$: Expected a positive number."))
}

cases_are_told_apart = () {
	testing.equal(
		through(schemas.array(shape), "[{'$type': 'Circle', 'radius': 1}, 'Nowhere', {'$type': 'Nowhere'}]"),
		"[{'$type':'Circle','radius':1.0},'Nowhere','Nowhere']",
	)
	testing.equal(
		schemas.parse(shape, "{\"$type\": \"Rectangle\", \"width\": 2, \"height\": 3}"),
		#Rectangle(width = 2.0, height = 3.0),
	)
	testing.equal(through(shape, "{'$type': 'Oval'}"), "$: Expected one of Circle, Rectangle, Nowhere, but found 'Oval'.")
	testing.equal(through(shape, "{'radius': 1}"), "$: Expected a member '$type' that is one of Circle, Rectangle, Nowhere.")
	testing.equal(through(shape, "1"), "$: Expected a string or an object, but found an integer.")
}

generic_data_has_a_schema = () {
	testing.equal(schemas.parse(page(schemas.int), "{\"items\": [1, 2]}"), #Page(items = arrays.of(1, 2), next = #None()))
	testing.equal(through(page(point), "{'items': [{'x': 1, 'y': 2}], 'next': '2'}"), "{'items':[{'x':1,'y':2}],'next':'2'}")
	text = "[{'$type': 'Loaded', 'value': 3}, {'$type': 'Missing', 'message': 'gone'}]"
	testing.equal(through(schemas.array(outcome(schemas.int)), text), strings.replace(strings.replace(text, ": ", ":"), ", ", ","))
}

data_can_contain_data_of_its_own_kind = () {
	leaf = #Tree(value = 2, children = arrays.of())
	testing.equal(
		schemas.parse(tree(), "{\"value\": 1, \"children\": [{\"value\": 2, \"children\": []}]}"),
		#Tree(value = 1, children = arrays.of(leaf)),
	)
	testing.equal(
		through(tree(), "{'value': 1, 'children': [{'value': true, 'children': []}]}"),
		"$.children[0].value: Expected an integer, but found a boolean.",
	)
}

Figure = #Circle | #Rectangle | #Nowhere

a_schema_follows_from_a_type = () {
	same = [A](written : schemas.#Schema[A], follows : schemas.#Schema[A]) {
		testing.equal(schemas.json_schema(follows), schemas.json_schema(written))
	}
	same(shape, @schemas.of[Figure]())
	same(point, @schemas.of[(x = Int, y = Int)]())
	same(page(schemas.int), @schemas.of[#Page[Int]]())
	same(outcome(schemas.bool), @schemas.of[#Loaded[Bool] | #Missing]())
	same(schemas.dictionary(schemas.anything), @schemas.of[#Map[String, Json]]())
	same(@schemas.of(#Meter(schemas.float)), @schemas.of[#Meter]())
	same(schemas.one_of("a", 1), @schemas.of["a" | 1]())
	same(user, @schemas.of[#User](
		name = schemas.string |> schemas.min_length(1) |> schemas.describe("How to address them"),
		born = schemas.int |> schemas.minimum(1800) |> schemas.maximum(2100),
		tags = schemas.array(schemas.string) |> schemas.max_items(3),
		role = schemas.default(schemas.one_of("admin", "member"), "member"),
	))
}

// The keys of a set type can have every kind of type.
Everything = (
	text   = String,
	size   = "small" | "large",
	flag   = Bool,
	ratio  = Float,
	raw    = Bytes,
	limit  = Option[Int],
	pair   = (Int, String),
	counts = #Map[String, Int],
	other  = Json,
	figure = Figure,
	meters = Array[#Meter],
	empty  = (),
)

a_schema_of_a_type_reads_and_writes = () {
	testing.property(@schemas.of[Everything](), (value) {
		codec = @schemas.of[Everything]()
		testing.equal(schemas.parse(codec, schemas.stringify(codec, value)), value)
	})
}

a_part_of_a_type_has_a_schema = () {
	ratio = @schemas.of[(part = Int, whole = Int - 0)]()
	testing.equal(schemas.parse(ratio, "{\"part\": 1, \"whole\": 2}"), (part = 1, whole = 2))
	testing.equal(through(ratio, "{'part': 1, 'whole': 0}"), "$.whole: Expected a value of the type Int - 0.")
}

Rose = [A](value = A, children = Array[Rose[A]])
#Even = (next = Option[#Odd])
#Odd = (next = Option[#Even])

recursive_types_have_a_schema = () {
	text = "{'children':[{'children':[],'value':2}],'value':1}"
	testing.equal(through(@schemas.of[#Tree](), text), text)
	testing.equal(through(@schemas.of[Rose[Int]](), text), text)
	testing.equal(schemas.json_schema(@schemas.of[#Tree]()), schemas.json_schema(tree()))
	testing.equal(
		schemas.parse(@schemas.of[#Even](), "{\"next\": {\"next\": {}}}"),
		#Even(next = #Some(#Odd(next = #Some(#Even(next = #None()))))),
	)
}

what_cannot_be_decoded_is_raised = () {
	testing.equal(
		testing.raises(() { schemas.decode(point, json.object()) }),
		schemas.#Invalid(issues = arrays.of(
			schemas.#Issue(path = "$.x", message = "This member is required."),
			schemas.#Issue(path = "$.y", message = "This member is required."),
		)),
	)
	testing.raises(() { schemas.parse(schemas.string, "{") })
	|> (json.#InvalidJson(line = line, ..)) { testing.equal(line, 1) }
	 & (other : schemas.#Invalid) { testing.fail("Expected 'json.#InvalidJson', but got " <> show(other) <> ".") }
}

type_schema = (name : String) -> json.Json { json.object(type = name) }

a_schema_describes_its_shape = () {
	testing.equal(schemas.json_schema(schemas.array(schemas.int)), json.object(type = "array", items = type_schema("integer")))
	testing.equal(
		schemas.json_schema(schemas.dictionary(schemas.int)),
		json.object(("type", "object"), ("additionalProperties", type_schema("integer"))),
	)
	testing.equal(
		schemas.json_schema(schemas.optional(schemas.string)),
		json.object(("anyOf", arrays.of(type_schema("string"), type_schema("null")))),
	)
	testing.equal(
		schemas.json_schema(@schemas.of((schemas.int, schemas.string))),
		json.object(
			("type", "array"),
			("prefixItems", arrays.of(type_schema("integer"), type_schema("string"))),
			("items", #False()),
			("minItems", 2),
		),
	)
	noted = schemas.string
		|> schemas.describe("A name")
		|> schemas.format("name")
		|> schemas.pattern("^[a-z]+$")
		|> schemas.min_length(1)
		|> schemas.max_length(9)
	testing.equal(
		schemas.json_schema(noted),
		json.object(
			("type", "string"),
			("description", "A name"),
			("format", "name"),
			("pattern", "^[a-z]+$"),
			("minLength", 1),
			("maxLength", 9),
		),
	)
}

named_data_is_defined_once = () {
	reference = json.object(("$ref", "#/$defs/Tree"))
	testing.equal(
		schemas.json_schema(tree()),
		json.object(
			("$ref", "#/$defs/Tree"),
			("$defs", json.object(("Tree", json.object(
				type = "object",
				properties = json.object(
					value    = type_schema("integer"),
					children = json.object(type = "array", items = reference),
				),
				required = arrays.of("value", "children"),
			)))),
		),
	)
	written = schemas.json_schema(user)
	testing.equal(json.get(written, "$ref"), #Some("#/$defs/User"))
	defined = json.get(written, "$defs") |> options.flat_map((all) { json.get(all, "User") })
	// What can be absent is not required.
	testing.equal(defined |> options.flat_map((one) { json.get(one, "required") }), #Some(arrays.of("name", "born", "tags")))
}

cases_are_described = () {
	cases = json.get(schemas.json_schema(shape), "oneOf")
		|> (#Some(items : Array[json.Json])) { items }
		 & (_) { testing.fail("The shape has no cases.") }
	testing.equal(arrays.at(cases, 2), json.object(const = "Nowhere"))
	testing.equal(
		arrays.at(cases, 0),
		json.object(
			type       = "object",
			properties = json.object(("$type", json.object(enum = arrays.of("Circle"))), ("radius", type_schema("number"))),
			required   = arrays.of("$type", "radius"),
		),
	)
}

// Variables of the environment and parameters of a request are text.
text_becomes_json_by_the_shape = () {
	from_text = [A](codec : schemas.#Schema[A], text : String) { schemas.from_text(codec.shape, text) }
	testing.equal(
		(from_text(schemas.string, "1"), from_text(schemas.int, "1"), from_text(schemas.int, "x")),
		("1", 1, "x"),
	)
	testing.equal((from_text(schemas.float, "1"), from_text(schemas.float, "NaN")), (1.0, "NaN"))
	testing.equal((from_text(schemas.bool, "true"), from_text(schemas.bool, "yes")), (#True(), "yes"))
	testing.equal(from_text(schemas.array(schemas.int), "1, 2"), arrays.of(1, 2))
	testing.equal(from_text(schemas.array(schemas.int), " "), arrays.of())
	testing.equal(from_text(schemas.optional(schemas.int), "3"), 3)
	testing.equal(from_text(schemas.one_of(1, 2), "2"), 2)
	testing.equal(from_text(point, "{\"x\": 1}"), json.object(x = 1))
}

// What 'schemas.parse' raises for a value that is wrong as a whole.
invalid = (message : String) { schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$", message = message))) }

a_value_of_another_kind_is_named = () {
	testing.equal(
		testing.raises(() { schemas.parse(schemas.bool, "1") }),
		invalid("Expected a boolean, but found an integer."),
	)
	testing.equal(
		testing.raises(() { schemas.parse(schemas.string, "true") }),
		invalid("Expected a string, but found a boolean."),
	)
	testing.equal(
		testing.raises(() { schemas.parse(schemas.array(schemas.int), "{}") }),
		invalid("Expected an array, but found an object."),
	)
	testing.equal(
		testing.raises(() { schemas.parse(schemas.dictionary(schemas.int), "[]") }),
		invalid("Expected an object, but found an array."),
	)
	testing.equal(
		testing.raises(() { schemas.parse(@schemas.of((schemas.int, schemas.int)), "\"a\"") }),
		invalid("Expected an array, but found a string."),
	)
	missing = schemas.as_case(@schemas.of(#Missing(message = schemas.string)))
	testing.equal(
		testing.raises(() { schemas.parse(missing, "\"Loaded\"") }),
		invalid("Expected 'Missing', but found 'Loaded'."),
	)
}

a_choice_can_be_of_any_simple_kind = () {
	codec = schemas.one_of("a", 1, 2.5, #True())
	testing.each(arrays.of("\"a\"", "1", "2.5", "true"), (text) {
		testing.equal(schemas.stringify(codec, schemas.parse(codec, text)), text)
	})
	testing.equal(
		testing.panics(() { schemas.one_of(#None()) }),
		"schemas.one_of: a choice is a string, a number, or a boolean.",
	)
}

a_sequence_describes_its_size = () {
	testing.equal(
		schemas.json_schema(schemas.array(schemas.anything) |> schemas.min_items(1) |> schemas.max_items(3)),
		json.object(("type", "array"), ("items", json.object()), ("minItems", 1), ("maxItems", 3)),
	)
	testing.equal(schemas.json_schema(schemas.bool), type_schema("boolean"))
}

two_kinds_of_data_can_have_one_name = () {
	pair = @schemas.of((
		left  = schemas.named(schemas.int, "Size"),
		right = schemas.named(schemas.string, "Size", identity = "text"),
	))
	(described, defined) = schemas.json_schemas(arrays.of(pair.shape), "#/$defs/")
	testing.equal(maps.keys(defined), arrays.of("Size", "Size2"))
	testing.equal(arrays.length(described), 1)
}

text_becomes_a_tuple = () {
	pair = @schemas.of((schemas.int, schemas.string))
	testing.equal(schemas.from_text(pair.shape, "1, a"), arrays.of(1, "a"))
	// The one too many is there, so that it is reported.
	testing.equal(schemas.from_text(pair.shape, "1, a, b"), arrays.of(1, "a", "b"))
}

members_have_other_names_in_json = () {
	size = @schemas.of((width_in_pixels = schemas.int))
	event = @schemas.of((created_at = schemas.int, id = schemas.default(schemas.int, 0), sizes = schemas.array(size)))
		|> schemas.renamed(schemas.to_camel_case)
	text = "{'createdAt':1,'id':2,'sizes':[{'width_in_pixels':3}]}"
	testing.equal(through(event, text), text)
	testing.equal(schemas.parse(event, strings.replace(text, "'", "\"")).created_at, 1)
	testing.equal(through(event, "{'created_at':1,'sizes':[]}"), "$.createdAt: This member is required.")
	testing.equal(
		through(event, "{'createdAt':'1','sizes':[{}]}"),
		"$.createdAt: Expected an integer, but found a string.\n$.sizes[0].width_in_pixels: This member is required.",
	)
	required = json.get(schemas.json_schema(event), "required")
	testing.equal(required, #Some(arrays.of("createdAt", "sizes")))
	// Each case of a union has its own members.
	place = @schemas.of(#Page(items = schemas.array(schemas.int), next = schemas.optional(schemas.string)), #Nowhere())
		|> schemas.renamed(("next") { "@next" } & (name) { name })
	testing.equal(through(place, "{'$type':'Page','items':[1],'@next':'a'}"), "{'$type':'Page','@next':'a','items':[1]}")
	testing.equal(through(place, "{'$type':'Page','items':[],'@next':1}"), "$['@next']: Expected a string, but found an integer.")
	testing.equal(through(place, "'Nowhere'"), "'Nowhere'")
	testing.equal(
		testing.panics(() { @schemas.of((a = schemas.int, b = schemas.int)) |> schemas.renamed((_) { "c" }) }),
		"schemas.renamed: two members have the same name in JSON.",
	)
}

a_schema_has_any_keyword = () {
	testing.equal(
		schemas.json_schema(schemas.int |> schemas.keyword("examples", arrays.of(1, 2))),
		json.object(type = "integer", examples = arrays.of(1, 2)),
	)
}

// The types of 'std/system/time' have the schemas of that module, and not the sets that hold them.
#Loan = (lent = time.#Instant, for = time.#Duration, back = Option[time.#Instant])

time_is_written_as_in_iso_8601 = () {
	loan = #Loan(lent = time.#Instant(milliseconds = 1500), for = time.seconds(2), back = #None())
	written = "{\"for\":2000,\"lent\":\"1970-01-01T00:00:01.500Z\"}"
	derived = @schemas.of[#Loan]()
	testing.equal(schemas.stringify(derived, loan), written)
	testing.equal(schemas.parse(derived, written), loan)
	testing.equal(schemas.json_schema(@schemas.of[time.#Instant]()), schemas.json_schema(time.schema))
}
