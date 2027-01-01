// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Schemas. A schema describes data once: which JSON is accepted, which value of the program it becomes, how the value
// becomes JSON again, and the shape of the data, from which documents and tables follow. It is an ordinary value,
// made by ordinary functions; '@schemas.of' only writes the calls for data with names.
//
//     user = @schemas.of((name = schemas.string, born = schemas.int))
//     someone = schemas.parse(user, "{\"name\": \"Ada\", \"born\": 1815}") // (name = String, born = Int)

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(compare, if, not, show, to_float, to_int) = std/core,
	binary = (Bytes) = std/data/bytes,
	std/data/decimals/decimals,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/regex,
	std/data/strings,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	std/syntax,
	std/system/time/time,
)

(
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
	#Issue(..),
	#Invalid(..),
	#Schema(..),
	#Record(..),
	#Variant(..),
	string,
	int,
	float,
	bool,
	bytes,
	anything,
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
	instant,
	duration,
	decimal,
	keyword,
	named,
	lazy,
	renamed,
	to_camel_case,
	member,
	record,
	nothing,
	tuple,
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
	shape_name,
	members,
	notes,
	is_small,
	is_nothing,
	from_text,
	to_text,
	is_omissible,
	of,
)

characters : (String) -> Int = @extern("i_p_characters", pure = #True())

// ---- Shapes: what a schema describes, as data ----

// Shape is the shape of the data that a schema describes, from which documents and tables follow. A '#Noted' is a shape
// with a note about it, and a '#Named' is one with a name in documents.
Shape =
	#Anything | #Boolean | #Integer | #Number | #Text | #Sequence | #Dictionary | #Nullable | #Object | #Tuple |
	#Choice | #Union | #Named | #Lazy | #Noted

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
// A #Choice is data that is one of the values.
#Choice = (Array[Json])
#Union = (Array[(String, Shape)])
// A #Named has the name of its data and an identity, which tells apart data that has the same name.
#Named = (name = String, identity = String, shape = Shape)
// A #Lazy is a shape that is made when it is used, as that of recursive data is.
#Lazy = (() -> Shape)
#Noted = (Shape, Note)

// Note is what a schema says about its shape: a description, bounds, a format, a default, a check, or a member of the
// JSON Schema.
Note =
	#Description | #Minimum | #Maximum | #MinLength | #MaxLength | #Pattern | #MinItems | #MaxItems | #Format |
	#Default | #Accepts | #Keyword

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
// An #Accepts is what a function decides, which no document can say.
#Accepts = ((Json) -> Bool)
#Keyword = (String, Json)

// ---- Schemas ----

// An #Issue is one thing that is wrong with a value, at a place such as '$.users[0].name'.
#Issue = (path = String, message = String)

// An #Invalid says that a schema does not accept a value, with everything that is wrong with it.
#Invalid = (issues = Array[#Issue])

// A #Schema describes data. 'read' makes a value of the program from JSON, and 'write' is its reverse. The place of an
// issue starts at the value that is read, and what reads a value that contains it says where that is.
#Schema = [A](
	shape = Shape,
	read  = (Json) -> Result[A, Array[#Issue]],
	write = (A) -> Json,
)

// string is the schema of a text.
string = #Schema(
	shape = #Text(),
	read = (value : Json) -> Result[String, Array[#Issue]] {
		value |> (text : String) { #Ok(text) } & (_) { mismatch(value, "a string") }
	},
	write = (text : String) -> Json { text },
)

// int is the schema of an integer. It accepts a number without a fraction.
int = #Schema(
	shape = #Integer(),
	read = (value : Json) -> Result[Int, Array[#Issue]] {
		value
		|> (number : Int) { #Ok(number) }
		 & (number : Float) { whole_number(number) }
		 & (_) { mismatch(value, "an integer") }
	},
	write = (number : Int) -> Json { number },
)

// float is the schema of a number, which accepts an integer too.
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

// bool is the schema of a Boolean.
bool = #Schema(
	shape = #Boolean(),
	read = (value : Json) -> Result[Bool, Array[#Issue]] {
		value |> (flag : Bool) { #Ok(flag) } & (_) { mismatch(value, "a boolean") }
	},
	write = (flag : Bool) -> Json { flag },
)

// bytes is the schema of bytes, which JSON writes in Base64.
bytes = #Schema(
	shape = #Noted(#Text(), #Format("byte")),
	read = (value : Json) -> Result[Bytes, Array[#Issue]] {
		value
		|> (text : String) {
			encoding.from_base64(text)
			|> (#Some(data)) { #Ok(data) }
			 & (#None()) { failure("Expected bytes in Base64.") }
		}
		 & (_) { mismatch(value, "a string") }
	},
	write = encoding.to_base64,
)

// anything is the schema of any JSON, as it is.
anything = #Schema(
	shape = #Anything(),
	read  = (value : Json) -> Result[Json, Array[#Issue]] { #Ok(value) },
	write = (value : Json) -> Json { value },
)

// array returns the schema of an array whose elements 'element' accepts.
array = [A](element : #Schema[A]) -> #Schema[Array[A]] {
	#Schema(
		shape = #Sequence(element.shape),
		read = (value : Json) -> Result[Array[A], Array[#Issue]] {
			value
			|> (items : Array[Json]) {
				collect(arrays.map_indexed(items, (index, item) {
					results.map_error(element.read(item), (issues) { moved(issues, element_path(show(index))) })
				}))
			}
			 & (_) { mismatch(value, "an array") }
		},
		write = (values : Array[A]) -> Json { arrays.map(values, element.write) },
	)
}

// dictionary returns the schema of an object with any names, each of whose members 'member' accepts.
dictionary = [A](member : #Schema[A]) -> #Schema[#Map[String, A]] {
	#Schema(
		shape = #Dictionary(member.shape),
		read = (value : Json) -> Result[#Map[String, A], Array[#Issue]] {
			value
			|> (members : #Map[String, Json]) {
				read = arrays.map(maps.to_array(members), ((name, content)) {
					member.read(content)
					|> results.map((made) { (name, made) })
					|> results.map_error((issues) { moved(issues, member_path(name)) })
				})
				results.map(collect(read), maps.from_array)
			}
			 & (_) { mismatch(value, "an object") }
		},
		write = (values : #Map[String, A]) -> Json { maps.map(values, member.write) },
	)
}

// optional returns the schema of a value that can be absent. 'null' and a member that is not there are '#None'.
optional = [A](schema : #Schema[A]) -> #Schema[Option[A]] {
	#Schema(
		shape = #Nullable(schema.shape),
		read = (value : Json) -> Result[Option[A], Array[#Issue]] {
			value
			|> (#Null()) { #Ok(#None()) }
			 & (_) { results.map(schema.read(value), #Some) }
		},
		write = (option : Option[A]) -> Json {
			option |> (#Some(content)) { schema.write(content) } & (#None()) { #Null() }
		},
	)
}

// default returns 'schema' with 'value' where the data has none: for 'null' and for a member that is not there.
default = [A](schema : #Schema[A], value : A) -> #Schema[A] {
	#Schema(
		shape = #Noted(schema.shape, #Default(schema.write(value))),
		read = (document : Json) -> Result[A, Array[#Issue]] {
			document |> (#Null()) { #Ok(value) } & (_) { schema.read(document) }
		},
		write = schema.write,
	)
}

// one_of returns the schema of one of the given strings, numbers, or Booleans: 'schemas.one_of("GET", "POST")' is a
// '#Schema["GET" | "POST"]'. It stops the program for a value of another kind.
one_of = [A](..values : A) -> #Schema[A] {
	known = arrays.of(..values)
	choices = arrays.map(known, literal)
	#Schema(
		shape = #Choice(choices),
		read = (value : Json) -> Result[A, Array[#Issue]] {
			arrays.find_index(choices, (choice) { choice == value })
			|> (#Some(index)) { #Ok(arrays.at(known, index)) }
			 & (#None()) {
				expected = arrays.map(choices, (choice) { json.stringify(choice) }) |> strings.join(", ")
				failure("Expected one of " <> expected <> ".")
			 }
		},
		write = literal,
	)
}

// transform returns a schema of the same JSON as another type. 'to' makes the value of the program, and 'from' is its
// reverse.
transform = [A, B](schema : #Schema[A], to : (A) -> B, from : (B) -> A) -> #Schema[B] {
	#Schema(
		shape = schema.shape,
		read  = (value : Json) -> Result[B, Array[#Issue]] { results.map(schema.read(value), to) },
		write = (value : B) -> Json { schema.write(from(value)) },
	)
}

// transform_or_fail returns a schema as 'transform' does, but 'to' can refuse a value and say why.
transform_or_fail = [A, B](schema : #Schema[A], to : (A) -> Result[B, String], from : (B) -> A) -> #Schema[B] {
	judged(#Schema(
		shape = schema.shape,
		read = (value : Json) -> Result[B, Array[#Issue]] {
			results.flat_map(schema.read(value), (source) { results.map_error(to(source), root_issues) })
		},
		write = (value : B) -> Json { schema.write(from(value)) },
	))
}

// check returns 'schema' with only the values that 'accepts' accepts. 'message' says what is expected.
check = [A](schema : #Schema[A], message : String, accepts : (A) -> Bool) -> #Schema[A] {
	judged(refined(schema, message, accepts))
}

refined = [A](schema : #Schema[A], message : String, accepts : (A) -> Bool) -> #Schema[A] {
	#Schema(
		shape = schema.shape,
		read = (value : Json) -> Result[A, Array[#Issue]] {
			results.flat_map(schema.read(value), (made) { @if(accepts(made), #Ok(made), failure(message)) })
		},
		write = schema.write,
	)
}

// minimum returns 'schema' with only the values of at least 'bound', by the order of 'compare'.
minimum = [A](schema : #Schema[A & Data], bound : A & Data) -> #Schema[A & Data] {
	accepts = (value : A & Data) -> Bool { compare(value, bound) >= 0 }
	constrained(schema, #Minimum(schema.write(bound)), "Expected at least " <> show(bound) <> ".", accepts)
}

// maximum returns 'schema' with only the values of at most 'bound', by the order of 'compare'.
maximum = [A](schema : #Schema[A & Data], bound : A & Data) -> #Schema[A & Data] {
	accepts = (value : A & Data) -> Bool { compare(value, bound) <= 0 }
	constrained(schema, #Maximum(schema.write(bound)), "Expected at most " <> show(bound) <> ".", accepts)
}

// min_length returns 'schema' with only the strings of at least 'length' characters, as JSON Schema counts them.
min_length = (schema : #Schema[String], length : Int) -> #Schema[String] {
	accepts = (text : String) -> Bool { characters(text) >= length }
	constrained(schema, #MinLength(length), "Expected at least " <> quantity(length, "character") <> ".", accepts)
}

// max_length returns 'schema' with only the strings of at most 'length' characters, as JSON Schema counts them.
max_length = (schema : #Schema[String], length : Int) -> #Schema[String] {
	accepts = (text : String) -> Bool { characters(text) <= length }
	constrained(schema, #MaxLength(length), "Expected at most " <> quantity(length, "character") <> ".", accepts)
}

// pattern returns 'schema' with only the strings that the regular expression matches. Write '^' and '$' to match all of
// a string. An expression that is not valid stops the program when a string is checked.
pattern = (schema : #Schema[String], expression : String) -> #Schema[String] {
	accepts = (text : String) -> Bool { regex.is_match(text, expression) }
	constrained(schema, #Pattern(expression), "Expected a string that matches " <> expression <> ".", accepts)
}

// min_items returns 'schema' with only the arrays of at least 'count' elements.
min_items = [A](schema : #Schema[Array[A]], count : Int) -> #Schema[Array[A]] {
	accepts = (items : Array[A]) -> Bool { arrays.length(items) >= count }
	constrained(schema, #MinItems(count), "Expected at least " <> quantity(count, "element") <> ".", accepts)
}

// max_items returns 'schema' with only the arrays of at most 'count' elements.
max_items = [A](schema : #Schema[Array[A]], count : Int) -> #Schema[Array[A]] {
	accepts = (items : Array[A]) -> Bool { arrays.length(items) <= count }
	constrained(schema, #MaxItems(count), "Expected at most " <> quantity(count, "element") <> ".", accepts)
}

// describe returns 'schema' with 'description', which says what the data means, for its documentation.
describe = [A](schema : #Schema[A], description : String) -> #Schema[A] { noted(schema, #Description(description)) }

// format returns 'schema' with the name of a format of JSON Schema, such as "email" or "uuid", for the documentation.
// It checks nothing.
format = [A](schema : #Schema[A], name : String) -> #Schema[A] { noted(schema, #Format(name)) }

// instant is the schema of an instant of 'std/system/time', as a text of ISO 8601.
instant = string
	|> format("date-time")
	|> transform_or_fail(
		(text : String) {
			time.parse(text)
			|> (#Some(moment)) { #Ok(moment) }
			 & (#None()) { #Error("Expected a date and time, such as 2026-12-24T18:30:00Z.") }
		},
		time.format,
	)

// duration is the schema of a duration of 'std/system/time', as a number of milliseconds.
duration = int
	|> transform(
		(count : Int) -> time.#Duration { time.#Duration(milliseconds = count) },
		(length : time.#Duration) -> Int { length.milliseconds },
	)

// decimal is the schema of a decimal of 'std/data/decimals', as a text, which keeps the digits that a number of JSON
// would lose.
decimal = string
	|> format("decimal")
	|> transform_or_fail(
		(text : String) {
			decimals.parse(text)
			|> (#Some(number)) { #Ok(number) }
			 & (#None()) { #Error("Expected a decimal number, such as \"12.50\".") }
		},
		decimals.to_text,
	)

// keyword returns 'schema' with another member of the JSON Schema of the data, such as "examples", "title", or one that
// a protocol defines. It checks nothing.
keyword = [A](schema : #Schema[A], name : String, value : Json) -> #Schema[A] { noted(schema, #Keyword(name, value)) }

// named returns 'schema' with the name of the data in documents. A nominal type has the name of its constructor.
// 'identity' tells apart two kinds of data that have the same name, such as types of two modules; a document numbers
// the later one.
named = [A](schema : #Schema[A], name : String, identity : String = name) -> #Schema[A] {
	shape = #Named(name = name, identity = identity, shape = schema.shape)
	#Schema(shape = shape, read = schema.read, write = schema.write)
}

// lazy returns a schema that is made when it is used, so that the schema of recursive data can refer to itself:
// 'tree = () { @schemas.of(#Tree(children = schemas.array(schemas.lazy(tree)))) }'.
lazy = [A](schema : () -> #Schema[A]) -> #Schema[A] {
	#Schema(
		shape = #Lazy(() -> Shape { schema().shape }),
		read  = (value : Json) -> Result[A, Array[#Issue]] { schema().read(value) },
		write = (value : A) -> Json { schema().write(value) },
	)
}

// renamed returns the schema of a record, or of cases, with other names for the members in JSON, which 'rename' makes
// of the names here. It is for data of others, such as that of a service that writes "createdAt":
//
//     event = @schemas.of((created_at = schemas.string)) |> schemas.renamed(schemas.to_camel_case)
//
// It does not change the members of these members, which have schemas of their own. It stops the program for another
// schema, or where two members get one name in JSON.
renamed = [A, N](schema : #Schema[A], rename : (String) <- (..N) -> String) -> #Schema[A] {
	(shape, names) = other_names(schema.shape, rename)
	there = maps.from_array(names)
	here = maps.from_array(arrays.map(names, ((name, other)) { (other, name) }))
	@if(
		maps.size(there) == maps.size(here),
		(),
		panic("schemas.renamed: two members have the same name in JSON."),
	)
	with_names = (value : Json, renames : #Map[String, String], keep : (String) -> Bool) -> Json {
		value
		|> (members : #Map[String, Json]) {
			arrays.choose(maps.to_array(members), ((name, content)) {
				maps.get(renames, name)
				|> (#Some(new_name)) { #Some((new_name, content)) }
				 & (#None()) { @if(keep(name), #Some((name, content)), #None()) }
			})
			|> maps.from_array
		}
		 & (_) { value }
	}
	// The place of an issue is one in the JSON.
	placed = (issue : #Issue) -> #Issue {
		arrays.find(names, ((name, _)) {
			start = "$." <> name
			rest = strings.skip(issue.path, strings.length(start))
			strings.starts_with(issue.path, start) && arrays.contains(arrays.of("", ".", "["), strings.take(rest, 1))
		})
		|> (#Some((name, other))) {
			#Issue(path = member_path(other) <> strings.skip(issue.path, strings.length(name) + 2), message = issue.message)
		}
		 & (#None()) { issue }
	}
	#Schema(
		shape = shape,
		read = (value : Json) -> Result[A, Array[#Issue]] {
			// A name that is only one here is not known there.
			schema.read(with_names(value, here, (name) { not(maps.contains_key(there, name)) }))
			|> results.map_error((issues) { arrays.map(issues, placed) })
		},
		write = (value : A) -> Json { with_names(schema.write(value), there, (_) { #True() }) },
	)
}

// The shape with other names for its members, and each name with the other one.
other_names = [N](shape : Shape, rename : (String) <- (..N) -> String) -> (Shape, Array[(String, String)]) {
	both = (members : Array[(String, Shape)]) {
		arrays.map(members, ((name, _)) { (name, rename(name)) })
	}
	changed = (members : Array[(String, Shape)]) {
		arrays.map(members, ((name, content)) { (rename(name), content) })
	}
	shape
	|> (#Named(name, identity, shape = inner)) {
		(other, names) = other_names(inner, rename)
		(#Named(name = name, identity = identity, shape = other), names)
	}
	 & (#Noted(inner, note)) {
		(other, names) = other_names(inner, rename)
		(#Noted(other, note), names)
	 }
	 & (#Object(members)) { (#Object(changed(members)), both(members)) }
	 & (#Union(cases)) {
		others = arrays.map(cases, ((name, content)) { (name, other_names(content, rename).0) })
		names = arrays.flat_map(cases, ((_, content)) { other_names(content, rename).1 })
		(#Union(others), arrays.distinct(names))
	 }
	 & (_) { panic("schemas.renamed: only a record and cases have members.") }
}

// to_camel_case returns a name as many write it in JSON: "created_at" is "createdAt".
to_camel_case = (name : String) -> String {
	parts = strings.split(name, "_")
	first = arrays.at(parts, 0)
	rest = arrays.map(arrays.skip(parts, 1), (part) { strings.to_upper(strings.take(part, 1)) <> strings.skip(part, 1) })
	first <> strings.join(rest, "")
}

// ---- Objects and tuples ----

// A #Record describes the members of an object, or of an array: their names and shapes, how to read them all, and how
// to write them. 'read' receives the members and the place of a member with a name.
#Record = [A](
	shapes = Array[(String, Shape)],
	read   = (#Map[String, Json], (String) -> String) -> Result[A, Array[#Issue]],
	write  = (A) -> Array[(String, Json)],
)

// member returns the value of one of the members of an object, with the place of each. It can be absent if its schema
// is 'optional' or has a 'default'.
member = [A, N](
	members : #Map[String, Json],
	name    : String,
	schema  : #Schema[A],
	place   : (String) <- (..N) -> String,
) -> Result[A, Array[#Issue]] {
	content = maps.get(members, name)
		|> (#Some(value)) { schema.read(value) }
		 & (#None()) { @if(is_omissible(schema.shape), schema.read(#Null()), failure("This member is required.")) }
	results.map_error(content, (issues) { moved(issues, place(name)) })
}

// record returns the schema of an object with these members.
record = [A](fields : #Record[A]) -> #Schema[A] {
	#Schema(
		shape = #Object(fields.shapes),
		read = (value : Json) -> Result[A, Array[#Issue]] {
			value
			|> (members : #Map[String, Json]) { fields.read(members, member_path) }
			 & (_) { mismatch(value, "an object") }
		},
		write = (value : A) -> Json { object_of(fields, value) },
	)
}

// nothing is the schema of data of which there is none, such as the body of a request that has none: an empty object.
nothing = record(#Record(
	shapes = arrays.of(),
	read   = (_ : #Map[String, Json], _ : (String) -> String) -> Result[(), Array[#Issue]] { #Ok(()) },
	write  = (_ : ()) -> Array[(String, Json)] { arrays.of() },
))

// tuple returns a schema as 'record' does, for data that JSON writes as an array. The names of the fields are the
// positions.
tuple = [A](fields : #Record[A]) -> #Schema[A] {
	count = arrays.length(fields.shapes)
	#Schema(
		shape = #Tuple(arrays.map(fields.shapes, ((_, shape)) { shape })),
		read = (value : Json) -> Result[A, Array[#Issue]] {
			value
			|> (items : Array[Json]) {
				@if(
					arrays.length(items) == count,
					fields.read(positions(items), element_path),
					failure("Expected " <> quantity(count, "element") <> ", but found " <> show(arrays.length(items)) <> "."),
				)
			}
			 & (_) { mismatch(value, "an array") }
		},
		write = (value : A) -> Json {
			arrays.map(fields.write(value), ((_, content)) { content })
		},
	)
}

// ---- Unions ----

// A #Variant is one case of a union, with the name that the data gives it.
#Variant = [A](
	name   = String,
	shapes = Array[(String, Shape)],
	read   = (#Map[String, Json]) -> Result[A, Array[#Issue]],
)

// variant returns the case with this name and these members.
variant = [A](name : String, fields : #Record[A]) -> #Variant[A] {
	#Variant(
		name   = name,
		shapes = fields.shapes,
		read   = (members : #Map[String, Json]) -> Result[A, Array[#Issue]] { fields.read(members, member_path) },
	)
}

// tagged returns how a case is written: its name if it has no members, and otherwise an object whose member '$type' is
// the name.
tagged = [A](name : String, fields : #Record[A], value : A) -> Json {
	@if(arrays.is_empty(fields.shapes), name, maps.insert(object_of(fields, value), "$type", name))
}

// union returns the schema of data that is one of several cases. 'write' matches on the value and calls 'tagged' for
// its case.
union = [A](..variants : #Variant[A], write = write : (A) -> Json) -> #Schema[A] {
	known = arrays.of(..variants)
	names = arrays.map(known, (entry : #Variant[A]) { entry.name }) |> strings.join(", ")
	select = (name : String, members : #Map[String, Json]) -> Result[A, Array[#Issue]] {
		arrays.find(known, (entry : #Variant[A]) { entry.name == name })
		|> (#Some(entry)) { entry.read(members) }
		 & (#None()) { failure("Expected one of " <> names <> ", but found '" <> name <> "'.") }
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
				 & (_) { failure("Expected a member '$type' that is one of " <> names <> ".") }
			 }
			 & (_) { mismatch(value, "a string or an object") }
		},
		write = write,
	)
}

// as_case returns the schema of a value of a nominal type as one of several cases: what it writes has the member
// '$type', as a union of it and others writes it, or is its name if it has no members. So a case can be added later
// without changing how this one is written, which 'std/rpc' does with the errors of a procedure. It also reads what has
// no '$type'. Another schema, such as one of cases already, is returned as it is.
as_case = [A](schema : #Schema[A]) -> #Schema[A] {
	shape_name(schema.shape)
	|> (#Some(name) ? options.is_some(members(schema.shape))) {
		#Schema(
			shape = case_shape(schema.shape),
			read = (document : Json) -> Result[A, Array[#Issue]] {
				document
				|> (text : String) {
					@if(text == name, schema.read(object()), failure("Expected '" <> name <> "', but found '" <> text <> "'."))
				}
				 & (members : #Map[String, Json]) {
					maps.get(members, "$type")
					|> (#Some(other) ? other != name) { failure("Expected a member '$type' that is " <> name <> ".") }
					 & (_) { schema.read(members) }
				 }
				 & (_) { schema.read(document) }
			},
			write = (value : A) -> Json {
				schema.write(value)
				|> (written : #Map[String, Json]) { @if(maps.is_empty(written), name, maps.insert(written, "$type", name)) }
				 & (other) { other }
			},
		)
	}
	 & (_) { schema }
}

// The shape of a record as that of a union of one case, under the name that it has.
case_shape = (shape : Shape) -> Shape {
	shape
	|> (#Noted(inner, note)) -> Shape { #Noted(case_shape(inner), note) }
	 & (#Named(name, identity, shape = inner)) -> Shape {
		plain(inner)
		|> (#Object(entries)) -> Shape {
			cases = #Union(arrays.of((name, #Object(entries))))
			#Named(name = name, identity = identity <> "$type", shape = cases)
		}
		 & (_) -> Shape { shape }
	 }
	 & (_) -> Shape { shape }
}

// ---- Using a schema ----

// validate returns the value that the JSON describes, or everything that is wrong with it.
validate = [A](schema : #Schema[A], value : Json) -> Result[A, Array[#Issue]] { schema.read(value) }

// decode returns the value that the JSON describes. It raises '#Invalid' for JSON that the schema does not accept.
decode = [A](schema : #Schema[A], value : Json) -> A {
	validate(schema, value)
	|> (#Ok(made)) { made }
	 & (#Error(issues)) { raise(#Invalid(issues = issues)) }
}

// parse returns the value that a text describes. It raises 'json.#InvalidJson' for text that is not JSON, and
// '#Invalid' for JSON that the schema does not accept.
parse = [A](schema : #Schema[A], text : String) -> A { decode(schema, json.parse(text)) }

// encode returns the JSON of a value.
encode = [A](schema : #Schema[A], value : A) -> Json { schema.write(value) }

// stringify returns the text of the JSON of a value. See 'json.stringify' for 'indent'.
stringify = [A](schema : #Schema[A], value : A, indent : String = "") -> String {
	json.stringify(schema.write(value), indent = indent)
}

// report returns the issues as lines of text, such as '$.born: Expected an integer, but found a string.'.
report = (issues : Array[#Issue]) -> String {
	arrays.map(issues, (issue) { issue.path <> ": " <> issue.message }) |> strings.join("\n")
}

// ---- JSON Schema ----

// json_schema returns the shape of the data as a JSON Schema (2020-12). Named data is defined once, under '$defs'.
json_schema = [A](schema : #Schema[A]) -> Json {
	(body, registry) = document(schema.shape, (prefix = "#/$defs/", definitions = maps.empty(), keys = maps.empty()))
	@if(maps.is_empty(registry.definitions), body, maps.insert(body, "$defs", registry.definitions))
}

// json_schemas returns the JSON Schemas of several shapes, which refer to named data as 'prefix' and a key, and the
// definitions of those keys. A document of another kind, such as OpenAPI, keeps them where 'prefix' says.
json_schemas = (shapes : Array[Shape], prefix : String) -> (Array[Json], #Map[String, Json]) {
	(bodies, registry) = documents(shapes, (prefix = prefix, definitions = maps.empty(), keys = maps.empty()))
	(bodies, registry.definitions)
}

// Where definitions are referred to, the definitions that a document needs so far, and the key of each by the identity
// of its data.
Registry = (prefix = String, definitions = #Map[String, Json], keys = #Map[String, String])

// The schema of a shape, and the definitions that it and the earlier ones need.
document = (shape : Shape, registry : Registry) -> (#Map[String, Json], Registry) {
	shape
	|> (#Anything()) { (object(), registry) }
	 & (#Boolean()) { (type_schema("boolean"), registry) }
	 & (#Integer()) { (type_schema("integer"), registry) }
	 & (#Number()) { (type_schema("number"), registry) }
	 & (#Text()) { (type_schema("string"), registry) }
	 & (#Sequence(element)) {
		(inner, more) = document(element, registry)
		(maps.insert(type_schema("array"), "items", inner), more)
	 }
	 & (#Dictionary(member)) {
		(inner, more) = document(member, registry)
		(maps.insert(type_schema("object"), "additionalProperties", inner), more)
	 }
	 & (#Nullable(inner)) {
		(body, more) = document(inner, registry)
		(object(("anyOf", arrays.of(body, type_schema("null")))), more)
	 }
	 & (#Object(members)) { object_schema(members, registry) }
	 & (#Tuple(items)) {
		(bodies, more) = documents(items, registry)
		count = arrays.length(items)
		body = object(("type", "array"), ("prefixItems", bodies), ("items", #False()), ("minItems", count))
		(body, more)
	 }
	 & (#Choice(values)) { (object(("enum", values)), registry) }
	 & (#Union(cases) ? arrays.length(cases) == 1) { case_schema(arrays.at(cases, 0).0, arrays.at(cases, 0).1, registry) }
	 & (#Union(cases)) {
		(bodies, more) = arrays.fold(cases, (arrays.of(), registry), ((bodies, earlier), (name, content)) {
			(body, after) = case_schema(name, content, earlier)
			(arrays.append(bodies, arrays.of(body)), after)
		})
		(object(("oneOf", bodies)), more)
	 }
	 & (#Named(name, identity, shape = inner)) {
		maps.get(registry.keys, identity)
		|> (#Some(key)) { (reference(registry.prefix, key), registry) }
		 & (#None()) { define(free_key(name, registry.definitions), identity, inner, registry) }
	 }
	 & (#Lazy(later)) { document(later(), registry) }
	 & (#Noted(inner, note)) {
		(body, more) = document(inner, registry)
		(keyword_of(note) |> (#Some((key, value))) { maps.insert(body, key, value) } & (#None()) { body }, more)
	 }
}

reference = (prefix : String, key : String) -> #Map[String, Json] { object(("$ref", prefix <> key)) }

// The name, or the name with the first number that no other data has.
free_key = (name : String, definitions : #Map[String, Json], number : Int = 1) -> String {
	key = @if(number == 1, name, name <> show(number))
	@if(maps.contains_key(definitions, key), free_key(name, definitions, number = number + 1), key)
}

// The key is taken before the definition is made, so that data can refer to itself.
define = (key : String, identity : String, shape : Shape, registry : Registry) -> (#Map[String, Json], Registry) {
	taken = (
		prefix      = registry.prefix,
		definitions = maps.insert(registry.definitions, key, object()),
		keys        = maps.insert(registry.keys, identity, key),
	)
	(body, more) = document(shape, taken)
	completed = (prefix = more.prefix, definitions = maps.insert(more.definitions, key, body), keys = more.keys)
	(reference(registry.prefix, key), completed)
}

documents = (shapes : Array[Shape], registry : Registry) -> (Array[Json], Registry) {
	arrays.fold(shapes, (arrays.of(), registry), ((bodies, earlier), shape) {
		(body, more) = document(shape, earlier)
		(arrays.append(bodies, arrays.of(body)), more)
	})
}

object_schema = (members : Array[(String, Shape)], registry : Registry) -> (#Map[String, Json], Registry) {
	(bodies, more) = documents(arrays.map(members, ((_, shape)) { shape }), registry)
	names = arrays.map(members, ((name, _)) { name })
	required = arrays.filter(members, ((_, shape)) { not(is_omissible(shape)) })
	body = object(
		("type", "object"),
		("properties", maps.from_array(arrays.zip(names, bodies))),
		("required", arrays.map(required, ((name, _)) { name })),
	)
	(body, more)
}

case_schema = (name : String, shape : Shape, registry : Registry) -> (#Map[String, Json], Registry) {
	shape
	|> (#Object(members)) {
		@if(
			arrays.is_empty(members),
			(object(("const", name)), registry),
			object_schema(arrays.append(arrays.of(("$type", #Choice(arrays.of(name)))), members), registry),
		)
	}
	 & (_) { document(shape, registry) }
}

// What a document says of a note, if it can say it.
keyword_of : (Note) -> Option[(String, Json)] =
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

type_schema = (name : String) -> #Map[String, Json] { object(("type", name)) }

// ---- Text ----

// plain returns the shape without its name and its notes.
plain : (Shape) -> Shape =
	  (#Named(shape = inner, ..)) { plain(inner) }
	& (#Noted(inner, _)) { plain(inner) }
	& (shape) { shape }

// shape_name returns the name of the data, if it has one.
shape_name : (Shape) -> Option[String] =
	  (#Named(name, ..)) { #Some(name) }
	& (#Noted(inner, _)) { shape_name(inner) }
	& (_) { #None() }

// members returns the members of a record, or '#None' for a shape that is not one.
members = (shape : Shape) -> Option[Array[(String, Shape)]] {
	plain(shape) |> (#Object(entries)) { #Some(entries) } & (_) { #None() }
}

// notes returns the notes of a shape, of which the outermost come first.
notes : (Shape) -> Array[Note] =
	  (#Noted(inner, note)) { arrays.append(arrays.of(note), notes(inner)) }
	& (#Named(shape = inner, ..)) { notes(inner) }
	& (_) { arrays.of() }

// is_small reports whether the shape is that of an integer whose bounds say that it has 32 bits.
is_small = (shape : Shape) -> Bool {
	around = notes(shape)
	least = arrays.exists(around, (#Minimum(bound : Int)) { bound >= -2147483648 } & (_) { #False() })
	most = arrays.exists(around, (#Maximum(bound : Int)) { bound <= 2147483647 } & (_) { #False() })
	plain(shape) |> (#Integer()) { least && most } & (_) { #False() }
}

// is_nothing reports whether the shape is that of 'nothing', which has no data.
is_nothing = (shape : Shape) -> Bool {
	members(shape) |> (#Some(entries)) { arrays.is_empty(entries) } & (#None()) { #False() }
}

// from_text returns the JSON that a text stands for where the data has this shape, such as a variable of the
// environment or a parameter of a request. A sequence is written with commas, and data of other shapes as JSON. A text
// that does not fit stays a string, so that the schema says what it expected.
from_text = (shape : Shape, text : String) -> Json {
	plain(shape)
	|> (#Text()) { text }
	 & (#Boolean()) {
		text
		|> ("true") { #True() }
		 & ("false") { #False() }
		 & (_) { text }
	 }
	 & (#Integer()) { integer_text(text) }
	 & (#Number()) {
		strings.parse_float(text) |> (#Some(number)) { number } & (#None()) { text }
	 }
	 & (#Choice(values)) { @if(arrays.contains(values, text), text, integer_text(text)) }
	 & (#Nullable(inner)) { from_text(inner, text) }
	 & (#Sequence(element)) {
		arrays.map(split_values(text), (part) { from_text(element, part) })
	 }
	 & (#Tuple(elements)) {
		arrays.map_indexed(split_values(text), (index, part) {
			@if(index < arrays.length(elements), from_text(arrays.at(elements, index), part), part)
		})
	 }
	 & (_ : #Anything | #Dictionary | #Object | #Union | #Named | #Lazy | #Noted) {
		catch(() { json.parse(text) }) |> (#Ok(value)) { value } & (#Error(_ : json.#InvalidJson)) { text }
	 }
}

// to_text returns the text of the JSON of a value, which 'from_text' reads: a string is itself, a sequence has commas,
// and 'null' is an empty text.
to_text : (Json) -> String =
	  (value : String) { value }
	& (value : Array[Json]) { arrays.map(value, to_text) |> strings.join(",") }
	& (#Null()) { "" }
	& (value : Bool | Int | Float | #Map[String, Json]) { json.stringify(value) }

integer_text = (text : String) -> Json {
	strings.parse_int(text) |> (#Some(number)) { number } & (#None()) { text }
}

// The values of a sequence, which commas separate.
split_values = (text : String) -> Array[String] {
	@if(strings.trim(text) == "", arrays.of(), arrays.map(strings.split(text, ","), strings.trim))
}

// ---- Helpers ----

failure = (message : String) { #Error(root_issues(message)) }

// The one issue of a value itself.
root_issues = (message : String) -> Array[#Issue] { arrays.of(#Issue(path = "$", message = message)) }

// The issues of a value, as those of the value that has it at this place.
moved = (issues : Array[#Issue], place : String) -> Array[#Issue] {
	arrays.map(issues, (issue) { #Issue(path = place <> strings.skip(issue.path, 1), message = issue.message) })
}

quantity = (count : Int, unit : String) -> String { show(count) <> " " <> unit <> @if(count == 1, "", "s") }

mismatch = (value : Json, expected : String) {
	failure("Expected " <> expected <> ", but found " <> json.kind(value) <> ".")
}

// The place of a member of an object.
member_path = (name : String) -> String {
	@if(regex.is_match(name, "^[A-Za-z_][A-Za-z0-9_]*$"), "$." <> name, "$[" <> json.stringify(name) <> "]")
}

// The place of an element of an array.
element_path = (index : String) -> String { "$[" <> index <> "]" }

whole_number = (number : Float) -> Result[Int, Array[#Issue]] {
	// Converting a number outside the range of Int would stop the program.
	in_range = number >= -9223372036854775808.0 && number < 9223372036854775808.0
	@if(
		in_range && number == to_float(to_int(number)),
		#Ok(to_int(number)),
		failure("Expected an integer, but found '" <> show(number) <> "'."),
	)
}

// The values of results that all succeeded, or the issues of all that failed.
collect = [A](reads : Array[Result[A, Array[#Issue]]]) -> Result[Array[A], Array[#Issue]] {
	@if(
		arrays.all(reads, results.is_ok),
		#Ok(arrays.map(reads, results.or_panic)),
		#Error(arrays.flat_map(reads, issues_of)),
	)
}

issues_of : [A](Result[A, Array[#Issue]]) -> Array[#Issue] =
	  (#Ok(_)) { arrays.of() }
	& (#Error(issues)) { issues }

issues_of_all = (..reads : Result[Any, Array[#Issue]]) -> Array[#Issue] {
	arrays.flat_map(arrays.of(..reads), issues_of)
}

literal : (Any) -> Json =
	  (value : String | Int | Float | Bool) { value }
	& (_) { panic("schemas.one_of: a choice is a string, a number, or a boolean.") }

noted = [A](schema : #Schema[A], note : Note) -> #Schema[A] {
	#Schema(shape = #Noted(schema.shape, note), read = schema.read, write = schema.write)
}

constrained = [A](schema : #Schema[A], note : Note, message : String, accepts : (A) -> Bool) -> #Schema[A] {
	noted(refined(schema, message, accepts), note)
}

// A schema that says of its own shape which values it reads.
judged = [A](schema : #Schema[A]) -> #Schema[A] {
	noted(schema, #Accepts((value) { results.is_ok(schema.read(value)) }))
}

// is_omissible reports whether a member with this shape can be absent.
is_omissible : (Shape) -> Bool =
	  (#Nullable(_)) { #True() }
	& (#Noted(_, #Default(_))) { #True() }
	& (#Noted(inner, _)) { is_omissible(inner) }
	& (#Named(shape = inner, ..)) { is_omissible(inner) }
	& (#Lazy(later)) { is_omissible(later()) }
	& (_) { #False() }

// Whether a member with this shape is left out when its value is 'null'.
is_nullable : (Shape) -> Bool =
	  (#Nullable(_)) { #True() }
	& (#Noted(inner, _)) { is_nullable(inner) }
	& (#Named(shape = inner, ..)) { is_nullable(inner) }
	& (#Lazy(later)) { is_nullable(later()) }
	& (_) { #False() }

// The object with the members of a value. An absent value has no member.
object_of = [A](fields : #Record[A], value : A) -> #Map[String, Json] {
	present = arrays.filter(arrays.zip(fields.shapes, fields.write(value)), (((_, shape), (_, content))) {
		not(is_nullable(shape) && content == #Null())
	})
	maps.from_array(arrays.map(present, ((_, entry)) { entry }))
}

positions = (items : Array[Json]) -> #Map[String, Json] {
	maps.from_array(arrays.map_indexed(items, (index, item) { (show(index), item) }))
}

// ---- The macro ----

// of writes a schema for what '@schemas.of' receives:
// - '(name = s, ...)': an object, as a set with these labels;
// - '(s, t)': a tuple, which JSON writes as an array;
// - '#User(name = s, ...)': an object, as a value of the nominal type '#User';
// - '#Circle(radius = s), #Square(side = t)': a union of nominal types, told apart by the member '$type'.
//
// '@schemas.of[#User]()' writes the schemas as well, which follow from the definition of the type. A key can have
// another one: '@schemas.of[#User](name = schemas.string |> schemas.min_length(1))'.
of = (..written : #Syntax, .. = labeled : #Syntax) -> #Syntax {
	cases = arrays.of(..written)
	keys = maps.of(..labeled)
	is_single = arrays.length(cases) == 1
	cases
	|> (_ ? is_single && arrays.at(cases, 0).0 == "Type") { type_syntax(arrays.at(cases, 0), arrays.of(), keys) }
	 & (_ ? not(maps.is_empty(keys))) { syntax.error(usage) }
	 & (_) { @if(is_single, single_syntax(arrays.at(cases, 0)), several_syntax(cases)) }
}

single_syntax = (written : #Syntax) -> #Syntax {
	body = syntax.unbraced(written)
	body
	|> (#Syntax("Set", _, _)) {
		@if(
			is_labeled(body),
			object_syntax(syntax.fields(body), syntax.labeled),
			@if(is_positional(body), tuple_syntax(syntax.elements(body), syntax.set), syntax.error(usage)),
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
	arrays.all(items, (item) { item.0 == "Field" })
}

// Whether every item of a set has its place only.
is_positional = (set : #Syntax) -> Bool {
	items = arrays.at(set.2, 0).2
	arrays.all(items, (item) { item.0 == "Elem" })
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
	arrays.map_indexed(values, (index, value) { (@if(arrays.length(values) == 1, "value", show(index)), value) })
}

// The '#Record' of these members. 'make' writes the value from those of its members, and 'reach' a member of the value:
//
//     {
//         schema0 = schemas.string
//         schema1 = schemas.int
//         #Record(
//             shapes = arrays.of(("name", schema0.shape), ("born", schema1.shape)),
//             read = (members, place) {
//                 read0 = member(members, "name", schema0, place)
//                 read1 = member(members, "born", schema1, place)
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
	map_members = [A](change : (Int, String) -> A) -> Array[A] {
		arrays.map_indexed(members, (index, (name, _)) { change(index, name) })
	}
	names = (prefix : String) -> Array[#Syntax] { map_members((index, _) { syntax.fresh(prefix <> show(index)) }) }
	schemas = names("schema")
	reads = names("read")
	values = names("x")
	input = syntax.fresh("members")
	place = syntax.fresh("place")
	value = syntax.fresh("value")
	shapes = map_members((index, name) {
		syntax.set(arrays.of(syntax.text(name), syntax.get(arrays.at(schemas, index), "shape")))
	})
	read = map_members((index, name) {
		arguments = arrays.of(input, syntax.text(name), arrays.at(schemas, index), place)
		(arrays.at(reads, index), syntax.call(`member, arguments))
	})
	written = map_members((index, name) {
		write = syntax.get(arrays.at(schemas, index), "write")
		syntax.set(arrays.of(syntax.text(name), syntax.call(write, arrays.of(reach(value, index)))))
	})
	made = syntax.call(`#Ok, arrays.of(make(values)))
	accepted = arrays.map(values, (value) { syntax.constructed({ `#Ok }.1, arrays.of(value), arrays.of()) })
	refused = syntax.call(`#Error, arrays.of(syntax.call(`issues_of_all, reads)))
	result = @if(
		arrays.is_empty(members),
		made,
		syntax.call(syntax.function(arrays.of((accepted, made), (reads, refused))), reads),
	)
	syntax.block(
		arrays.map_indexed(members, (index, (_, schema)) { (arrays.at(schemas, index), schema) }),
		syntax.apply(`#Record, arrays.of(), arrays.of(
			("shapes", syntax.call(`{ arrays.of }, shapes)),
			("read", syntax.function(arrays.of((arrays.of(input, place), syntax.block(read, result))))),
			("write", syntax.function(arrays.of((arrays.of(value), syntax.call(`{ arrays.of }, written))))),
		)),
	)
}

object_syntax = (
	members : Array[(String, #Syntax)],
	finish  : (Array[(String, #Syntax)]) -> #Syntax,
) -> #Syntax {
	names = arrays.map(members, ((name, _)) { name })
	make = (values : Array[#Syntax]) -> #Syntax { finish(arrays.zip(names, values)) }
	reach = (value : #Syntax, index : Int) -> #Syntax { syntax.get(value, arrays.at(names, index)) }
	syntax.call(`record, arrays.of(fields_syntax(members, make, reach)))
}

tuple_syntax = (items : Array[#Syntax], finish : (Array[#Syntax]) -> #Syntax) -> #Syntax {
	members = arrays.map_indexed(items, (index, item) { (show(index), item) })
	syntax.call(`tuple, arrays.of(fields_syntax(members, finish, syntax.at)))
}

nominal_syntax = (constructor : (name = String, set = #Syntax)) -> #Syntax {
	callee = syntax.var(constructor.name)
	body = @if(
		is_labeled(constructor.set),
		object_syntax(syntax.fields(constructor.set), (values) { syntax.apply(callee, arrays.of(), values) }),
		positional_syntax(callee, syntax.elements(constructor.set)),
	)
	identity = arrays.of(("identity", syntax.text(constructor.name)))
	syntax.apply(`named, arrays.of(body, syntax.text(tag_of(constructor.name))), identity)
}

// A nominal type with one position is written as what it holds, and with several as an array.
positional_syntax = (callee : #Syntax, items : Array[#Syntax]) -> #Syntax {
	@if(
		arrays.length(items) == 1,
		newtype_syntax(callee, arrays.at(items, 0)),
		tuple_syntax(items, (values) { syntax.call(callee, values) }),
	)
}

newtype_syntax = (callee : #Syntax, item : #Syntax) -> #Syntax {
	inner = syntax.fresh("inner")
	value = syntax.fresh("value")
	make = syntax.function(arrays.of((arrays.of(inner), syntax.call(callee, arrays.of(inner)))))
	unwrap = syntax.function(arrays.of((arrays.of(value), syntax.at(value, 0))))
	syntax.call(`transform, arrays.of(item, make, unwrap))
}

several_syntax = (written : Array[#Syntax]) -> #Syntax {
	constructors = arrays.choose(written, (item) { constructor_of(syntax.unbraced(item)) })
	// What is wrong with a case has been said already.
	arrays.find(written, (item) { item.0 == "Error" })
	|> (#Some(mistake)) { mistake }
	 & (#None()) {
		@if(arrays.length(constructors) < arrays.length(written), syntax.error(usage), union_syntax(constructors))
	 }
}

union_syntax = (constructors : Array[(name = String, set = #Syntax)]) -> #Syntax {
	cases = arrays.map_indexed(constructors, (index, constructor) {
		case_syntax(constructor, syntax.fresh("fields" <> show(index)))
	})
	bindings = arrays.map(cases, (item) { item.binding })
	variants = arrays.map(cases, (item) { item.variant })
	write = syntax.function(arrays.map(cases, (item) { (arrays.of(item.pattern), item.body) }))
	syntax.block(bindings, syntax.apply(`union, variants, arrays.of(("write", write))))
}

// The parts that one case adds to a union: the binding of its fields, its variant, and the branch that writes it.
Case = (binding = (#Syntax, #Syntax), variant = #Syntax, pattern = #Syntax, body = #Syntax)

case_syntax = (constructor : (name = String, set = #Syntax), fields : #Syntax) -> Case {
	(labeled, members) = members_of(constructor.set)
	labels = arrays.map(members, ((label, _)) { label })
	tag = syntax.text(tag_of(constructor.name))
	callee = syntax.var(constructor.name)
	make = (values : Array[#Syntax]) -> #Syntax {
		@if(labeled, syntax.apply(callee, arrays.of(), arrays.zip(labels, values)), syntax.call(callee, values))
	}
	reach = (value : #Syntax, index : Int) -> #Syntax {
		@if(labeled, syntax.get(value, arrays.at(labels, index)), syntax.at(value, index))
	}
	names = arrays.map_indexed(members, (index, _) { syntax.fresh("x" <> show(index)) })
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

// The schema of a type, whose keys have the schemas that are given, and otherwise those of their types. 'around' has
// the types whose schemas are being written, each with the name of a function that returns the schema: data can contain
// data of its own type.
type_syntax = (type : #Syntax, around : Array[(#Syntax, #Syntax)], overrides : #Map[String, #Syntax]) -> #Syntax {
	bare = syntax.bare(type)
	arrays.find(around, ((inner, _)) { inner == bare })
	|> (#Some((_, make))) { syntax.call(`lazy, arrays.of(make)) }
	 & (#None()) {
		make = syntax.fresh("schema_of" <> show(arrays.length(around)))
		inside = arrays.append(around, arrays.of((bare, make)))
		written = form_syntax(type, overrides, (part) { type_syntax(part, inside, maps.of()) })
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
form_syntax = (type : #Syntax, overrides : #Map[String, #Syntax], of : (#Syntax) -> #Syntax) -> #Syntax {
	syntax.form_of(type)
	|> (syntax.#Keys(positions, labels)) {
		key_schemas(type, positions, labels, overrides, of)
		|> (#Ok((items, members))) { single_syntax(@if(arrays.is_empty(items), syntax.labeled(members), syntax.set(items))) }
		 & (#Error(mistake)) { mistake }
	}
	 & (syntax.#Name(name, ..) ? maps.is_empty(overrides) && name == instant_name) { `instant }
	 & (syntax.#Name(name, ..) ? maps.is_empty(overrides) && name == duration_name) { `duration }
	 & (syntax.#Name(name, ..) ? maps.is_empty(overrides) && name == decimal_name) { `decimal }
	 & (syntax.#Name(name, ..) ? strings.starts_with(name, "#") && name != map_name) {
		single_syntax(constructor_call(type, overrides, of))
	 }
	 & (_ ? not(maps.is_empty(overrides))) {
		syntax.error("@schemas.of: '" <> syntax.type_text(type) <> "' has no keys, so none can have a schema of its own.")
	 }
	 & (syntax.#Name(name, arguments)) {
		name
		|> ("String") { `string }
		 & ("Int") { `int }
		 & ("Float") { `float }
		 & ("Bytes") { `bytes }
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
	narrowed = (value : A) -> Result[B, String] { results.from_option(narrow(value), message) }
	transform_or_fail(schema, narrowed, widen)
}

either_syntax = (type : #Syntax, members : Array[#Syntax], of : (#Syntax) -> #Syntax) -> #Syntax {
	forms = arrays.map(members, syntax.form_of)
	values = arrays.choose(forms, (form) { form |> (syntax.#Literal(value)) { #Some(value) } & (_) { #None() } })
	names = names_of(members)
	covers = [A](items : Array[A]) -> Bool { arrays.length(items) == arrays.length(members) }
	forms
	|> (_ ? is_json(type, members)) { `anything }
	 & (_ ? covers(values)) { syntax.call(`one_of, values) }
	 & (_ ? names == bool_names) { `bool }
	 & (_ ? names == option_names) {
		arguments = arrays.flat_map(forms, (form) {
			form |> (syntax.#Name(arguments, ..)) { arguments } & (_) { arrays.of() }
		})
		syntax.call(`optional, arrays.map(arguments, of))
	 }
	 & (_ ? covers(names)) {
		several_syntax(arrays.map(members, (member) { constructor_call(member, maps.of(), of) }))
	 }
	 & (_) { no_schema(type) }
}

// The names of the members of a union that have one, sorted.
names_of = (members : Array[#Syntax]) -> Array[String] {
	arrays.choose(members, (member) {
		syntax.form_of(member) |> (syntax.#Name(name, ..)) { #Some(name) } & (_) { #None() }
	})
	|> arrays.sort
}

// Templates carry the module of a name. Looking at a name does not require calling a macro.
qualified = (name : #Syntax) -> String { syntax.unbraced(name).1 }

bool_names = arrays.of(qualified(`#False), qualified(`#True))
option_names = arrays.of(qualified(`#None), qualified(`#Some))
map_name = qualified(`#Map)
instant_name = qualified(`{ time.#Instant })
duration_name = qualified(`{ time.#Duration })
decimal_name = qualified(`{ decimals.#Decimal })
json_name = qualified(`Json)

// Look through aliases of Json in the definitions that came with the type.
is_json = (type : #Syntax, members : Array[#Syntax]) -> Bool {
	type
	|> (#Syntax("Type", _, parts)) {
		definitions = arrays.at(parts, 1).2
		arrays.find(definitions, (entry) { arrays.at(entry.2, 0).1 == json_name })
		|> (#Some(definition)) {
			syntax.form_of(#Syntax("Type", "", arrays.of(arrays.at(definition.2, 2), arrays.at(parts, 1))))
			|> (syntax.#Either(json)) { arrays.map(members, syntax.bare) == arrays.map(json, syntax.bare) }
			 & (_) { #False() }
		}
		 & (#None()) { #False() }
	}
	 & (_) { #False() }
}

// The call of the constructor of a nominal type, with a schema for each key.
constructor_call = (type : #Syntax, overrides : #Map[String, #Syntax], of : (#Syntax) -> #Syntax) -> #Syntax {
	(syntax.form_of(type), options.map(syntax.contents(type), syntax.form_of))
	|> ((syntax.#Name(name, ..), #Some(syntax.#Keys(positions, labels)))) {
		key_schemas(type, positions, labels, overrides, of)
		|> (#Ok((items, members))) { syntax.apply(syntax.var(name), items, members) }
		 & (#Error(mistake)) { mistake }
	}
	 & (_) { no_schema(type) }
}

// The schemas of the keys of a set type, by position and by label, or what is wrong.
key_schemas = (
	type      : #Syntax,
	positions : Array[#Syntax],
	labels    : Array[(String, #Syntax)],
	overrides : #Map[String, #Syntax],
	of        : (#Syntax) -> #Syntax,
) -> Result[(Array[#Syntax], Array[(String, #Syntax)]), #Syntax] {
	known = arrays.map(labels, ((label, _)) { label })
	arrays.find(maps.keys(overrides), (key) { not(arrays.contains(known, key)) })
	|> (#Some(key)) { #Error(syntax.error("@schemas.of: '" <> syntax.type_text(type) <> "' has no key '" <> key <> "'.")) }
	 & (#None() ? arrays.is_empty(positions) || arrays.is_empty(labels)) {
		schema_for = (member : (String, #Syntax)) {
			(member.0, options.default_with(maps.get(overrides, member.0), () { of(member.1) }))
		}
		#Ok((arrays.map(positions, of), arrays.map(labels, schema_for)))
	 }
	 & (#None()) { #Error(no_schema(type)) }
}

no_schema = (type : #Syntax) -> #Syntax {
	syntax.error("@schemas.of: The type '" <> syntax.type_text(type) <> "' has no schema. Give one for the key that has this type, as in '@schemas.of[#User](name = schemas.string)'.")
}
