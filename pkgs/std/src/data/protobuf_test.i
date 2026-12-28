// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	(if, show) = std/core,
	std/data/encoding,
	std/data/json,
	std/data/math,
	std/data/protobuf,
	std/data/schemas,
	std/data/strings,
	(#None, #Some) = std/options,
	std/system/time,
	std/testing,
)

(
	definitions_follow_from_schemas,
	every_kind_of_data_comes_back,
	bytes_are_those_of_the_specification,
	numbers_fit_their_fields,
	a_definition_can_be_given,
	messages_of_others_can_be_read,
	data_without_a_schema_comes_back,
	malformed_messages_are_refused,
	definitions_can_be_read,
	names_have_the_nearest_meaning,
	wrong_definitions_are_refused,
	what_does_not_fit_stops_the_program,
	names_that_protocol_buffers_cannot_tell_apart_stop_the_program,
	data_outside_the_definitions_is_refused,
)

#Circle = (radius = Float)
#Square = (side = Float)
#Nothing = ()

figure = @schemas.of(#Circle(radius = schemas.float), #Square(side = schemas.float), #Nothing()) |> schemas.named("Figure")

#HTTPError = ()
#HttpError = ()
#Red = ()
#DarkGreen = ()

color = @schemas.of(#Red(), #DarkGreen()) |> schemas.named("Color")

#Shelf = (name = String, shelves = Array[#Shelf])

shelf = () -> schemas.#Schema[#Shelf] {
	@schemas.of(#Shelf(name = schemas.string, shelves = schemas.array(schemas.lazy(shelf))))
}

everything = @schemas.of((
	word    = schemas.string |> schemas.describe("One word.\nIt has no spaces."),
	number  = schemas.int,
	small   = schemas.int |> schemas.minimum(-5) |> schemas.maximum(100),
	ratio   = schemas.float,
	flag    = schemas.bool,
	data    = schemas.bytes,
	size    = schemas.one_of("small", "very-large"),
	color   = color,
	limit   = schemas.optional(schemas.int),
	numbers = schemas.array(schemas.int),
	flags   = schemas.optional(schemas.array(schemas.bool)),
	rows    = schemas.array(schemas.array(schemas.int)),
	holes   = schemas.array(schemas.optional(schemas.string)),
	pair    = @schemas.of((schemas.string, schemas.int)),
	counts  = schemas.dictionary(schemas.int),
	lists   = schemas.dictionary(schemas.array(figure)),
	figures = schemas.array(figure),
	inner   = schemas.optional(@schemas.of((words = schemas.array(schemas.string), other = schemas.anything))),
	tags    = schemas.default(schemas.array(schemas.string), arrays.of()),
	level   = schemas.default(schemas.int, 3),
	shelf   = shelf(),
)) |> schemas.named("Everything")

everything_message = protobuf.message(everything, name = "test.v1.Everything")

definitions_follow_from_schemas = () {
	testing.snapshot(protobuf.document(everything_message.definitions, package = "test.v1"), "everything.proto")
	// What the text says is what the schema says.
	written_definitions = protobuf.document(everything_message.definitions, package = "test.v1")
	read = protobuf.message(everything, name = "test.v1.Everything", registry = protobuf.parse(written_definitions))
	testing.property(everything, (value) { testing.equal(protobuf.encode(read, value), protobuf.encode(everything_message, value)) })
}

every_kind_of_data_comes_back = () {
	testing.property(everything, (value) {
		testing.equal(protobuf.decode(everything_message, protobuf.encode(everything_message, value)), value)
	})
	// Data that is not a record is the field 'value' of a message.
	rows = protobuf.message(schemas.array(schemas.array(schemas.int)), name = "Rows")
	two_rows = arrays.of(arrays.of(1, 2), arrays.of())
	testing.equal(protobuf.decode(rows, protobuf.encode(rows, two_rows)), two_rows)
	moment = protobuf.message(time.schema, name = "Moment")
	testing.property(time.schema, (value) { testing.equal(protobuf.decode(moment, protobuf.encode(moment, value)), value) })
}

// The bytes of a value as hexadecimal digits, and the value of such digits.
written = [A](message : protobuf.#Message[A], value : A) -> String { encoding.to_hex(protobuf.encode(message, value)) }

read = [A](message : protobuf.#Message[A], digits : String) -> A {
	protobuf.decode(message, options.or_panic(encoding.from_hex(strings.replace(digits, " ", ""))))
}

// The message 'M' that has this between its braces.
message_with = [A](data : schemas.#Schema[A], fields : String) -> protobuf.#Message[A] {
	source = "syntax = \"proto3\"; import \"google/protobuf/any.proto\"; message M { " <> fields <> " }"
	protobuf.message(data, name = "M", registry = protobuf.parse(source))
}

// What is raised for one thing that does not fit, at this place.
invalid = (path : String, message : String) {
	schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = path, message = message)))
}

one_int = @schemas.of((a = schemas.int))

numbers = @schemas.of((f = schemas.array(schemas.int)))

// The examples of the guide to the encoding, at https://protobuf.dev/programming-guides/encoding.
bytes_are_those_of_the_specification = () {
	testing.equal(written(message_with(one_int, "int32 a = 1;"), (a = 150)), "089601")
	testing.equal(written(message_with(@schemas.of((b = schemas.string)), "string b = 2;"), (b = "testing")), "120774657374696e67")
	testing.equal(written(message_with(@schemas.of((c = one_int)), "message Inner { int32 a = 1; } Inner c = 3;"), (c = (a = 150))), "1a03089601")
	packed = message_with(numbers, "repeated int32 f = 6;")
	testing.equal(written(packed, (f = arrays.of(3, 270, 86942))), "3206038e029ea705")
	apart = message_with(numbers, "repeated int32 f = 6 [packed = false];")
	testing.equal(written(apart, (f = arrays.of(1, 2))), "30013002")
	// Whichever way the numbers are written, both read them, also in parts.
	in_parts = "3206038e029ea705 3001 32020203"
	all_numbers = (f = arrays.of(3, 270, 86942, 1, 2, 3))
	testing.equal(read(packed, in_parts), all_numbers)
	testing.equal(read(apart, in_parts), all_numbers)
	// What has its usual value is not written, and is read as this value.
	usual = message_with(@schemas.of((a = schemas.int, b = schemas.string, c = schemas.bool)), "int32 a = 1; string b = 2; bool c = 3;")
	testing.equal(written(usual, (a = 0, b = "", c = #False())), "")
	testing.equal(read(usual, ""), (a = 0, b = "", c = #False()))
	testing.equal(written(usual, (a = 0, b = "\u{0}", c = #False())), "120100")
	// A field that can be absent says so, and then every value is written.
	optional = message_with(@schemas.of((a = schemas.optional(schemas.int))), "optional int32 a = 1;")
	testing.equal((written(optional, (a = #Some(0))), written(optional, (a = #None()))), ("0800", ""))
	testing.equal((read(optional, "0800"), read(optional, "")), ((a = #Some(0)), (a = #None())))
}

numbers_fit_their_fields = () {
	rows = arrays.of(
		(type = "int32", low = -2147483648, high = 2147483647, digits = "0880808080f8ffffffff01"),
		(type = "int64", low = math.min_int, high = math.max_int, digits = "0880808080808080808001"),
		(type = "uint32", low = 0, high = 4294967295, digits = ""),
		(type = "uint64", low = 0, high = math.max_int, digits = ""),
		(type = "sint32", low = -2147483648, high = 2147483647, digits = "08ffffffff0f"),
		(type = "sint64", low = math.min_int, high = math.max_int, digits = "08ffffffffffffffffff01"),
		(type = "fixed32", low = 0, high = 4294967295, digits = ""),
		(type = "fixed64", low = 0, high = math.max_int, digits = ""),
		(type = "sfixed32", low = -2147483648, high = 2147483647, digits = "0d00000080"),
		(type = "sfixed64", low = math.min_int, high = math.max_int, digits = "090000000000000080"),
	)
	testing.each(rows, ((type, low, high, digits)) {
		message = message_with(one_int, type <> " a = 1;")
		testing.equal(written(message, (a = low)), digits)
		testing.each(arrays.of(low, 1, high), (number) {
			testing.equal(protobuf.decode(message, protobuf.encode(message, (a = number))), (a = number))
		})
		// Beyond 64 bits, i has no numbers.
		below = @if(low == math.min_int, arrays.of(), arrays.of(low - 1))
		above = @if(high == math.max_int, arrays.of(), arrays.of(high + 1))
		testing.each(arrays.append(below, above), (number) {
			testing.equal(
				testing.raises(() { protobuf.encode(message, (a = number)) }),
				invalid(
					"$",
					"'M.a' holds a number from " <> show(low) <> " to " <> show(high) <> ", but found '" <> show(number) <> "'.",
				),
			)
		})
	})
	// A number without a sign can be larger than an integer of i.
	testing.equal(
		testing.raises(() { read(message_with(one_int, "uint64 a = 1;"), "08ffffffffffffffffff01") }),
		invalid("$.a", "Expected an integer, but found '1.8446744073709552e19'."),
	)
	real = @schemas.of((a = schemas.float))
	testing.equal(written(message_with(real, "float a = 1;"), (a = 1.5)), "0d0000c03f")
	testing.equal(written(message_with(real, "double a = 1;"), (a = -0.0)), "090000000000000080")
}

a_definition_can_be_given = () {
	library = protobuf.parse(strings.join(arrays.of(
		"syntax = \"proto3\";",
		"package library.v1;",
		"message Book {",
		"  string displayTitle = 9;",
		"  int32 id = 4;",
		"  Size size = 2;",
		"  repeated string authors = 3;",
		"  string isbn = 1;",
		"  enum Size { SIZE_UNKNOWN = 0; SIZE_SMALL = 5; LARGE = 7; }",
		"}",
	), "\n"))
	book = @schemas.of((
		id            = schemas.int,
		display_title = schemas.string,
		size          = schemas.one_of("small", "large"),
		authors       = schemas.array(schemas.string),
	))
	message = protobuf.message(book, name = "library.v1.Book", registry = library)
	emma = (id = 7, display_title = "Emma", size = "large", authors = arrays.of("Austen"))
	digits = written(message, emma)
	testing.equal(digits, "2007" <> "4a04456d6d61" <> "1007" <> "1a0641757374656e")
	// The order of the fields does not matter, and neither does one that the schema does not have.
	testing.equal(read(message, "0a03787878" <> "1a0641757374656e" <> "1007" <> "4a04456d6d61" <> "2007"), emma)
	// A value of an enumeration that the schema does not have is refused with its number.
	testing.each(arrays.of("1000", "1009"), (size) {
		testing.equal(testing.raises(() { read(message, size) }), invalid("$.size", "Expected one of \"small\", \"large\"."))
	})
}

messages_of_others_can_be_read = () {
	inner = message_with(
		@schemas.of((c = schemas.optional(@schemas.of((a = schemas.int, b = schemas.array(schemas.int)))))),
		"message Inner { int32 a = 1; repeated int32 b = 2; } Inner c = 3;",
	)
	// The parts of a message that is there several times are one message.
	testing.equal(read(inner, "1a020805 1a03120101 1a0408071002"), (c = #Some((a = 7, b = arrays.of(1, 2)))))
	testing.equal((read(inner, "1a00"), read(inner, "")), ((c = #Some((a = 0, b = arrays.of()))), (c = #None())))
	// Of the fields of a choice, the last one counts.
	figures = protobuf.message(figure, name = "Figure")
	testing.equal(written(figures, #Circle(radius = 0.0)), "0a00")
	testing.equal(read(figures, "0a00 12090900000000000000 40"), #Square(side = 2.0))
	testing.equal(read(figures, "12090900000000000000 40 1a00"), #Nothing())
	// Fields that the definition does not have are skipped, of whatever kind they are, and so are groups.
	one_field = message_with(one_int, "int32 a = 1;")
	testing.equal(read(one_field, "1005 190102030405060708 2202ffff 2d01020304 33 0863 3b3c 34 0807"), (a = 7))
	// A field of another kind is one that the definition does not have.
	testing.equal(read(one_field, "0a0109"), (a = 0))
	// The values of a map can be without their key or their content, and the last one of a key counts.
	counts = message_with(@schemas.of((counts = schemas.dictionary(schemas.int))), "map<string, int32> counts = 1;")
	testing.equal(
		read(counts, "0a00 0a050a01611001 0a050a01611002"),
		(counts = maps.from_array(arrays.of(("", 0), ("a", 2)))),
	)
	by_number = message_with(@schemas.of((names = schemas.dictionary(schemas.string))), "map<sint32, string> names = 1;")
	testing.equal(written(by_number, (names = maps.from_array(arrays.of(("-1", "a"))))), "0a050801120161")
	testing.equal(read(by_number, "0a050801120161"), (names = maps.from_array(arrays.of(("-1", "a")))))
}

data_without_a_schema_comes_back = () {
	any = protobuf.message(schemas.anything, name = "Any")
	testing.property(schemas.anything, (value) { testing.equal(protobuf.decode(any, protobuf.encode(any, value)), value) })
	source = strings.join(arrays.of(
		"syntax = \"proto3\";",
		"import \"google/protobuf/struct.proto\";",
		"import \"google/protobuf/wrappers.proto\";",
		"message M {",
		"  google.protobuf.Value value = 1;",
		"  google.protobuf.StringValue name = 2;",
		"  google.protobuf.Int64Value count = 3;",
		"}",
	), "\n")
	message = protobuf.message(
		@schemas.of((
			value = schemas.anything,
			name  = schemas.optional(schemas.string),
			count = schemas.optional(schemas.int),
		)),
		name     = "M",
		registry = protobuf.parse(source),
	)
	testing.each(arrays.of("null", "true", "12", "1.5", "\"a\"", "[1,[],{\"a\":null}]", "{\"a\":{\"b\":[false]}}"), (text) {
		value = (value = json.parse(text), name = #Some(""), count = #None())
		testing.equal(protobuf.decode(message, protobuf.encode(message, value)), value)
	})
	testing.equal(
		written(message, (value = 12, name = #Some("a"), count = #Some(0))),
		"0a09110000000000002840" <> "12030a0161" <> "1a00",
	)
}

malformed_messages_are_refused = () {
	message = protobuf.message(@schemas.of((a = schemas.int, b = schemas.string, c = schemas.optional(shelf()))), name = "M")
	rows = arrays.of(
		(digits = "08", reason = "The message ends too early."),
		(digits = "0880", reason = "The message ends too early."),
		(digits = "0affffffff0f00", reason = "The message ends too early."),
		(digits = "08ffffffffffffffffffff01", reason = "A number is too long."),
		(digits = "0001", reason = "A field has a number that is not one."),
		(digits = "0f", reason = "A field has a kind that is not one."),
		(digits = "0c", reason = "A field has a kind that is not one."),
		(digits = "1b", reason = "The message ends too early."),
		(digits = "1b24", reason = "A group ends that has not begun."),
		(digits = "1201ff", reason = "A text is not UTF-8."),
	)
	testing.each(rows, ((digits, reason)) {
		testing.equal(testing.raises(() { read(message, digits) }), protobuf.#InvalidEncoding(message = reason))
	})
	// Messages can be in each other, but not without end.
	nested = (levels : Int) -> #Shelf {
		arrays.fold(arrays.range(1, levels), #Shelf(name = "", shelves = arrays.of()), (inner, _) {
			#Shelf(name = "", shelves = arrays.of(inner))
		})
	}
	shelves = protobuf.message(shelf(), name = "Shelf")
	testing.equal(protobuf.decode(shelves, protobuf.encode(shelves, nested(100))), nested(100))
	too_deep = protobuf.encode(shelves, nested(102))
	levels = protobuf.#InvalidEncoding(message = "The message has too many levels.")
	testing.equal(testing.raises(() { protobuf.decode(shelves, too_deep) }), levels)
	testing.equal(testing.raises(() { read(message, strings.repeat("1b", 200)) }), levels)
}

definitions_can_be_read = () {
	source = strings.join(arrays.of(
		"edition = \"2023\"; // A comment.",
		"package a.b;",
		"import public \"other.proto\";",
		"option features.field_presence = IMPLICIT;",
		"option (own).thing = { a: 1 b { c: \"}\" } };",
		"/* Another",
		"   comment. */",
		"message M {",
		"  reserved 5, 10 to max; reserved gone;",
		"  extensions 100 to 199;",
		"  int32 plain = 1; string with_options = 0x2 [deprecated = true, (own) = \"a\" 'b', features.field_presence = EXPLICIT];",
		"  repeated int32 many = 03 [features.repeated_field_encoding = EXPANDED];",
		"  oneof choice { option (own) = 1; N n = 7; .a.b.M.N other = 8; }",
		"  message N { map<string, a . b .Kind> kinds = 1; }",
		"}",
		"enum Kind { option allow_alias = true; KIND_NONE = 0; KIND_LESS = -1; KIND_FEWER = -1 [deprecated = true]; reserved 9; }",
		"extend M { int32 more = 100; }",
		"service S {",
		"  rpc One(M) returns (M.N);",
		"  rpc Two(stream M) returns (stream .a.b.M) { option idempotency_level = NO_SIDE_EFFECTS; option (own) = { get: \"/x\" }; }",
		"}",
	), "\n")
	testing.snapshot(protobuf.document(protobuf.parse(source), package = "a.b"), "read.proto")
	// The older form has fields that have to be there, and numbers that are not one field.
	older = "package c; message M { required int32 a = 1; optional string b = 2 [default = \"x\"]; repeated int32 c = 3; repeated int32 d = 4 [packed = true]; }"
	testing.snapshot(protobuf.document(protobuf.parse(older), package = "c"), "older.proto")
}

names_have_the_nearest_meaning = () {
	source = strings.join(arrays.of(
		"syntax = \"proto3\";",
		"package a.b;",
		"message Size { int32 a = 1; }",
		"message Book { message Size { int32 b = 1; } Size inner = 1; .a.b.Size outer = 2; b.Size also = 3; }",
	), "\n")
	testing.snapshot(protobuf.document(protobuf.parse(source), package = "a.b"), "names.proto")
}

wrong_definitions_are_refused = () {
	rows = arrays.of(
		(source = "message M { int32 a = 1 }", line = 1, column = 25, reason = "'}' is not expected here."),
		(source = "message M {\n  Book a = 1;\n}", line = 2, column = 3, reason = "There is no type 'Book'."),
		(source = "message M { int32 a = 1; int32 a = 2; }", line = 1, column = 36, reason = "'M' has two fields with the same name."),
		(source = "message M { int32 a = 1; int32 b = 1; }", line = 1, column = 36, reason = "'M' has two fields with the same number."),
		(source = "message M { int32 a = 0; }", line = 1, column = 23, reason = "The number of a field is from 1 to 536870911."),
		(source = "message M { optional group A = 1 { } }", line = 1, column = 22, reason = "A group cannot be used. It is written in a way of its own."),
		(source = "service S { rpc A(B) returns (B); } enum B { C = 0; }", line = 1, column = 19, reason = "'B' is no message."),
		(source = "message M {", line = 1, column = 12, reason = "The definitions end too early."),
		(source = "message M { string a = 1; } \"open", line = 1, column = 29, reason = "'\"' is not expected here."),
	)
	testing.each(rows, ((source, line, column, reason)) {
		// The first line of the text begins after the 'syntax' statement.
		shift = @if(line == 1, 19, 0)
		testing.equal(
			testing.raises(() { protobuf.parse("syntax = \"proto3\"; " <> source) }),
			protobuf.#InvalidDefinitions(message = reason, line = line, column = column + shift),
		)
	})
}

what_does_not_fit_stops_the_program = () {
	rows = arrays.of(
		(fields = "string a = 1;", reason = "protobuf.message: 'M.a' is of the type 'string', but the data is an integer."),
		(fields = "int32 b = 1;", reason = "protobuf.message: the message 'M' has no field for 'a'."),
		(fields = "repeated int32 a = 1;", reason = "protobuf.message: 'M.a' is repeated, but the data is an integer."),
	)
	testing.each(rows, ((fields, reason)) { testing.equal(testing.panics(() { message_with(one_int, fields) }), reason) })
	testing.equal(
		testing.panics(() { protobuf.message(one_int, name = "N", registry = protobuf.parse("message M { optional int32 a = 1; }")) }),
		"protobuf.message: there is no message 'N'.",
	)
	source = "syntax = \"proto3\"; enum Color { COLOR_UNSPECIFIED = 0; COLOR_RED = 1; } message M { Color color = 1; }"
	testing.equal(
		testing.panics(() { protobuf.message(@schemas.of((color = color)), name = "M", registry = protobuf.parse(source)) }),
		"protobuf.message: the enumeration 'Color' has no value 'DarkGreen'.",
	)
}

names_that_protocol_buffers_cannot_tell_apart_stop_the_program = () {
	other = @schemas.of((width = schemas.int)) |> schemas.named("Shelf")
	testing.equal(
		testing.panics(() { protobuf.message(@schemas.of((a = shelf(), b = other)), name = "M") }),
		"protobuf.message: two types have the name 'Shelf'. Give one of them another name with 'schemas.named'.",
	)
	// Names are the same if only the way in which their words are parted differs.
	ids = schemas.renamed(@schemas.of((user_id = schemas.int, owner = schemas.int)), (name : String) {
		@if(name == "owner", "userId", name)
	})
	testing.equal(
		testing.panics(() { protobuf.message(ids, name = "M") }),
		"protobuf.message: two members of 'M' have the same name in Protocol Buffers.",
	)
	testing.equal(
		testing.panics(() { protobuf.message(@schemas.of(#HTTPError(), #HttpError()), name = "M") }),
		"protobuf.message: two values of 'M.Value' have the same name in Protocol Buffers.",
	)
}

// Schemas that write what their shapes do not have.
data_outside_the_definitions_is_refused = () {
	paint = schemas.#Schema(shape = color.shape, read = color.read, write = (_) { "Blue" })
	can = protobuf.message(@schemas.of((color = paint)), name = "Can")
	testing.equal(testing.raises(() { protobuf.encode(can, (color = #Red())) }), invalid("$", "'Color' has no value 'Blue'."))
	odd = schemas.#Schema(shape = figure.shape, read = figure.read, write = (_) { "Triangle" })
	testing.equal(
		testing.raises(() { protobuf.encode(protobuf.message(odd, name = "Figure"), #Nothing()) }),
		invalid("$", "'Figure' has no case 'Triangle'."),
	)
}
