// SPDX-License-Identifier: GPL-3.0-or-later

// Data: JSON, schemas, and regular expressions.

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

page = [T](item : #Schema[T]) {
	@schema.of(#Page(items = schema.array(item), next = schema.optional(schema.string)))
}

#Loaded = [T](value = T)
#Missing = (reason = String)

outcome = [T](item : #Schema[T]) { @schema.of(#Loaded(value = item), #Missing(reason = schema.string)) }

#Tree = (value = Int, children = Array[#Tree])

tree = () -> #Schema[#Tree] {
	@schema.of(#Tree(value = schema.int, children = schema.array(schema.lazy(tree))))
}

#Meter = (Float)

point = @schema.of((x = schema.int, y = schema.int))
pair = @schema.of((schema.int, schema.string))
meter = @schema.of(#Meter(schema.float))
id = schema.string |> schema.pattern("^[a-z]+-[0-9]+$") |> schema.format("identifier")
scores = schema.dictionary(schema.int)

// Reads a text with a schema, and writes what was read or what is wrong.
round_trip = [A](codec : #Schema[A], text : String) {
	schema.validate(codec, json.parse(text))
	|> (#Ok(value)) { print(schema.stringify(codec, value)) }
	 & (#Error(issues)) { print(schema.report(issues)) }
}

json_text = () {
	value = json.parse("{\"b\": [1, 2.0, -3, 1e3, true, null, \"x\\ny\"], \"a\": {}, \"c\": []}")
	print(json.stringify(value))
	print(json.stringify(value, indent = "  "))
	testing.equal(json.parse(json.stringify(value)), value)
	testing.equal(json.object(("a", 1), ("b", "c")), json.object(("b", "c"), ("a", 1)))
	testing.equal(json.get(value, "a"), #Some(json.object()))
	testing.equal(json.get(value, "z"), #None())
	print(json.kind(value))
	catch(() { json.parse("{\n  \"a\": tru }") }) |> (#Ok(_)) { () } & (#Error(error)) { print(show(error)) }
}

records = () {
	ada = schema.parse(user, "{\"name\": \"Ada\", \"born\": 1815, \"tags\": [\"math\"], \"extra\": 1}")
	print(show(ada))
	print(schema.stringify(user, ada))
	round_trip(user, "{\"name\": \"\", \"born\": \"x\", \"tags\": [1, \"a\", 2], \"role\": \"root\"}")
	round_trip(user, "{\"born\": 3000, \"tags\": [\"a\", \"b\", \"c\", \"d\"], \"nickname\": null}")
	round_trip(user, "[]")
	round_trip(point, "{\"y\": 2, \"x\": 1.0}")
	round_trip(point, "{\"x\": 1.5, \"y\": 1e30}")
	round_trip(pair, "[1, \"one\"]")
	round_trip(pair, "[1]")
	round_trip(meter, "3")
	round_trip(id, "\"user-12\"")
	round_trip(id, "\"12\"")
	round_trip(scores, "{\"ada\": 1, \"grace hopper\": \"2\"}")
	catch(() { schema.parse(point, "{}") })
	|> (#Error(schema.#Invalid(issues))) { print(schema.report(issues)) } & (_) { panic("accepted") }
}

unions = () {
	round_trip(schema.array(shape), "[{\"$type\": \"Circle\", \"radius\": 1}, \"Nowhere\", {\"$type\": \"Nowhere\"}]")
	round_trip(shape, "{\"$type\": \"Rectangle\", \"width\": 2, \"height\": 3}")
	round_trip(shape, "{\"$type\": \"Oval\"}")
	round_trip(shape, "{\"radius\": 1}")
	round_trip(shape, "1")
	round_trip(page(schema.int), "{\"items\": [1, 2]}")
	round_trip(page(point), "{\"items\": [{\"x\": 1, \"y\": 2}], \"next\": \"2\"}")
	round_trip(
		schema.array(outcome(schema.int)),
		"[{\"$type\": \"Loaded\", \"value\": 3}, {\"$type\": \"Missing\", \"reason\": \"gone\"}]",
	)
	round_trip(tree(), "{\"value\": 1, \"children\": [{\"value\": 2, \"children\": []}]}")
	round_trip(tree(), "{\"value\": 1, \"children\": [{\"value\": true, \"children\": []}]}")
}

documents = () {
	print(json.stringify(schema.json_schema(user), indent = "  "))
	print(json.stringify(schema.json_schema(shape)))
	print(json.stringify(schema.json_schema(tree())))
	print(json.stringify(schema.json_schema(pair)))
	print(json.stringify(schema.json_schema(scores)))
}

patterns = () {
	print(show(regex.find("born 1815, died 1852", "([0-9]+)")))
	print(show(regex.find("never", "[0-9]+")))
	print(show(arrays.map(regex.find_all("born 1815, died 1852", "[0-9]+"), (found : regex.#Match) { found.index })))
	print(regex.replace("Ada Lovelace", "([A-Za-z]+) ([A-Za-z]+)", "$2, $1"))
	print(regex.replace_with("a1b22", "[0-9]+", (found : regex.#Match) { "<" <> found.text <> ">" }))
	print(show(regex.split("a, b,c", ",[ ]*")))
	// Matching takes time in proportion to the text, so a pattern like this one cannot take forever.
	testing.equal(regex.is_match(strings.repeat("a", 100) <> "!", "^(a+)+$"), #False())
	// A backreference needs backtracking.
	testing.equal(regex.is_match("abcabc", "^(abc)\\1$"), #True())
	testing.equal(regex.is_match("a.b", "^" <> regex.escape("a.b") <> "$"), #True())
}

main = () {
	json_text()
	records()
	unions()
	documents()
	patterns()
}
