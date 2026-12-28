// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Schemas. A schema describes data once: which JSON is accepted, which value of the program it becomes, how the value
// becomes JSON again, and the shape of the data, from which documents and tables follow. It is an ordinary value,
// made by ordinary functions; '@schemas.of' only writes the calls for data with names.
//
//     user = @schemas.of((name = schemas.string, born = schemas.int))
//     someone = schemas.parse(user, "{\"name\": \"Ada\", \"born\": 1815}")     // (name = String, born = Int)

(
	std/collections/arrays,
	maps = (#Map) = std/collections/maps,
	(compare, if, not, show, to_float, to_int) = std/core,
	binary = (Bytes) = std/data/bytes,
	std/data/decimals/decimals,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/regex,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	std/syntax,
	std/system/time/time,
)

(
	of,
	#Schema(..),
	#Issue(..),
	#Invalid(..),
	string,
	int,
	float,
	bool,
	bytes,
	instant,
	duration,
	decimal,
	anything,
	nothing,
	array,
	dictionary,
	optional,
	default,
	one_of,
	transform,
	transform_or_fail,
	check,
	minimum,
	maximum,
	min_length,
	max_length,
	pattern,
	min_items,
	max_items,
	describe,
	format,
	keyword,
	named,
	renamed,
	camel_case,
	lazy,
	#Fields(..),
	member,
	record,
	tuple,
	#Variant(..),
	variant,
	tagged,
	union,
	as_case,
	validate,
	decode,
	parse,
	encode,
	stringify,
	report,
	json_schema,
	json_schemas,
	plain,
	members,
	is_nothing,
	is_small,
	notes,
	omissible,
	shape_name,
	from_text,
	to_text,
	Shape,
	#Anything(..),
	#Boolean(..),
	#Integer(..),
	#Number(..),
	#Text(..),
	#Sequence(..),
	#Dictionary(..),
	#Nullable(..),
	#Object(..),
	#Tuple(..),
	#Choice(..),
	#Union(..),
	#Named(..),
	#Lazy(..),
	#Noted(..),
	Note,
	#Description(..),
	#Minimum(..),
	#Maximum(..),
	#MinLength(..),
	#MaxLength(..),
	#Pattern(..),
	#MinItems(..),
	#MaxItems(..),
	#Format(..),
	#Default(..),
	#Accepts(..),
	#Keyword(..),
)

--- csharp pure
// The number of characters, as JSON Schema counts them: a pair of surrogates is one.
public static long Characters(string text)
{
    long count = 0;
    foreach (var _ in text.EnumerateRunes()) count++;
    return count;
}

--- i
// ---- Shapes: what a schema describes, as data ----

#Anything = ()
#Boolean = ()
#Integer = ()
#Number = ()
#Text = ()
#Sequence = (Shape)
#Dictionary = (Shape)
#Nullable = (Shape)
#Object = (Array[(String, Shape)])
#Tuple = (Array[Shape])
#Choice = (Array[Json])
#Union = (Array[(String, Shape)])
#Named = (String, String, Shape)
#Lazy = (() -> Shape)
#Noted = (Shape, Note)

Shape =
	#Anything | #Boolean | #Integer | #Number | #Text | #Sequence | #Dictionary | #Nullable | #Object | #Tuple |
	#Choice | #Union | #Named | #Lazy | #Noted

#Description = (String)
#Minimum = (Json)
#Maximum = (Json)
#MinLength = (Int)
#MaxLength = (Int)
#Pattern = (String)
#MinItems = (Int)
#MaxItems = (Int)
#Format = (String)
#Default = (Json)
// What a function decides, which no document can say.
#Accepts = ((Json) -> Bool)
#Keyword = (String, Json)

Note =
	#Description | #Minimum | #Maximum | #MinLength | #MaxLength | #Pattern | #MinItems | #MaxItems | #Format |
	#Default | #Accepts | #Keyword

// ---- Schemas ----

// One thing that is wrong with a value, at a place such as '$.users[0].name'.
#Issue = (path = String, message = String)

// A value that a schema does not accept, with everything that is wrong with it.
#Invalid = (issues = Array[#Issue])

// 'read' takes a value, and 'write' is its reverse. The place of an issue starts at that value, and what reads a value
// that contains it says where that is.
#Schema = [A](
	shape = Shape,
	read  = (Json) -> Result[A, Array[#Issue]],
	write = (A) -> Json,
)

string = #Schema(
	shape = #Text(),
	read = (value : Json) -> Result[String, Array[#Issue]] {
		value |> (text : String) { #Ok(text) } & (_) { mismatch(value, "a string") }
	},
	write = (text : String) -> Json { text },
)

int = #Schema(
	shape = #Integer(),
	read = (value : Json) -> Result[Int, Array[#Issue]] {
		value
		|> (number : Int) { #Ok(number) }
		 & (number : Float) { whole(number) }
		 & (_) { mismatch(value, "an integer") }
	},
	write = (number : Int) -> Json { number },
)

float = #Schema(
	shape = #Number(),
	read = (value : Json) -> Result[Float, Array[#Issue]] {
		value
		|> (number : Float) { #Ok(number) }
		 & (number : Int) { #Ok(to_float(number)) }
		 & (_) { mismatch(value, "a number") }
	},
	write = (number : Float) -> Json { number },
)

bool = #Schema(
	shape = #Boolean(),
	read = (value : Json) -> Result[Bool, Array[#Issue]] {
		value |> (flag : Bool) { #Ok(flag) } & (_) { mismatch(value, "a boolean") }
	},
	write = (flag : Bool) -> Json { flag },
)

// Bytes, which JSON writes in Base64.
bytes = #Schema(
	shape = #Noted(#Text(), #Format("byte")),
	read = (value : Json) -> Result[Bytes, Array[#Issue]] {
		value
		|> (text : String) {
			encoding.from_base64(text)
			|> (#Some(found)) { #Ok(found) }
			 & (#None()) { failed("Expected bytes in Base64.") }
		}
		 & (_) { mismatch(value, "a string") }
	},
	write = (data : Bytes) -> Json { encoding.to_base64(data) },
)

// Any JSON, as it is.
anything = #Schema(
	shape = #Anything(),
	read  = (value : Json) -> Result[Json, Array[#Issue]] { #Ok(value) },
	write = (value : Json) -> Json { value },
)

// An array whose elements the given schema accepts.
array = [A](element : #Schema[A]) -> #Schema[Array[A]] {
	#Schema(
		shape = #Sequence(element.shape),
		read = (value : Json) -> Result[Array[A], Array[#Issue]] {
			value
			|> (items : Array[Json]) {
				every(arrays.map_indexed(items, (index : Int, item : Json) -> Result[A, Array[#Issue]] {
					read = element.read(item)
					read |> (#Ok(_)) { read } & (#Error(issues)) { #Error(moved(issues, element_of(show(index)))) }
				}))
			}
			 & (_) { mismatch(value, "an array") }
		},
		write = (values : Array[A]) -> Json { arrays.map(values, (item : A) -> Json { element.write(item) }) },
	)
}

// An object with any names, each of whose members the given schema accepts.
dictionary = [A](member : #Schema[A]) -> #Schema[#Map[String, A]] {
	#Schema(
		shape = #Dictionary(member.shape),
		read = (value : Json) -> Result[#Map[String, A], Array[#Issue]] {
			value
			|> (members : #Map[String, Json]) {
				read = arrays.map(maps.to_array(members), (pair : (String, Json)) -> Result[(String, A), Array[#Issue]] {
					member.read(pair.1)
					|> (#Ok(found)) { #Ok((pair.0, found)) }
					 & (#Error(issues)) { #Error(moved(issues, member_of(pair.0))) }
				})
				results.map(every(read), (pairs : Array[(String, A)]) -> #Map[String, A] { maps.from_array(pairs) })
			}
			 & (_) { mismatch(value, "an object") }
		},
		write = (values : #Map[String, A]) -> Json { maps.map(values, (item : A) -> Json { member.write(item) }) },
	)
}

// A value that can be absent. 'null' and a member that is not there are '#None'.
optional = [A](schema : #Schema[A]) -> #Schema[Option[A]] {
	#Schema(
		shape = #Nullable(schema.shape),
		read = (value : Json) -> Result[Option[A], Array[#Issue]] {
			value
			|> (#Null()) { #Ok(#None()) }
			 & (_) { results.map(schema.read(value), (found : A) -> Option[A] { #Some(found) }) }
		},
		write = (option : Option[A]) -> Json {
			option |> (#Some(found)) { schema.write(found) } & (#None()) { #Null() }
		},
	)
}

// The given value where the data has none: for 'null' and for a member that is not there.
default = [A](schema : #Schema[A], value : A) -> #Schema[A] {
	#Schema(
		shape = #Noted(schema.shape, #Default(schema.write(value))),
		read = (found : Json) -> Result[A, Array[#Issue]] {
			found |> (#Null()) { #Ok(value) } & (_) { schema.read(found) }
		},
		write = schema.write,
	)
}

// One of the given strings or numbers. 'schemas.one_of("GET", "POST")' is a '#Schema["GET" | "POST"]'.
one_of = [A](..values : A) -> #Schema[A] {
	known = arrays.of(..values)
	choices = arrays.map(known, (value : A) -> Json { literal(value) })
	#Schema(
		shape = #Choice(choices),
		read = (value : Json) -> Result[A, Array[#Issue]] {
			arrays.find_index(choices, (choice : Json) -> Bool { choice == value })
			|> (#Some(index)) { #Ok(arrays.at(known, index)) }
			 & (#None()) {
				expected = arrays.map(choices, (choice : Json) -> String { json.stringify(choice) }) |> strings.join(", ")
				failed("Expected one of " <> expected <> ".")
			 }
		},
		write = (value : A) -> Json { literal(value) },
	)
}

// The same JSON as another type. 'to' makes the value of the program, and 'from' is its reverse.
transform = [A, B](schema : #Schema[A], to : (A) -> B, from : (B) -> A) -> #Schema[B] {
	#Schema(
		shape = schema.shape,
		read  = (value : Json) -> Result[B, Array[#Issue]] { results.map(schema.read(value), to) },
		write = (value : B) -> Json { schema.write(from(value)) },
	)
}

// As 'transform', but 'to' can refuse a value and say why.
transform_or_fail = [A, B](schema : #Schema[A], to : (A) -> Result[B, String], from : (B) -> A) -> #Schema[B] {
	judged(#Schema(
		shape = schema.shape,
		read = (value : Json) -> Result[B, Array[#Issue]] {
			schema.read(value)
			|> (#Ok(found)) {
				to(found) |> (#Ok(made)) { #Ok(made) } & (#Error(message)) { failed(message) }
			}
			 & (#Error(issues)) { #Error(issues) }
		},
		write = (value : B) -> Json { schema.write(from(value)) },
	))
}

// Only the values that 'accepts' accepts. The message says what is expected.
check = [A](schema : #Schema[A], accepts : (A) -> Bool, message : String) -> #Schema[A] {
	judged(refined(schema, accepts, message))
}

refined = [A](schema : #Schema[A], accepts : (A) -> Bool, message : String) -> #Schema[A] {
	#Schema(
		shape = schema.shape,
		read = (value : Json) -> Result[A, Array[#Issue]] {
			read = schema.read(value)
			read |> (#Ok(found)) { @if(accepts(found), read, failed(message)) } & (#Error(_)) { read }
		},
		write = schema.write,
	)
}

// At least the bound, by the order of 'compare'.
minimum = [A](schema : #Schema[A & Data], bound : A & Data) -> #Schema[A & Data] {
	accepts = (value : A & Data) -> Bool { compare(value, bound) >= 0 }
	constrained(schema, #Minimum(schema.write(bound)), accepts, "Expected at least " <> show(bound) <> ".")
}

// At most the bound.
maximum = [A](schema : #Schema[A & Data], bound : A & Data) -> #Schema[A & Data] {
	accepts = (value : A & Data) -> Bool { compare(value, bound) <= 0 }
	constrained(schema, #Maximum(schema.write(bound)), accepts, "Expected at most " <> show(bound) <> ".")
}

// A string of at least this many characters.
min_length = (schema : #Schema[String], length : Int) -> #Schema[String] {
	accepts = (text : String) -> Bool { characters(text) >= length }
	constrained(schema, #MinLength(length), accepts, "Expected at least " <> counted(length, "character") <> ".")
}

// A string of at most this many characters.
max_length = (schema : #Schema[String], length : Int) -> #Schema[String] {
	accepts = (text : String) -> Bool { characters(text) <= length }
	constrained(schema, #MaxLength(length), accepts, "Expected at most " <> counted(length, "character") <> ".")
}

// A string that the regular expression matches. Write '^' and '$' to match all of it.
pattern = (schema : #Schema[String], expression : String) -> #Schema[String] {
	accepts = (text : String) -> Bool { regex.is_match(text, expression) }
	constrained(schema, #Pattern(expression), accepts, "Expected a string that matches " <> expression <> ".")
}

// An array of at least this many elements.
min_items = [A](schema : #Schema[Array[A]], count : Int) -> #Schema[Array[A]] {
	accepts = (items : Array[A]) -> Bool { arrays.length(items) >= count }
	constrained(schema, #MinItems(count), accepts, "Expected at least " <> counted(count, "element") <> ".")
}

// An array of at most this many elements.
max_items = [A](schema : #Schema[Array[A]], count : Int) -> #Schema[Array[A]] {
	accepts = (items : Array[A]) -> Bool { arrays.length(items) <= count }
	constrained(schema, #MaxItems(count), accepts, "Expected at most " <> counted(count, "element") <> ".")
}

// What the data means, for its documentation.
describe = [A](schema : #Schema[A], description : String) -> #Schema[A] { noted(schema, #Description(description)) }

// The name of a format of JSON Schema, such as "email" or "uuid", for the documentation. It checks nothing.
format = [A](schema : #Schema[A], name : String) -> #Schema[A] { noted(schema, #Format(name)) }

// An instant of 'std/system/time', as a text of ISO 8601.
instant = string
	|> format("date-time")
	|> transform_or_fail(
		(text : String) {
			time.parse(text)
			|> (#Some(found)) { #Ok(found) }
			 & (#None()) { #Error("Expected a date and time, such as 2026-12-24T18:30:00Z.") }
		},
		(moment : time.#Instant) -> String { time.format(moment) },
	)

// A duration of 'std/system/time', as a number of milliseconds.
duration = int
	|> transform(
		(count : Int) -> time.#Duration { time.#Duration(milliseconds = count) },
		(length : time.#Duration) -> Int { length.milliseconds },
	)

// A decimal of 'std/data/decimals', as a text, which keeps the digits that a number of JSON would lose.
decimal = string
	|> format("decimal")
	|> transform_or_fail(
		(text : String) {
			decimals.parse(text)
			|> (#Some(found)) { #Ok(found) }
			 & (#None()) { #Error("Expected a decimal number, such as \"12.50\".") }
		},
		(number : decimals.#Decimal) -> String { decimals.to_text(number) },
	)

// Any other member of the JSON Schema of the data, such as "examples", "title", or one that a protocol defines. It checks
// nothing.
keyword = [A](schema : #Schema[A], name : String, value : Json) -> #Schema[A] { noted(schema, #Keyword(name, value)) }

// The name of the data in documents. A nominal type has the name of its constructor. 'identity' tells apart two kinds
// of data that have the same name, such as types of two modules; a document numbers the later one.
named = [A](schema : #Schema[A], name : String, identity : String = name) -> #Schema[A] {
	#Schema(shape = #Named(name, identity, schema.shape), read = schema.read, write = schema.write)
}

// A schema that is made when it is used, so that the schema of recursive data can refer to itself:
// 'tree = () { @schemas.of(#Tree(children = schemas.array(schemas.lazy(tree)))) }'.
lazy = [A](schema : () -> #Schema[A]) -> #Schema[A] {
	#Schema(
		shape = #Lazy(() -> Shape { schema().shape }),
		read  = (value : Json) -> Result[A, Array[#Issue]] { schema().read(value) },
		write = (value : A) -> Json { schema().write(value) },
	)
}

// The same record, or cases, with other names for the members in JSON, which 'rename' makes of the names here. It is for
// data of others, such as that of a service that writes "createdAt":
//
//     event = @schemas.of((created_at = schemas.string)) |> schemas.renamed(schemas.camel_case)
//
// It does not change the members of these members, which have schemas of their own.
renamed = [A](schema : #Schema[A], rename : (String) -> String) -> #Schema[A] {
	(shape, names) = other_names(schema.shape, rename)
	there = maps.from_array(names)
	here = maps.from_array(arrays.map(names, (pair : (String, String)) -> (String, String) { (pair.1, pair.0) }))
	@if(
		maps.size(there) == maps.size(here),
		(),
		panic("schemas.renamed: two members have the same name in JSON."),
	)
	with_names = (value : Json, names : #Map[String, String], others : (String) -> Bool) -> Json {
		value
		|> (members : #Map[String, Json]) -> Json {
			arrays.choose(maps.to_array(members), (member : (String, Json)) -> Option[(String, Json)] {
				maps.get(names, member.0)
				|> (#Some(name)) { #Some((name, member.1)) }
				 & (#None()) { @if(others(member.0), #Some(member), #None()) }
			})
			|> maps.from_array
		}
		 & (_) -> Json { value }
	}
	// The place of an issue is one in the JSON.
	placed = (issue : #Issue) -> #Issue {
		arrays.find(names, (pair : (String, String)) -> Bool {
			start = "$." <> pair.0
			rest = strings.skip(issue.path, strings.length(start))
			strings.starts_with(issue.path, start) && arrays.contains(arrays.of("", ".", "["), strings.take(rest, 1))
		})
		|> (#Some((own, other))) {
			#Issue(path = member_of(other) <> strings.skip(issue.path, strings.length(own) + 2), message = issue.message)
		}
		 & (#None()) { issue }
	}
	#Schema(
		shape = shape,
		read = (value : Json) -> Result[A, Array[#Issue]] {
			// A name that is only one here is not known there.
			schema.read(with_names(value, here, (name : String) -> Bool { not(maps.contains_key(there, name)) }))
			|> results.map_error((issues : Array[#Issue]) -> Array[#Issue] { arrays.map(issues, placed) })
		},
		write = (value : A) -> Json { with_names(schema.write(value), there, (_ : String) -> Bool { #True() }) },
	)
}

// The shape with other names for its members, and each name with the other one.
other_names = (shape : Shape, rename : (String) -> String) -> (Shape, Array[(String, String)]) {
	both = (members : Array[(String, Shape)]) -> Array[(String, String)] {
		arrays.map(members, (member : (String, Shape)) -> (String, String) { (member.0, rename(member.0)) })
	}
	changed = (members : Array[(String, Shape)]) -> Array[(String, Shape)] {
		arrays.map(members, (member : (String, Shape)) -> (String, Shape) { (rename(member.0), member.1) })
	}
	shape
	|> (#Named(name, identity, inner)) {
		(other, names) = other_names(inner, rename)
		(#Named(name, identity, other), names)
	}
	 & (#Noted(inner, note)) {
		(other, names) = other_names(inner, rename)
		(#Noted(other, note), names)
	 }
	 & (#Object(members)) { (#Object(changed(members)), both(members)) }
	 & (#Union(cases)) {
		others = arrays.map(cases, (case : (String, Shape)) -> (String, Shape) { (case.0, other_names(case.1, rename).0) })
		names = arrays.flat_map(cases, (case : (String, Shape)) -> Array[(String, String)] { other_names(case.1, rename).1 })
		(#Union(others), arrays.distinct(names))
	 }
	 & (_) { panic("schemas.renamed: only a record and cases have members.") }
}

// A name as many write it in JSON: "created_at" is "createdAt".
camel_case = (name : String) -> String {
	parts = strings.split(name, "_")
	first = arrays.at(parts, 0)
	rest = arrays.map(arrays.skip(parts, 1), (part : String) -> String {
		strings.to_upper(strings.take(part, 1)) <> strings.skip(part, 1)
	})
	first <> strings.join(rest, "")
}

// ---- Objects and tuples ----

// The members of an object: their names and shapes, how to read them all, and how to write them. 'read' receives the
// members and the place of a member with a name.
#Fields = [A](
	shapes = Array[(String, Shape)],
	read   = (#Map[String, Json], (String) -> String) -> Result[A, Array[#Issue]],
	write  = (A) -> Array[(String, Json)],
)

// One of the members of an object, with the place of each. It can be absent if its schema is 'optional' or has a
// 'default'.
member = [A](
	members : #Map[String, Json],
	place   : (String) -> String,
	name    : String,
	schema  : #Schema[A],
) -> Result[A, Array[#Issue]] {
	found = maps.get(members, name)
		|> (#Some(value)) { schema.read(value) }
		 & (#None()) { @if(omissible(schema.shape), schema.read(#Null()), failed("This member is required.")) }
	found |> (#Ok(_)) { found } & (#Error(issues)) { #Error(moved(issues, place(name))) }
}

// An object with these members.
record = [A](fields : #Fields[A]) -> #Schema[A] {
	#Schema(
		shape = #Object(fields.shapes),
		read = (value : Json) -> Result[A, Array[#Issue]] {
			value
			|> (members : #Map[String, Json]) { fields.read(members, member_of) }
			 & (_) { mismatch(value, "an object") }
		},
		write = (value : A) -> Json { object_of(fields, value) },
	)
}

// Data of which there is none, such as the body of a request that has none: an empty object.
nothing = record(#Fields(
	shapes = arrays.of(),
	read   = (_ : #Map[String, Json], _ : (String) -> String) -> Result[(), Array[#Issue]] { #Ok(()) },
	write  = (_ : ()) -> Array[(String, Json)] { arrays.of() },
))

// As 'record', for data that JSON writes as an array. The names of the fields are the positions.
tuple = [A](fields : #Fields[A]) -> #Schema[A] {
	count = arrays.length(fields.shapes)
	#Schema(
		shape = #Tuple(arrays.map(fields.shapes, (entry : (String, Shape)) -> Shape { entry.1 })),
		read = (value : Json) -> Result[A, Array[#Issue]] {
			value
			|> (items : Array[Json]) {
				@if(
					arrays.length(items) == count,
					fields.read(positions(items), element_of),
					failed("Expected " <> counted(count, "element") <> ", but found " <> show(arrays.length(items)) <> "."),
				)
			}
			 & (_) { mismatch(value, "an array") }
		},
		write = (value : A) -> Json {
			arrays.map(fields.write(value), (entry : (String, Json)) -> Json { entry.1 })
		},
	)
}

// ---- Unions ----

// One case of a union, with the name that the data gives it.
#Variant = [A](
	name   = String,
	shapes = Array[(String, Shape)],
	read   = (#Map[String, Json]) -> Result[A, Array[#Issue]],
)

// The case with this name and these members.
variant = [A](name : String, fields : #Fields[A]) -> #Variant[A] {
	#Variant(
		name   = name,
		shapes = fields.shapes,
		read   = (members : #Map[String, Json]) -> Result[A, Array[#Issue]] { fields.read(members, member_of) },
	)
}

// How a case is written: its name if it has no members, and otherwise an object whose member '$type' is the name.
tagged = [A](name : String, fields : #Fields[A], value : A) -> Json {
	@if(arrays.is_empty(fields.shapes), name, maps.insert(object_of(fields, value), "$type", name))
}

// Data that is one of several cases. 'write' matches on the value and calls 'tagged' for its case.
union = [A](..variants : #Variant[A], write = write : (A) -> Json) -> #Schema[A] {
	known = arrays.of(..variants)
	names = arrays.map(known, (entry : #Variant[A]) -> String { entry.name }) |> strings.join(", ")
	select = (name : String, members : #Map[String, Json]) -> Result[A, Array[#Issue]] {
		arrays.find(known, (entry : #Variant[A]) -> Bool { entry.name == name })
		|> (#Some(entry)) { entry.read(members) }
		 & (#None()) { failed("Expected one of " <> names <> ", but found " <> name <> ".") }
	}
	#Schema(
		shape = #Union(arrays.map(known, (entry : #Variant[A]) -> (String, Shape) {
			(entry.name, #Object(entry.shapes))
		})),
		read = (value : Json) -> Result[A, Array[#Issue]] {
			value
			|> (name : String) { select(name, maps.empty()) }
			 & (members : #Map[String, Json]) {
				maps.get(members, "$type")
				|> (#Some(name : String)) { select(name, members) }
				 & (_) { failed("Expected a member '$type' that is one of " <> names <> ".") }
			 }
			 & (_) { mismatch(value, "a string or an object") }
		},
		write = write,
	)
}

// The schema of a value of a nominal type as one of several cases: what it writes has the member '$type', as a union of
// it and others writes it, or is its name if it has no members. So a case can be added later without changing how this
// one is written, which 'std/rpc' does with the errors of a procedure. It also reads what has no '$type'. Another schema,
// such as one of cases already, is returned as it is.
as_case = [A](schema : #Schema[A]) -> #Schema[A] {
	name = shape_name(schema.shape)
	is_record = plain(schema.shape) |> (#Object(_)) { #True() } & (_) { #False() }
	@if(
		name == "" || not(is_record),
		schema,
		#Schema(
			shape = case_shape(schema.shape),
			read = (document : Json) -> Result[A, Array[#Issue]] {
				document
				|> (text : String) { @if(text == name, schema.read(object()), failed("Expected " <> name <> ", but found " <> text <> ".")) }
				 & (found : #Map[String, Json]) {
					maps.get(found, "$type")
					|> (#Some(other) ? other != name) { failed("Expected a member '$type' that is " <> name <> ".") }
					 & (_) { schema.read(found) }
				 }
				 & (_) { schema.read(document) }
			},
			write = (value : A) -> Json {
				schema.write(value)
				|> (written : #Map[String, Json]) { @if(maps.is_empty(written), name, maps.insert(written, "$type", name)) }
				 & (other) { other }
			},
		),
	)
}

// The shape of a record as that of a union of one case, under the name that it has.
case_shape = (shape : Shape) -> Shape {
	shape
	|> (#Noted(inner, note)) -> Shape { #Noted(case_shape(inner), note) }
	 & (#Named(name, identity, inner)) -> Shape {
		plain(inner)
		|> (#Object(found)) -> Shape { #Named(name, identity <> "$type", #Union(arrays.of((name, #Object(found))))) }
		 & (_) -> Shape { shape }
	 }
	 & (_) -> Shape { shape }
}

// ---- Using a schema ----

// The value that the JSON describes, or everything that is wrong with it.
validate = [A](schema : #Schema[A], value : Json) -> Result[A, Array[#Issue]] { schema.read(value) }

// The value that the JSON describes. What is wrong with it is raised.
decode = [A](schema : #Schema[A], value : Json) -> A {
	validate(schema, value)
	|> (#Ok(found)) { found }
	 & (#Error(issues)) { raise(#Invalid(issues = issues)) }
}

// The value that a text describes. Text that is not JSON, and JSON that the schema does not accept, are raised.
parse = [A](schema : #Schema[A], text : String) -> A { decode(schema, json.parse(text)) }

// The JSON of a value.
encode = [A](schema : #Schema[A], value : A) -> Json { schema.write(value) }

// The text of the JSON of a value. See 'json.stringify' for 'indent'.
stringify = [A](schema : #Schema[A], value : A, indent : String = "") -> String {
	json.stringify(schema.write(value), indent)
}

// The issues as lines of text, such as '$.born: Expected an integer, but found a string.'.
report = (issues : Array[#Issue]) -> String {
	arrays.map(issues, (issue : #Issue) -> String { issue.path <> ": " <> issue.message }) |> strings.join("\n")
}

// ---- JSON Schema ----

// The shape of the data as a JSON Schema (2020-12). Named data is defined once, under '$defs'.
json_schema = [A](schema : #Schema[A]) -> Json {
	(body, state) = document(schema.shape, (prefix = "#/$defs/", definitions = maps.empty(), keys = maps.empty()))
	@if(maps.is_empty(state.definitions), body, maps.insert(body, "$defs", state.definitions))
}

// The JSON Schemas of several shapes, which refer to named data as 'prefix' and a key, and the definitions of those
// keys. A document of another kind, such as OpenAPI, keeps them where 'prefix' says.
json_schemas = (shapes : Array[Shape], prefix : String) -> (Array[Json], #Map[String, Json]) {
	(found, state) = documents(shapes, (prefix = prefix, definitions = maps.empty(), keys = maps.empty()))
	(found, state.definitions)
}

// Where definitions are referred to, the definitions that a document needs so far, and the key of each by the identity
// of its data.
Found = (prefix = String, definitions = #Map[String, Json], keys = #Map[String, String])

// The schema of a shape, and the definitions that it and the earlier ones need.
document = (shape : Shape, found : Found) -> (#Map[String, Json], Found) {
	shape
	|> (#Anything()) { (object(), found) }
	 & (#Boolean()) { (typed("boolean"), found) }
	 & (#Integer()) { (typed("integer"), found) }
	 & (#Number()) { (typed("number"), found) }
	 & (#Text()) { (typed("string"), found) }
	 & (#Sequence(element)) {
		(inner, more) = document(element, found)
		(maps.insert(typed("array"), "items", inner), more)
	 }
	 & (#Dictionary(member)) {
		(inner, more) = document(member, found)
		(maps.insert(typed("object"), "additionalProperties", inner), more)
	 }
	 & (#Nullable(inner)) {
		(written, more) = document(inner, found)
		(object(("anyOf", arrays.of(written, typed("null")))), more)
	 }
	 & (#Object(members)) { object_schema(members, found) }
	 & (#Tuple(items)) {
		(written, more) = documents(items, found)
		count = arrays.length(items)
		body = object(("type", "array"), ("prefixItems", written), ("items", #False()), ("minItems", count))
		(body, more)
	 }
	 & (#Choice(values)) { (object(("enum", values)), found) }
	 & (#Union(cases) ? arrays.length(cases) == 1) { case_schema(arrays.at(cases, 0).0, arrays.at(cases, 0).1, found) }
	 & (#Union(cases)) {
		(written, more) = arrays.fold(
			cases,
			(arrays.of(), found),
			(state : (Array[Json], Found), entry : (String, Shape)) -> (Array[Json], Found) {
				(body, after) = case_schema(entry.0, entry.1, state.1)
				(arrays.append(state.0, arrays.of(body)), after)
			},
		)
		(object(("oneOf", written)), more)
	 }
	 & (#Named(name, identity, inner)) {
		maps.get(found.keys, identity)
		|> (#Some(key)) { (reference(found.prefix, key), found) }
		 & (#None()) { define(free_key(name, found.definitions), identity, inner, found) }
	 }
	 & (#Lazy(later)) { document(later(), found) }
	 & (#Noted(inner, note)) {
		(body, more) = document(inner, found)
		(documented(note) |> (#Some(member)) { maps.insert(body, member.0, member.1) } & (#None()) { body }, more)
	 }
}

reference = (prefix : String, key : String) -> #Map[String, Json] { object(("$ref", prefix <> key)) }

// The name, or the name with the first number that no other data has.
free_key = (name : String, definitions : #Map[String, Json], number : Int = 1) -> String {
	key = @if(number == 1, name, name <> show(number))
	@if(maps.contains_key(definitions, key), free_key(name, definitions, number + 1), key)
}

// The key is taken before the definition is made, so that data can refer to itself.
define = (key : String, identity : String, shape : Shape, found : Found) -> (#Map[String, Json], Found) {
	taken = (
		prefix      = found.prefix,
		definitions = maps.insert(found.definitions, key, object()),
		keys        = maps.insert(found.keys, identity, key),
	)
	(body, more) = document(shape, taken)
	completed = (prefix = more.prefix, definitions = maps.insert(more.definitions, key, body), keys = more.keys)
	(reference(found.prefix, key), completed)
}

documents = (shapes : Array[Shape], found : Found) -> (Array[Json], Found) {
	arrays.fold(
		shapes,
		(arrays.of(), found),
		(state : (Array[Json], Found), shape : Shape) -> (Array[Json], Found) {
			(body, more) = document(shape, state.1)
			(arrays.append(state.0, arrays.of(body)), more)
		},
	)
}

object_schema = (members : Array[(String, Shape)], found : Found) -> (#Map[String, Json], Found) {
	(written, more) = documents(arrays.map(members, (entry : (String, Shape)) -> Shape { entry.1 }), found)
	names = arrays.map(members, (entry : (String, Shape)) -> String { entry.0 })
	required = arrays.filter(members, (entry : (String, Shape)) -> Bool { not(omissible(entry.1)) })
	body = object(
		("type", "object"),
		("properties", maps.from_array(arrays.zip(names, written))),
		("required", arrays.map(required, (entry : (String, Shape)) -> Json { entry.0 })),
	)
	(body, more)
}

case_schema = (name : String, shape : Shape, found : Found) -> (#Map[String, Json], Found) {
	shape
	|> (#Object(members)) {
		@if(
			arrays.is_empty(members),
			(object(("const", name)), found),
			object_schema(arrays.append(arrays.of(("$type", #Choice(arrays.of(name)))), members), found),
		)
	}
	 & (_) { document(shape, found) }
}

// What a document says of a note, if it can say it.
documented : (Note) -> Option[(String, Json)] =
	  (#Description(text)) { #Some(("description", text)) }
	& (#Minimum(bound)) { #Some(("minimum", bound)) }
	& (#Maximum(bound)) { #Some(("maximum", bound)) }
	& (#MinLength(length)) { #Some(("minLength", length)) }
	& (#MaxLength(length)) { #Some(("maxLength", length)) }
	& (#Pattern(expression)) { #Some(("pattern", expression)) }
	& (#MinItems(count)) { #Some(("minItems", count)) }
	& (#MaxItems(count)) { #Some(("maxItems", count)) }
	& (#Format(name)) { #Some(("format", name)) }
	& (#Default(value)) { #Some(("default", value)) }
	& (#Accepts(_)) { #None() }
	& (#Keyword(name, value)) { #Some((name, value)) }

object = (..members : (String, Json)) -> #Map[String, Json] { maps.from_array(arrays.of(..members)) }

typed = (name : String) -> #Map[String, Json] { object(("type", name)) }

// ---- Text ----

// The shape without its name and its constraints.
plain = (shape : Shape) -> Shape {
	shape
	|> (#Named(_, _, inner)) { plain(inner) }
	 & (#Noted(inner, _)) { plain(inner) }
	 & (_) { shape }
}

// The name of the data, or an empty text if it has none.
shape_name = (shape : Shape) -> String {
	shape |> (#Named(name, _, _)) { name } & (#Noted(inner, _)) { shape_name(inner) } & (_) { "" }
}

// The members of a record, and '#None' for a shape that is not one.
members = (shape : Shape) -> Option[Array[(String, Shape)]] {
	plain(shape) |> (#Object(found)) { #Some(found) } & (_) { #None() }
}

// The notes of a shape, of which the outermost come first.
notes = (shape : Shape) -> Array[Note] {
	shape
	|> (#Noted(inner, note)) { arrays.append(arrays.of(note), notes(inner)) }
	 & (#Named(_, _, inner)) { notes(inner) }
	 & (_) { arrays.of() }
}

// Whether the shape is that of an integer whose bounds say that it has 32 bits.
is_small = (shape : Shape) -> Bool {
	found = notes(shape)
	least = arrays.exists(found, (#Minimum(bound : Int)) -> Bool { bound >= -2147483648 } & (_) -> Bool { #False() })
	most = arrays.exists(found, (#Maximum(bound : Int)) -> Bool { bound <= 2147483647 } & (_) -> Bool { #False() })
	plain(shape) |> (#Integer()) { least && most } & (_) { #False() }
}

// Whether the shape is that of 'nothing', which has no data.
is_nothing = (shape : Shape) -> Bool {
	members(shape) |> (#Some(found)) { arrays.is_empty(found) } & (#None()) { #False() }
}

// The JSON that a text stands for where the data has this shape, such as a variable of the environment or a parameter
// of a request. A sequence is written with commas, and data of other shapes as JSON. A text that does not fit stays a
// string, so that the schema says what it expected.
from_text = (shape : Shape, text : String) -> Json {
	plain(shape)
	|> (#Text()) { text }
	 & (#Boolean()) {
		text |> ("true") { #True() } & ("false") { #False() } & (_) { text }
	 }
	 & (#Integer()) { integer_text(text) }
	 & (#Number()) {
		strings.parse_float(text) |> (#Some(number)) { number } & (#None()) { text }
	 }
	 & (#Choice(values)) { @if(arrays.contains(values, text), text, integer_text(text)) }
	 & (#Nullable(inner)) { from_text(inner, text) }
	 & (#Sequence(element)) {
		arrays.map(parts(text), (part : String) -> Json { from_text(element, part) })
	 }
	 & (#Tuple(elements)) {
		arrays.map(
			arrays.indexed(parts(text)),
			(part : (Int, String)) -> Json {
				part.0 < arrays.length(elements)
				|> (#True()) { from_text(arrays.at(elements, part.0), part.1) }
				 & (#False()) { part.1 }
			},
		)
	 }
	 & (_) {
		catch(() { json.parse(text) }) |> (#Ok(found)) { found } & (#Error(_)) { text }
	 }
}

// The text of the JSON of a value, which 'from_text' reads: a string is itself, a sequence has commas, and nothing is an
// empty text.
to_text = (value : Json) -> String {
	value
	|> (text : String) { text }
	 & (items : Array[Json]) { arrays.map(items, to_text) |> strings.join(",") }
	 & (#Null()) { "" }
	 & (other) { json.stringify(other) }
}

integer_text = (text : String) -> Json {
	strings.parse_int(text) |> (#Some(number)) { number } & (#None()) { text }
}

// The values of a sequence, which commas separate.
parts = (text : String) -> Array[String] {
	@if(
		strings.trim(text) == "",
		arrays.of(),
		arrays.map(strings.split(text, ","), (part : String) -> String { strings.trim(part) }),
	)
}

// ---- Helpers ----

failed = (message : String) { #Error(arrays.of(#Issue(path = "$", message = message))) }

// The issues of a value, as those of the value that has it at this place.
moved = (issues : Array[#Issue], place : String) -> Array[#Issue] {
	arrays.map(issues, (issue : #Issue) -> #Issue {
		#Issue(path = place <> strings.skip(issue.path, 1), message = issue.message)
	})
}

counted = (count : Int, unit : String) -> String { show(count) <> " " <> unit <> @if(count == 1, "", "s") }

mismatch = (value : Json, expected : String) {
	failed("Expected " <> expected <> ", but found " <> json.kind(value) <> ".")
}

// The place of a member of an object, and that of an element of an array.
member_of = (name : String) -> String {
	@if(regex.is_match(name, "^[A-Za-z_][A-Za-z0-9_]*$"), "$." <> name, "$[" <> json.stringify(name) <> "]")
}

element_of = (index : String) -> String { "$[" <> index <> "]" }

whole = (number : Float) -> Result[Int, Array[#Issue]] {
	// Converting a number outside the range of Int would stop the program.
	in_range = number >= -9223372036854775808.0 && number < 9223372036854775808.0
	@if(
		in_range && number == to_float(to_int(number)),
		#Ok(to_int(number)),
		failed("Expected an integer, but found " <> show(number) <> "."),
	)
}

// The values of results that all succeeded, or the issues of all that failed.
every = [A](read : Array[Result[A, Array[#Issue]]]) -> Result[Array[A], Array[#Issue]] {
	@if(
		arrays.all(read, (result : Result[A, Array[#Issue]]) -> Bool { result |> (#Ok(_)) { #True() } & (_) { #False() } }),
		#Ok(arrays.map(read, (result : Result[A, Array[#Issue]]) -> A { results.or_panic(result) })),
		#Error(arrays.flat_map(read, (result : Result[A, Array[#Issue]]) -> Array[#Issue] { issues_of(result) })),
	)
}

issues_of = [A](result : Result[A, Array[#Issue]]) -> Array[#Issue] {
	result |> (#Ok(_)) { arrays.of() } & (#Error(issues)) { issues }
}

issues_of_all = (..results : Result[Any, Array[#Issue]]) -> Array[#Issue] {
	arrays.flat_map(arrays.of(..results), (result : Result[Any, Array[#Issue]]) -> Array[#Issue] { issues_of(result) })
}

literal = (value : Any) -> Json {
	value
	|> (text : String) { text }
	 & (number : Int) { number }
	 & (number : Float) { number }
	 & (flag : Bool) { flag }
	 & (_) { panic("schemas.one_of: a choice is a string, a number, or a boolean.") }
}

noted = [A](schema : #Schema[A], note : Note) -> #Schema[A] {
	#Schema(shape = #Noted(schema.shape, note), read = schema.read, write = schema.write)
}

constrained = [A](schema : #Schema[A], note : Note, accepts : (A) -> Bool, message : String) -> #Schema[A] {
	noted(refined(schema, accepts, message), note)
}

// A schema that says of its own shape which values it reads.
judged = [A](schema : #Schema[A]) -> #Schema[A] {
	noted(schema, #Accepts((value : Json) -> Bool { schema.read(value) |> (#Ok(_)) { #True() } & (#Error(_)) { #False() } }))
}

// Whether a member with this shape can be absent.
omissible : (Shape) -> Bool =
	  (#Nullable(_)) { #True() }
	& (#Noted(_, #Default(_))) { #True() }
	& (#Noted(inner, _)) { omissible(inner) }
	& (#Named(_, _, inner)) { omissible(inner) }
	& (#Lazy(later)) { omissible(later()) }
	& (_) { #False() }

// Whether a member with this shape is left out when its value is 'null'.
nullable : (Shape) -> Bool =
	  (#Nullable(_)) { #True() }
	& (#Noted(inner, _)) { nullable(inner) }
	& (#Named(_, _, inner)) { nullable(inner) }
	& (#Lazy(later)) { nullable(later()) }
	& (_) { #False() }

// The object with the members of a value. An absent value has no member.
object_of = [A](fields : #Fields[A], value : A) -> #Map[String, Json] {
	written = arrays.filter(
		arrays.zip(fields.shapes, fields.write(value)),
		(pair : ((String, Shape), (String, Json))) -> Bool { not(nullable(pair.0.1) && pair.1.1 == #Null()) },
	)
	maps.from_array(arrays.map(written, (pair : ((String, Shape), (String, Json))) -> (String, Json) { pair.1 }))
}

positions = (items : Array[Json]) -> #Map[String, Json] {
	maps.from_array(arrays.map_indexed(items, (index : Int, item : Json) -> (String, Json) { (show(index), item) }))
}

// ---- The macro ----

// '@schemas.of' writes a schema for what it receives:
// - '(name = s, ...)': an object, as a set with these labels;
// - '(s, t)': a tuple, which JSON writes as an array;
// - '#User(name = s, ...)': an object, as a value of the nominal type '#User';
// - '#Circle(radius = s), #Square(side = t)': a union of nominal types, told apart by the member '$type'.
//
// '@schemas.of[#User]()' writes the schemas as well, which follow from the definition of the type. A key can have another
// one: '@schemas.of[#User](name = schemas.string |> schemas.min_length(1))'.
of = (..written : #Syntax, .. = labeled : #Syntax) -> #Syntax {
	cases = arrays.of(..written)
	keys = maps.of(..labeled)
	is_single = arrays.length(cases) == 1
	cases
	|> (_ ? is_single && arrays.at(cases, 0).0 == "Type") { type_syntax(arrays.at(cases, 0), arrays.of(), keys) }
	 & (_ ? not(maps.is_empty(keys))) { syntax.error(usage) }
	 & (_) { @if(is_single, one(arrays.at(cases, 0)), several(cases)) }
}

one = (written : #Syntax) -> #Syntax {
	body = syntax.unbraced(written)
	body
	|> (#Syntax("Set", _, _)) {
		@if(
			is_labeled(body),
			object_syntax(syntax.fields(body), (values : Array[(String, #Syntax)]) -> #Syntax { syntax.labeled(values) }),
			@if(
				is_positional(body),
				tuple_syntax(syntax.elements(body), (values : Array[#Syntax]) -> #Syntax { syntax.set(values) }),
				syntax.error(usage),
			),
		)
	}
	 & (#Syntax("Call", _, _)) {
		constructor_of(body) |> (#Some(constructor)) { nominal_syntax(constructor) } & (#None()) { syntax.error(usage) }
	 }
	 // What is wrong with a part of a type has been said already.
	 & (#Syntax("Error", _, _)) { body }
	 & (_) { syntax.error(usage) }
}

usage = "'@schemas.of' takes a type, as in '@schemas.of[#User]()', a set such as '(name = schemas.string)', or constructors such as '#User(name = schemas.string)'."

// Whether every item of a set has a label. A set without items has.
is_labeled = (set : #Syntax) -> Bool {
	items = arrays.at(set.2, 0).2
	arrays.all(items, (item : #Syntax) -> Bool { item.0 == "Field" })
}

// Whether every item of a set has its place only.
is_positional = (set : #Syntax) -> Bool {
	items = arrays.at(set.2, 0).2
	arrays.all(items, (item : #Syntax) -> Bool { item.0 == "Elem" })
}

// The name of the constructor that a call calls, and the set of its arguments, if it is a call of a constructor whose
// arguments either all have labels or all have none.
constructor_of = (call : #Syntax) -> Option[(name = String, set = #Syntax)] {
	call
	|> (#Syntax("Call", _, _)) {
		callee = arrays.at(call.2, 0)
		name = callee
			|> (#Syntax("Var", name, _)) { name }
			 & (#Syntax("Get", _, _)) {
				arrays.at(callee.2, 0)
				|> (#Syntax("Var", module, _)) { syntax.spelling(module) <> "." <> arrays.at(callee.2, 1).1 }
				 & (_) { "" }
			 }
			 & (_) { "" }
		set = arrays.at(call.2, 1)
		@if(strings.contains(name, "#") && { is_labeled(set) || is_positional(set) }, #Some((name = name, set = set)), #None())
	}
	 & (_) { #None() }
}

// The name that the data gives a case: the name of the constructor, without '#' and its module.
tag_of = (name : String) -> String { arrays.at(strings.split(syntax.spelling(name), "#"), 1) }

// The members of a case: the labels, or for positions "value", or "0", "1", and so on.
members_of = (set : #Syntax) -> (labeled = Bool, members = Array[(String, #Syntax)]) {
	@if(
		is_labeled(set),
		(labeled = #True(), members = syntax.fields(set)),
		(labeled = #False(), members = numbered(syntax.elements(set))),
	)
}

numbered = (values : Array[#Syntax]) -> Array[(String, #Syntax)] {
	arrays.map_indexed(values, (index : Int, value : #Syntax) -> (String, #Syntax) {
		(@if(arrays.length(values) == 1, "value", show(index)), value)
	})
}

// The '#Fields' of these members. 'make' writes the value from those of its members, and 'reach' a member of the value:
//
//     {
//         schema0 = schemas.string
//         schema1 = schemas.int
//         #Fields(
//             shapes = arrays.of(("name", schema0.shape), ("born", schema1.shape)),
//             read = (members, place) {
//                 read0 = member(members, place, "name", schema0)
//                 read1 = member(members, place, "born", schema1)
//                 (read0, read1) |> (#Ok(x0), #Ok(x1)) { #Ok((name = x0, born = x1)) } & (_, _) { #Error(issues_of_all(read0, read1)) }
//             },
//             write = (value) { arrays.of(("name", schema0.write(value.name)), ("born", schema1.write(value.born))) },
//         )
//     }
fields_syntax = (
	members : Array[(String, #Syntax)],
	make    : (Array[#Syntax]) -> #Syntax,
	reach   : (#Syntax, Int) -> #Syntax,
) -> #Syntax {
	each = [A](make : (Int, String) -> A) -> Array[A] {
		arrays.map_indexed(members, (index : Int, member : (String, #Syntax)) -> A { make(index, member.0) })
	}
	names = (prefix : String) -> Array[#Syntax] {
		each((index : Int, _ : String) -> #Syntax { syntax.fresh(prefix <> show(index)) })
	}
	schemas = names("schema")
	results = names("read")
	values = names("x")
	given = syntax.fresh("members")
	place = syntax.fresh("place")
	value = syntax.fresh("value")
	shapes = each((index : Int, name : String) -> #Syntax {
		syntax.set(arrays.of(syntax.text(name), syntax.get(arrays.at(schemas, index), "shape")))
	})
	read = each((index : Int, name : String) -> (#Syntax, #Syntax) {
		(arrays.at(results, index), syntax.call(`member, arrays.of(given, place, syntax.text(name), arrays.at(schemas, index))))
	})
	written = each((index : Int, name : String) -> #Syntax {
		write = syntax.get(arrays.at(schemas, index), "write")
		syntax.set(arrays.of(syntax.text(name), syntax.call(write, arrays.of(reach(value, index)))))
	})
	made = syntax.call(`#Ok, arrays.of(make(values)))
	accepted = arrays.map(values, (value : #Syntax) -> #Syntax { syntax.constructed({ `#Ok }.1, arrays.of(value), arrays.of()) })
	refused = syntax.call(`#Error, arrays.of(syntax.call(`issues_of_all, results)))
	result = @if(
		arrays.is_empty(members),
		made,
		syntax.call(syntax.function(arrays.of((accepted, made), (results, refused))), results),
	)
	syntax.block(
		arrays.map_indexed(members, (index : Int, member : (String, #Syntax)) -> (#Syntax, #Syntax) {
			(arrays.at(schemas, index), member.1)
		}),
		syntax.apply(`#Fields, arrays.of(), arrays.of(
			("shapes", syntax.call(`{ arrays.of }, shapes)),
			("read", syntax.function(arrays.of((arrays.of(given, place), syntax.block(read, result))))),
			("write", syntax.function(arrays.of((arrays.of(value), syntax.call(`{ arrays.of }, written))))),
		)),
	)
}

object_syntax = (
	members : Array[(String, #Syntax)],
	finish  : (Array[(String, #Syntax)]) -> #Syntax,
) -> #Syntax {
	names = arrays.map(members, (member : (String, #Syntax)) -> String { member.0 })
	make = (values : Array[#Syntax]) -> #Syntax { finish(arrays.zip(names, values)) }
	reach = (value : #Syntax, index : Int) -> #Syntax { syntax.get(value, arrays.at(names, index)) }
	syntax.call(`record, arrays.of(fields_syntax(members, make, reach)))
}

tuple_syntax = (items : Array[#Syntax], finish : (Array[#Syntax]) -> #Syntax) -> #Syntax {
	members = arrays.map_indexed(items, (index : Int, item : #Syntax) -> (String, #Syntax) { (show(index), item) })
	syntax.call(`tuple, arrays.of(fields_syntax(members, finish, syntax.at)))
}

nominal_syntax = (constructor : (name = String, set = #Syntax)) -> #Syntax {
	callee = syntax.var(constructor.name)
	body = @if(
		is_labeled(constructor.set),
		object_syntax(syntax.fields(constructor.set), (values : Array[(String, #Syntax)]) -> #Syntax {
			syntax.apply(callee, arrays.of(), values)
		}),
		positional_syntax(callee, syntax.elements(constructor.set)),
	)
	labels = arrays.of(("identity", syntax.text(constructor.name)))
	syntax.apply(`named, arrays.of(body, syntax.text(tag_of(constructor.name))), labels)
}

// A nominal type with one position is written as what it holds, and with several as an array.
positional_syntax = (callee : #Syntax, items : Array[#Syntax]) -> #Syntax {
	@if(
		arrays.length(items) == 1,
		newtype_syntax(callee, arrays.at(items, 0)),
		tuple_syntax(items, (values : Array[#Syntax]) -> #Syntax { syntax.call(callee, values) }),
	)
}

newtype_syntax = (callee : #Syntax, item : #Syntax) -> #Syntax {
	inner = syntax.fresh("inner")
	value = syntax.fresh("value")
	make = syntax.function(arrays.of((arrays.of(inner), syntax.call(callee, arrays.of(inner)))))
	take = syntax.function(arrays.of((arrays.of(value), syntax.at(value, 0))))
	syntax.call(`transform, arrays.of(item, make, take))
}

several = (written : Array[#Syntax]) -> #Syntax {
	constructors = arrays.choose(written, (item : #Syntax) { constructor_of(syntax.unbraced(item)) })
	// What is wrong with a case has been said already.
	arrays.find(written, (item : #Syntax) -> Bool { item.0 == "Error" })
	|> (#Some(mistake)) { mistake }
	 & (#None()) {
		@if(arrays.length(constructors) < arrays.length(written), syntax.error(usage), union_syntax(constructors))
	 }
}

union_syntax = (constructors : Array[(name = String, set = #Syntax)]) -> #Syntax {
	cases = arrays.map_indexed(constructors, (index : Int, constructor : (name = String, set = #Syntax)) -> Case {
		case_syntax(constructor, syntax.fresh("fields" <> show(index)))
	})
	bindings = arrays.map(cases, (item : Case) -> (#Syntax, #Syntax) { item.binding })
	variants = arrays.map(cases, (item : Case) -> #Syntax { item.variant })
	write = syntax.function(arrays.map(cases, (item : Case) -> (Array[#Syntax], #Syntax) {
		(arrays.of(item.pattern), item.body)
	}))
	syntax.block(bindings, syntax.apply(`union, variants, arrays.of(("write", write))))
}

// The parts that one case adds to a union: the binding of its fields, its variant, and the branch that writes it.
Case = (binding = (#Syntax, #Syntax), variant = #Syntax, pattern = #Syntax, body = #Syntax)

case_syntax = (constructor : (name = String, set = #Syntax), fields : #Syntax) -> Case {
	(labeled, members) = members_of(constructor.set)
	labels = arrays.map(members, (member : (String, #Syntax)) -> String { member.0 })
	tag = syntax.text(tag_of(constructor.name))
	callee = syntax.var(constructor.name)
	make = (values : Array[#Syntax]) -> #Syntax {
		@if(labeled, syntax.apply(callee, arrays.of(), arrays.zip(labels, values)), syntax.call(callee, values))
	}
	reach = (value : #Syntax, index : Int) -> #Syntax {
		@if(labeled, syntax.get(value, arrays.at(labels, index)), syntax.at(value, index))
	}
	names = arrays.map_indexed(members, (index : Int, _ : (String, #Syntax)) -> #Syntax { syntax.fresh("x" <> show(index)) })
	pattern = @if(
		labeled,
		syntax.constructed(constructor.name, arrays.of(), arrays.zip(labels, names)),
		syntax.constructed(constructor.name, names, arrays.of()),
	)
	(
		binding = (fields, fields_syntax(members, make, reach)),
		variant = syntax.call(`variant, arrays.of(tag, fields)),
		pattern = pattern,
		body    = syntax.call(`tagged, arrays.of(tag, fields, make(names))),
	)
}

// ---- The schemas of types ----

// The schema of a type, whose keys have the schemas that are given, and otherwise those of their types. 'around' has the
// types whose schemas are being written, each with the name of a function that returns the schema: data can contain data
// of its own type.
type_syntax = (type : #Syntax, around : Array[(#Syntax, #Syntax)], overrides : #Map[String, #Syntax]) -> #Syntax {
	bare = syntax.bare(type)
	arrays.find(around, (entry : (#Syntax, #Syntax)) -> Bool { entry.0 == bare })
	|> (#Some((_, make))) { syntax.call(`lazy, arrays.of(make)) }
	 & (#None()) {
		make = syntax.fresh("schema_of" <> show(arrays.length(around)))
		inside = arrays.append(around, arrays.of((bare, make)))
		written = form_syntax(type, (part : #Syntax) -> #Syntax { type_syntax(part, inside, maps.of()) }, overrides)
		@if(
			syntax.mentions(written, make),
			`{
				~make = () -> #Schema[~type] { ~written }
				{ ~make }()
			},
			written,
		)
	 }
}

// 'of' writes the schema of a part of the type.
form_syntax = (type : #Syntax, of : (#Syntax) -> #Syntax, overrides : #Map[String, #Syntax]) -> #Syntax {
	syntax.form_of(type)
	|> (syntax.#Keys(positions, labels)) {
		keyed(type, positions, labels, of, overrides)
		|> (#Ok((items, members))) { one(@if(arrays.is_empty(items), syntax.labeled(members), syntax.set(items))) }
		 & (#Error(mistake)) { mistake }
	}
	 & (syntax.#Name(name, ..) ? maps.is_empty(overrides) && name == instant_name) { `instant }
	 & (syntax.#Name(name, ..) ? maps.is_empty(overrides) && name == duration_name) { `duration }
	 & (syntax.#Name(name, ..) ? maps.is_empty(overrides) && name == decimal_name) { `decimal }
	 & (syntax.#Name(name, ..) ? strings.starts_with(name, "#") && name != map_name) { one(called(type, of, overrides)) }
	 & (_ ? not(maps.is_empty(overrides))) {
		syntax.error("@schemas.of: '" <> syntax.type_text(type) <> "' has no keys, so none can have a schema of its own.")
	 }
	 & (syntax.#Name(name, arguments)) {
		name
		|> ("String") { `string }
		 & ("Int") { `int }
		 & ("Float") { `float }
		 & ("I.Runtime.Bytes") { `bytes }
		 & ("Array") { syntax.call(`array, arrays.map(arguments, of)) }
		 & (_ ? name == map_name && syntax.type_text(arrays.at(arguments, 0)) == "String") {
			syntax.call(`dictionary, arrays.of(of(arrays.at(arguments, 1))))
		 }
		 & (_) { no_schema(type) }
	 }
	 & (syntax.#Literal(value)) { syntax.call(`one_of, arrays.of(value)) }
	 & (syntax.#Either(members)) { either_syntax(type, members, of) }
	 & (syntax.#Part(whole)) {
		message = syntax.text("Expected a value of the type " <> syntax.type_text(type) <> ".")
		inner = of(whole)
		`{
			narrow = (value : ~whole) -> Option[~type] { value |> (found : ~type) { #Some(found) } & (_) { #None() } }
			part(~inner, narrow, (value : ~type) -> ~whole { value }, ~message)
		}
	 }
	 & (syntax.#Other()) { no_schema(type) }
}

// The schema of a type that is a part of another one, whose values 'narrow' tells and 'widen' returns as they are.
part = [A, B](schema : #Schema[A], narrow : (A) -> Option[B], widen : (B) -> A, message : String) -> #Schema[B] {
	narrowed = (value : A) -> Result[B, String] { narrow(value) |> (#Some(found)) { #Ok(found) } & (#None()) { #Error(message) } }
	transform_or_fail(schema, narrowed, widen)
}

either_syntax = (type : #Syntax, members : Array[#Syntax], of : (#Syntax) -> #Syntax) -> #Syntax {
	forms = arrays.map(members, syntax.form_of)
	values = arrays.choose(forms, (form : syntax.Form) -> Option[#Syntax] {
		form |> (syntax.#Literal(value)) { #Some(value) } & (_) { #None() }
	})
	names = names_of(members)
	is_whole = [A](found : Array[A]) -> Bool { arrays.length(found) == arrays.length(members) }
	forms
	|> (_ ? arrays.map(members, syntax.bare) == json_members) { `anything }
	 & (_ ? is_whole(values)) { syntax.call(`one_of, values) }
	 & (_ ? names == bool_names) { `bool }
	 & (_ ? names == option_names) {
		arguments = arrays.flat_map(forms, (form : syntax.Form) -> Array[#Syntax] {
			form |> (syntax.#Name(arguments, ..)) { arguments } & (_) { arrays.of() }
		})
		syntax.call(`optional, arrays.map(arguments, of))
	 }
	 & (_ ? is_whole(names)) {
		several(arrays.map(members, (member : #Syntax) -> #Syntax { called(member, of, maps.of()) }))
	 }
	 & (_) { no_schema(type) }
}

// The names of the members of a union that have one, sorted.
names_of = (members : Array[#Syntax]) -> Array[String] {
	arrays.choose(members, (member : #Syntax) -> Option[String] {
		syntax.form_of(member) |> (syntax.#Name(name, ..)) { #Some(name) } & (_) { #None() }
	})
	|> arrays.sort
}

// The members of a union, without the definitions, so that they can be compared.
members_of_type = (type : #Syntax) -> Array[#Syntax] {
	syntax.form_of(type)
	|> (syntax.#Either(members)) { arrays.map(members, syntax.bare) }
	 & (_) { arrays.of(syntax.bare(type)) }
}

json_members = @members_of_type[Json]()
bool_names = names_of(@members_of_type[Bool]())
option_names = names_of(@members_of_type[Option[Int]]())
map_name = arrays.at(names_of(@members_of_type[#Map[String, Int]]()), 0)
instant_name = arrays.at(names_of(@members_of_type[time.#Instant]()), 0)
duration_name = arrays.at(names_of(@members_of_type[time.#Duration]()), 0)
decimal_name = arrays.at(names_of(@members_of_type[decimals.#Decimal]()), 0)

// The call of the constructor of a nominal type, with a schema for each key.
called = (type : #Syntax, of : (#Syntax) -> #Syntax, overrides : #Map[String, #Syntax]) -> #Syntax {
	(syntax.form_of(type), options.map(syntax.contents(type), syntax.form_of))
	|> ((syntax.#Name(name, ..), #Some(syntax.#Keys(positions, labels)))) {
		keyed(type, positions, labels, of, overrides)
		|> (#Ok((items, members))) { syntax.apply(syntax.var(name), items, members) }
		 & (#Error(mistake)) { mistake }
	}
	 & (_) { no_schema(type) }
}

// The schemas of the keys of a set type, by position and by label, or what is wrong.
keyed = (
	type      : #Syntax,
	positions : Array[#Syntax],
	labels    : Array[(String, #Syntax)],
	of        : (#Syntax) -> #Syntax,
	overrides : #Map[String, #Syntax],
) -> Result[(Array[#Syntax], Array[(String, #Syntax)]), #Syntax] {
	known = arrays.map(labels, (member : (String, #Syntax)) -> String { member.0 })
	arrays.find(maps.keys(overrides), (key : String) -> Bool { not(arrays.contains(known, key)) })
	|> (#Some(key)) { #Error(syntax.error("@schemas.of: '" <> syntax.type_text(type) <> "' has no key '" <> key <> "'.")) }
	 & (#None() ? arrays.is_empty(positions) || arrays.is_empty(labels)) {
		schema_for = (member : (String, #Syntax)) -> (String, #Syntax) {
			(member.0, maps.get(overrides, member.0) |> (#Some(own)) { own } & (#None()) { of(member.1) })
		}
		#Ok((arrays.map(positions, of), arrays.map(labels, schema_for)))
	 }
	 & (#None()) { #Error(no_schema(type)) }
}

no_schema = (type : #Syntax) -> #Syntax {
	syntax.error("@schemas.of: The type '" <> syntax.type_text(type) <> "' has no schema. Give one for the key that has this type, as in '@schemas.of[#User](name = schemas.string)'.")
}
