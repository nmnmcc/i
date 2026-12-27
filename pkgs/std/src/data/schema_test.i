// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/schema,
	std/data/strings,
	(catch) = std/failures,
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
	text_is_read,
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

user = @schema.of(#User(
	name     = schema.string |> schema.min_length(1) |> schema.describe("How to address them"),
	born     = schema.int |> schema.minimum(1800) |> schema.maximum(2100),
	tags     = schema.array(schema.string) |> schema.max_items(3),
	nickname = schema.optional(schema.string),
	role     = schema.default(schema.one_of("admin", "member"), "member"),
))

#Circle = (radius = Float)
#Rectangle = (width = Float, height = Float)
#Nowhere = ()

shape = @schema.of(
	#Circle(radius = schema.float),
	#Rectangle(width = schema.float, height = schema.float),
	#Nowhere(),
)

#Page = [T](items = Array[T], next = Option[String])

page = [T](item : schema.#Schema[T]) {
	@schema.of(#Page(items = schema.array(item), next = schema.optional(schema.string)))
}

#Loaded = [T](value = T)
#Missing = (reason = String)

outcome = [T](item : schema.#Schema[T]) {
	@schema.of(#Loaded(value = item), #Missing(reason = schema.string))
}

#Tree = (value = Int, children = Array[#Tree])

tree = () -> schema.#Schema[#Tree] {
	@schema.of(#Tree(value = schema.int, children = schema.array(schema.lazy(tree))))
}

#Meter = (Float)

point = @schema.of((x = schema.int, y = schema.int))

// The JSON that a schema writes for what it has read, or what is wrong. Both have ' where JSON has ".
through = [A](codec : schema.#Schema[A], text : String) -> String {
	schema.validate(codec, json.parse(strings.replace(text, "'", "\"")))
	|> (#Ok(value)) { strings.replace(schema.stringify(codec, value), "\"", "'") }
	 & (#Error(issues)) { strings.replace(schema.report(issues), "\"", "'") }
}

simple_values_are_read_and_written = () {
	testing.equal(through(schema.string, "'a'"), "'a'")
	testing.equal(through(schema.bool, "true"), "true")
	testing.equal(through(schema.float, "2"), "2.0")
	testing.equal(through(schema.anything, "{'a': [null]}"), "{'a':[null]}")
	testing.equal(through(schema.bytes, "'aGk='"), "'aGk='")
	testing.equal(schema.parse(schema.bytes, "\"aGk=\""), encoding.to_utf8("hi"))
	testing.equal(through(schema.bytes, "'!'"), "$: Expected bytes in Base64.")
	testing.equal(through(schema.string, "null"), "$: Expected a string, but found null.")
	testing.equal(through(schema.nothing, "{}"), "{}")
}

integers_are_numbers_without_a_fraction = () {
	testing.equal(through(schema.int, "-9223372036854775808"), "-9223372036854775808")
	testing.equal(through(schema.int, "2.0"), "2")
	testing.equal(through(schema.int, "1.5"), "$: Expected an integer, but found 1.5.")
	testing.equal(through(schema.int, "1e30"), "$: Expected an integer, but found 1.0e30.")
	testing.equal(through(schema.int, "9223372036854775808"), "$: Expected an integer, but found 9.223372036854776e18.")
}

members_are_read_and_written = () {
	text = "{\"name\": \"Ada\", \"born\": 1815, \"tags\": [\"math\"], \"extra\": 1}"
	ada = schema.parse(user, text)
	testing.equal(ada, #User(name = "Ada", born = 1815, tags = arrays.of("math"), nickname = #None(), role = "member"))
	testing.equal(
		schema.encode(user, ada),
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
	codec = @schema.of((size = schema.default(schema.int, 10), note = schema.optional(schema.string)))
	testing.equal(through(codec, "{}"), "{'size':10}")
	testing.equal(through(codec, "{'size': null, 'note': null}"), "{'size':10}")
	testing.equal(through(codec, "{'size': 1, 'note': 'x'}"), "{'note':'x','size':1}")
	// An absent element of an array has a place.
	testing.equal(through(schema.array(schema.optional(schema.int)), "[1, null]"), "[1,null]")
}

sets_are_objects_and_arrays = () {
	testing.equal(schema.parse(point, "{\"y\": 2, \"x\": 1.0}"), (x = 1, y = 2))
	pair = @schema.of((schema.int, schema.string))
	testing.equal(schema.parse(pair, "[1, \"one\"]"), (1, "one"))
	testing.equal(through(pair, "[1, 'one']"), "[1,'one']")
	testing.equal(through(pair, "[1]"), "$: Expected 2 elements, but found 1.")
	testing.equal(through(pair, "['one', 1]"), "$[0]: Expected an integer, but found a string.\n$[1]: Expected a string, but found an integer.")
}

a_nominal_type_with_one_position_is_what_it_holds = () {
	meter = @schema.of(#Meter(schema.float))
	testing.equal(schema.parse(meter, "3"), #Meter(3.0))
	testing.equal(through(meter, "3"), "3.0")
}

constraints_are_checked = () {
	id = schema.string |> schema.pattern("^[a-z]+-[0-9]+$")
	testing.equal(through(id, "'user-12'"), "'user-12'")
	testing.equal(through(id, "'12'"), "$: Expected a string that matches ^[a-z]+-[0-9]+$.")
	testing.equal(schema.validate(id, "user-12\n") |> results.is_error, #True())
	// A pair of surrogates is one character.
	testing.equal(through(schema.string |> schema.max_length(1), "'😀'"), "'😀'")
	testing.equal(through(schema.string |> schema.max_length(1), "'ab'"), "$: Expected at most 1 character.")
	testing.equal(through(schema.array(schema.int) |> schema.min_items(2), "[1]"), "$: Expected at least 2 elements.")
	even = schema.check(schema.int, (n) { n % 2 == 0 }, "Expected an even number.")
	testing.equal((through(even, "4"), through(even, "5")), ("4", "$: Expected an even number."))
}

a_dictionary_has_any_names = () {
	scores = schema.dictionary(schema.int)
	testing.equal(schema.parse(scores, "{\"b\": 2, \"a\": 1}"), maps.of_array(arrays.of(("a", 1), ("b", 2))))
	testing.equal(through(scores, "{'ada': 1, 'grace hopper': '2'}"), "$['grace hopper']: Expected an integer, but found a string.")
}

values_are_transformed = () {
	doubled = schema.transform(schema.int, (n) { n * 2 }, (n) { n / 2 })
	testing.equal((schema.parse(doubled, "4"), through(doubled, "4")), (8, "4"))
	positive = schema.transform_or(
		schema.int,
		(n : Int) { n > 0 |> (#True()) { #Ok(n) } & (#False()) { #Error("Expected a positive number.") } },
		(n : Int) { n },
	)
	testing.equal((through(positive, "4"), through(positive, "-4")), ("4", "$: Expected a positive number."))
}

cases_are_told_apart = () {
	testing.equal(
		through(schema.array(shape), "[{'$type': 'Circle', 'radius': 1}, 'Nowhere', {'$type': 'Nowhere'}]"),
		"[{'$type':'Circle','radius':1.0},'Nowhere','Nowhere']",
	)
	testing.equal(schema.parse(shape, "{\"$type\": \"Rectangle\", \"width\": 2, \"height\": 3}"), #Rectangle(width = 2.0, height = 3.0))
	testing.equal(through(shape, "{'$type': 'Oval'}"), "$: Expected one of Circle, Rectangle, Nowhere, but found Oval.")
	testing.equal(through(shape, "{'radius': 1}"), "$: Expected a member '$type' that is one of Circle, Rectangle, Nowhere.")
	testing.equal(through(shape, "1"), "$: Expected a string or an object, but found an integer.")
}

generic_data_has_a_schema = () {
	testing.equal(schema.parse(page(schema.int), "{\"items\": [1, 2]}"), #Page(items = arrays.of(1, 2), next = #None()))
	testing.equal(through(page(point), "{'items': [{'x': 1, 'y': 2}], 'next': '2'}"), "{'items':[{'x':1,'y':2}],'next':'2'}")
	text = "[{'$type': 'Loaded', 'value': 3}, {'$type': 'Missing', 'reason': 'gone'}]"
	testing.equal(through(schema.array(outcome(schema.int)), text), strings.replace(strings.replace(text, ": ", ":"), ", ", ","))
}

data_can_contain_data_of_its_own_kind = () {
	leaf = #Tree(value = 2, children = arrays.of())
	testing.equal(
		schema.parse(tree(), "{\"value\": 1, \"children\": [{\"value\": 2, \"children\": []}]}"),
		#Tree(value = 1, children = arrays.of(leaf)),
	)
	testing.equal(
		through(tree(), "{'value': 1, 'children': [{'value': true, 'children': []}]}"),
		"$.children[0].value: Expected an integer, but found a boolean.",
	)
}

Figure = #Circle | #Rectangle | #Nowhere

a_schema_follows_from_a_type = () {
	same = [A](written : schema.#Schema[A], follows : schema.#Schema[A]) {
		testing.equal(schema.json_schema(follows), schema.json_schema(written))
	}
	same(shape, @schema.of[Figure]())
	same(point, @schema.of[(x = Int, y = Int)]())
	same(page(schema.int), @schema.of[#Page[Int]]())
	same(outcome(schema.bool), @schema.of[#Loaded[Bool] | #Missing]())
	same(schema.dictionary(schema.anything), @schema.of[#Map[String, Json]]())
	same(@schema.of(#Meter(schema.float)), @schema.of[#Meter]())
	same(schema.one_of("a", 1), @schema.of["a" | 1]())
	same(user, @schema.of[#User](
		name = schema.string |> schema.min_length(1) |> schema.describe("How to address them"),
		born = schema.int |> schema.minimum(1800) |> schema.maximum(2100),
		tags = schema.array(schema.string) |> schema.max_items(3),
		role = schema.default(schema.one_of("admin", "member"), "member"),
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
	testing.property(@schema.of[Everything](), (value) {
		codec = @schema.of[Everything]()
		testing.equal(schema.parse(codec, schema.stringify(codec, value)), value)
	})
}

a_part_of_a_type_has_a_schema = () {
	ratio = @schema.of[(part = Int, whole = Int - 0)]()
	testing.equal(schema.parse(ratio, "{\"part\": 1, \"whole\": 2}"), (part = 1, whole = 2))
	testing.equal(through(ratio, "{'part': 1, 'whole': 0}"), "$.whole: Expected a value of the type Int - 0.")
}

Rose = [A](value = A, children = Array[Rose[A]])
#Even = (next = Option[#Odd])
#Odd = (next = Option[#Even])

recursive_types_have_a_schema = () {
	text = "{'children':[{'children':[],'value':2}],'value':1}"
	testing.equal(through(@schema.of[#Tree](), text), text)
	testing.equal(through(@schema.of[Rose[Int]](), text), text)
	testing.equal(schema.json_schema(@schema.of[#Tree]()), schema.json_schema(tree()))
	testing.equal(schema.parse(@schema.of[#Even](), "{\"next\": {\"next\": {}}}"), #Even(next = #Some(#Odd(next = #Some(#Even(next = #None()))))))
}

text_is_read = () {
	schema.#Invalid(issues) = testing.raises(() { schema.decode(point, json.object()) })
	testing.equal(schema.report(issues), "$.x: This member is required.\n$.y: This member is required.")
	testing.equal(testing.raises(() { schema.parse(schema.string, "{") }) |> (json.#BadJson(line = line, ..)) { line } & (_) { 0 }, 1)
}

typed = (name : String) -> json.Json { json.object(type = name) }

a_schema_describes_its_shape = () {
	testing.equal(schema.json_schema(schema.array(schema.int)), json.object(type = "array", items = typed("integer")))
	testing.equal(
		schema.json_schema(schema.dictionary(schema.int)),
		json.object(("type", "object"), ("additionalProperties", typed("integer"))),
	)
	testing.equal(
		schema.json_schema(schema.optional(schema.string)),
		json.object(("anyOf", arrays.of(typed("string"), typed("null")))),
	)
	testing.equal(
		schema.json_schema(@schema.of((schema.int, schema.string))),
		json.object(
			("type", "array"),
			("prefixItems", arrays.of(typed("integer"), typed("string"))),
			("items", #False()),
			("minItems", 2),
		),
	)
	noted = schema.string
		|> schema.describe("A name")
		|> schema.format("name")
		|> schema.pattern("^[a-z]+$")
		|> schema.min_length(1)
		|> schema.max_length(9)
	testing.equal(
		schema.json_schema(noted),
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
		schema.json_schema(tree()),
		json.object(
			("$ref", "#/$defs/Tree"),
			("$defs", json.object(("Tree", json.object(
				type = "object",
				properties = json.object(
					value    = typed("integer"),
					children = json.object(type = "array", items = reference),
				),
				required = arrays.of("value", "children"),
			)))),
		),
	)
	written = schema.json_schema(user)
	testing.equal(json.get(written, "$ref"), #Some("#/$defs/User"))
	defined = json.get(written, "$defs") |> options.bind((all) { json.get(all, "User") })
	// What can be absent is not required.
	testing.equal(defined |> options.bind((one) { json.get(one, "required") }), #Some(arrays.of("name", "born", "tags")))
}

cases_are_described = () {
	cases = json.get(schema.json_schema(shape), "oneOf")
		|> (#Some(items : Array[json.Json])) { items }
		 & (_) { testing.fail("The shape has no cases.") }
	testing.equal(arrays.at(cases, 2), json.object(const = "Nowhere"))
	testing.equal(
		arrays.at(cases, 0),
		json.object(
			type       = "object",
			properties = json.object(("$type", json.object(enum = arrays.of("Circle"))), ("radius", typed("number"))),
			required   = arrays.of("$type", "radius"),
		),
	)
}

// Variables of the environment and parameters of a request are text.
text_becomes_json_by_the_shape = () {
	of = [A](codec : schema.#Schema[A], text : String) { schema.from_text(codec.shape, text) }
	testing.equal((of(schema.string, "1"), of(schema.int, "1"), of(schema.int, "x")), ("1", 1, "x"))
	testing.equal((of(schema.float, "1"), of(schema.float, "NaN")), (1.0, "NaN"))
	testing.equal((of(schema.bool, "true"), of(schema.bool, "yes")), (#True(), "yes"))
	testing.equal(of(schema.array(schema.int), "1, 2"), arrays.of(1, 2))
	testing.equal(of(schema.array(schema.int), " "), arrays.of())
	testing.equal(of(schema.optional(schema.int), "3"), 3)
	testing.equal(of(schema.one_of(1, 2), "2"), 2)
	testing.equal(of(point, "{\"x\": 1}"), json.object(x = 1))
}

a_value_of_another_kind_is_named = () {
	issue = [A](codec : schema.#Schema[A], text : String) {
		catch(() { schema.parse(codec, text) }) |> (#Error(schema.#Invalid(issues))) { arrays.at(issues, 0).message } & (_) { "" }
	}
	testing.equal(issue(schema.bool, "1"), "Expected a boolean, but found an integer.")
	testing.equal(issue(schema.string, "true"), "Expected a string, but found a boolean.")
	testing.equal(issue(schema.array(schema.int), "{}"), "Expected an array, but found an object.")
	testing.equal(issue(schema.dictionary(schema.int), "[]"), "Expected an object, but found an array.")
	testing.equal(issue(@schema.of((schema.int, schema.int)), "\"a\""), "Expected an array, but found a string.")
}

a_choice_can_be_of_any_simple_kind = () {
	codec = schema.one_of("a", 1, 2.5, #True())
	arrays.each(arrays.of("\"a\"", "1", "2.5", "true"), (text) {
		testing.equal(schema.stringify(codec, schema.parse(codec, text)), text)
	})
	testing.equal(
		testing.panics(() { schema.one_of(#None()) }),
		"schema.one_of: a choice is a string, a number, or a boolean.",
	)
}

a_sequence_describes_its_size = () {
	testing.equal(
		schema.json_schema(schema.array(schema.anything) |> schema.min_items(1) |> schema.max_items(3)),
		json.object(("type", "array"), ("items", json.object()), ("minItems", 1), ("maxItems", 3)),
	)
	testing.equal(schema.json_schema(schema.bool), typed("boolean"))
}

two_kinds_of_data_can_have_one_name = () {
	pair = @schema.of((left = schema.named("Size", schema.int), right = schema.named("Size", schema.string, identity = "text")))
	(described, defined) = schema.json_schemas(arrays.of(pair.shape), "#/$defs/")
	testing.equal(maps.keys(defined), arrays.of("Size", "Size2"))
	testing.equal(arrays.length(described), 1)
}

text_becomes_a_tuple = () {
	pair = @schema.of((schema.int, schema.string))
	testing.equal(schema.from_text(pair.shape, "1, a"), arrays.of(1, "a"))
	// The one too many is there, so that it is reported.
	testing.equal(schema.from_text(pair.shape, "1, a, b"), arrays.of(1, "a", "b"))
}

members_have_other_names_in_json = () {
	size = @schema.of((width_in_pixels = schema.int))
	event = @schema.of((created_at = schema.int, id = schema.default(schema.int, 0), sizes = schema.array(size)))
		|> schema.renamed(schema.camel_case)
	text = "{'createdAt':1,'id':2,'sizes':[{'width_in_pixels':3}]}"
	testing.equal(through(event, text), text)
	testing.equal(schema.parse(event, strings.replace(text, "'", "\"")).created_at, 1)
	testing.equal(through(event, "{'created_at':1,'sizes':[]}"), "$.createdAt: This member is required.")
	testing.equal(
		through(event, "{'createdAt':'1','sizes':[{}]}"),
		"$.createdAt: Expected an integer, but found a string.\n$.sizes[0].width_in_pixels: This member is required.",
	)
	required = json.get(schema.json_schema(event), "required")
	testing.equal(required, #Some(arrays.of("createdAt", "sizes")))
	// Each case of a union has its own members.
	place = @schema.of(#Page(items = schema.array(schema.int), next = schema.optional(schema.string)), #Nowhere())
		|> schema.renamed(("next") { "@next" } & (name) { name })
	testing.equal(through(place, "{'$type':'Page','items':[1],'@next':'a'}"), "{'$type':'Page','@next':'a','items':[1]}")
	testing.equal(through(place, "{'$type':'Page','items':[],'@next':1}"), "$['@next']: Expected a string, but found an integer.")
	testing.equal(through(place, "'Nowhere'"), "'Nowhere'")
	testing.equal(
		testing.panics(() { @schema.of((a = schema.int, b = schema.int)) |> schema.renamed((_) { "c" }) }),
		"schema.renamed: two members have the same name in JSON.",
	)
}

a_schema_has_any_keyword = () {
	testing.equal(
		schema.json_schema(schema.int |> schema.keyword("examples", arrays.of(1, 2))),
		json.object(type = "integer", examples = arrays.of(1, 2)),
	)
}

// The types of 'std/system/time' have the schemas of that module, and not the sets that hold them.
#Loan = (lent = time.#Instant, for = time.#Duration, back = Option[time.#Instant])

time_is_written_as_in_iso_8601 = () {
	loan = #Loan(lent = time.#Instant(milliseconds = 1500), for = time.seconds(2), back = #None())
	written = "{\"for\":2000,\"lent\":\"1970-01-01T00:00:01.500Z\"}"
	derived = @schema.of[#Loan]()
	testing.equal(schema.stringify(derived, loan), written)
	testing.equal(schema.parse(derived, written), loan)
	testing.equal(schema.json_schema(@schema.of[time.#Instant]()), schema.json_schema(time.schema))
}
