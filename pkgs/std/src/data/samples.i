// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Values that a schema accepts, made of pseudo-random choices, as examples and for tests:
//
//     samples.of(schemas.array(schemas.int))      // such as 'arrays.of(3, -70, 0)'
//
// Every kind of value starts with the simplest: choices that are all 0 give 0, "", an empty array, '#None', or the first
// case of a union. 'testing.property' relies on that to find the simplest value for which something fails. Among the
// values are those that programs forget: the greatest integer, a text with a quote, a line break, or an emoji.

(
	std/collections/arrays,
	std/collections/lists,
	(#Map) = std/collections/maps,
	(if, to_float, to_int) = std/core,
	std/data/bytes,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/math,
	std/data/regex,
	std/data/samples/patterns,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Random) = std/system/random,
	std/system/time,
)

(
	of,
)

// A value that the schema accepts. 'size' is about how many elements an array has; the arrays inside it are half as long,
// so that the whole stays small.
of = [A](schema : schemas.#Schema[A], size : Int = 10) <- (_ : #Random) -> A {
	schemas.validate(schema, sampled(schema.shape, size, arrays.of()))
	|> (#Ok(value)) { value }
	 & (#Error(issues)) { panic("samples: the schema does not accept what its shape says. " <> schemas.report(issues)) }
}

// The notes are those that the shape has around it, from the outside in.
sampled = (shape : schemas.Shape, size : Int, notes : Array[schemas.Note]) <- (_ : #Random) -> Json {
	shape
	|> (schemas.#Boolean()) -> Json { random.bool() }
	 & (schemas.#Integer()) -> Json { integer(notes) }
	 & (schemas.#Number()) -> Json { number(notes) }
	 & (schemas.#Text()) -> Json { text(size, notes) }
	 & (schemas.#Sequence(element)) -> Json {
		(least, most) = arrays.fold(notes, (0, math.max_int), (bounds : (Int, Int), note : schemas.Note) {
			note
			|> (schemas.#MinItems(count)) { (math.max(bounds.0, count), bounds.1) }
			 & (schemas.#MaxItems(count)) { (bounds.0, math.min(bounds.1, count)) }
			 & (_) { bounds }
		})
		several(least, most, size, () { sampled(element, size / 2, arrays.of()) })
	 }
	 & (schemas.#Dictionary(member)) -> Json {
		maps.from_array(several(0, math.max_int, size, () { (characters(0, math.max_int, size / 2), sampled(member, size / 2, arrays.of())) }))
	 }
	 & (schemas.#Nullable(inner)) -> Json {
		size == 0 || random.int(0, 4) == 0 |> (#True()) -> Json { #Null() } & (#False()) -> Json { sampled(inner, size, notes) }
	 }
	 & (schemas.#Object(members)) -> Json { object(members, size) }
	 & (schemas.#Tuple(items)) -> Json { arrays.map(items, (item : schemas.Shape) -> Json { sampled(item, size, arrays.of()) }) }
	 & (schemas.#Choice(values)) -> Json { random.pick(values) }
	 & (schemas.#Union(cases)) -> Json {
		(name, inner) = random.pick(@if(size == 0, ending(cases, 0), cases))
		object(schemas.plain(inner) |> (schemas.#Object(members)) { members } & (_) { arrays.of() }, size)
		|> (members) -> Json { @if(maps.is_empty(members), name, maps.insert(members, "$type", name)) }
	 }
	 & (schemas.#Named(_, _, inner)) -> Json { sampled(inner, size, notes) }
	 & (schemas.#Lazy(later)) -> Json { sampled(later(), size / 2, notes) }
	 & (schemas.#Noted(inner, schemas.#Accepts(accepts))) -> Json { accepted(() { sampled(inner, size, notes) }, accepts) }
	 & (schemas.#Noted(inner, schemas.#Default(value))) -> Json {
		random.int(0, 4) == 0 |> (#True()) -> Json { value } & (#False()) -> Json { sampled(inner, size, notes) }
	 }
	 & (schemas.#Noted(inner, note)) -> Json { sampled(inner, size, arrays.append(notes, arrays.of(note))) }
	 & (schemas.#Anything()) -> Json { anything(size) }
}

object = (members : Array[(String, schemas.Shape)], size : Int) <- (_ : #Random) -> #Map[String, Json] {
	maps.from_array(arrays.map(members, ((name, shape)) { (name, sampled(shape, size, arrays.of())) }))
}

anything = (size : Int) <- (_ : #Random) -> Json {
	random.int(0, @if(size == 0, 5, 7))
	|> (0) -> Json { #Null() }
	 & (1) -> Json { random.bool() }
	 & (2) -> Json { integer(arrays.of()) }
	 & (3) -> Json { number(arrays.of()) }
	 & (4) -> Json { text(size, arrays.of()) }
	 & (5) -> Json { sampled(schemas.#Sequence(schemas.#Anything()), size, arrays.of()) }
	 & (_) -> Json { sampled(schemas.#Dictionary(schemas.#Anything()), size, arrays.of()) }
}

// Repeats 'make' until 'accepts' accepts what it gives.
accepted = [A, N](make : () <- (..N) -> A, accepts : (A) -> Bool, left : Int = 1000) -> A {
	value = make()
	accepts(value)
	|> (#True()) { value }
	 & (#False()) {
		left == 1
		|> (#True()) { panic("samples: a check of the schema refused 1,000 values in a row. Bounds or a pattern would guide the choice.") }
		 & (#False()) { accepted(make, accepts, left - 1) }
	 }
}

// Between 'least' and 'most' values, and about 'size' if both allow it. Each has a choice of its own to be there, so
// that a value can be taken out of the middle.
several = [A, N](least : Int, most : Int, size : Int, make : () <- (..N, #Random) -> A) <- (_ : #Random) -> Array[A] {
	more = (count : Int) { count < least || { count < most && random.int(0, size + 1) > 0 } }
	collected(more, make, 0, lists.#Nil())
}

collected = [A, N](more : (Int) <- (..N) -> Bool, make : () <- (..N) -> A, count : Int, made : lists.List[A]) -> Array[A] {
	more(count)
	|> (#True()) { collected(more, make, count + 1, lists.#Cons(make(), made)) }
	 & (#False()) { arrays.reverse(lists.to_array(made)) }
}

// The cases that come to an end after as few steps into the schema of recursive data as possible.
ending = (cases : Array[(String, schemas.Shape)], steps : Int) -> Array[(String, schemas.Shape)] {
	found = arrays.filter(cases, ((_, shape)) { ends(shape, steps) })
	arrays.is_empty(found) && steps < 10 |> (#True()) { ending(cases, steps + 1) } & (#False()) { @if(arrays.is_empty(found), cases, found) }
}

ends = (shape : schemas.Shape, steps : Int) -> Bool {
	shape
	|> (schemas.#Lazy(later)) { steps > 0 && ends(later(), steps - 1) }
	 & (schemas.#Object(members)) { arrays.all(members, ((_, inner)) { ends(inner, steps) }) }
	 & (schemas.#Tuple(items)) { arrays.all(items, (inner) { ends(inner, steps) }) }
	 & (schemas.#Union(cases)) { arrays.exists(cases, ((_, inner)) { ends(inner, steps) }) }
	 & (schemas.#Named(_, _, inner)) { ends(inner, steps) }
	 & (schemas.#Noted(inner, _)) { ends(inner, steps) }
	 & (_) { #True() }
}

// ---- Numbers ----

integer = (notes : Array[schemas.Note]) <- (_ : #Random) -> Int {
	whole = (value : Json, other : Int) -> Int { value |> (number : Int) { number } & (_) { other } }
	(low, high) = arrays.fold(notes, (math.min_int, math.max_int), (bounds : (Int, Int), note : schemas.Note) {
		note
		|> (schemas.#Minimum(value)) { (math.max(bounds.0, whole(value, math.min_int)), bounds.1) }
		 & (schemas.#Maximum(value)) { (bounds.0, math.min(bounds.1, whole(value, math.max_int))) }
		 & (_) { bounds }
	})
	between(low, high)
}

// An integer from 'low' to 'high'. The nearest one to 0 is the simplest. Numbers of any length are equally frequent, so
// that small ones are not rare, and the two bounds are frequent as well. Every number takes the same choices, so that
// one of them made less leads from a bound to a large number, and from that to a small one.
between = (low : Int, high : Int) <- (_ : #Random) -> Int {
	start = math.max(low, math.min(high, 0))
	above = high - start
	below = low == math.min_int |> (#True()) { math.max_int } & (#False()) { start - low }
	furthest = math.max(above, below)
	bits = random.int(0, 68)
	distance = random.int(0, math.max(1, @if(bits > 62, furthest, math.min(furthest, math.pow(2, bits)))))
	down = above == 0 || { below > 0 && random.bool() }
	@if(
		bits > 62,
		@if(down, low, high),
		@if(down, start - math.min(distance, below), start + math.min(distance, above)),
	)
}

number = (notes : Array[schemas.Note]) <- (_ : #Random) -> Float {
	size = (value : Json, other : Float) -> Float { value |> (number : Float) { number } & (number : Int) { to_float(number) } & (_) { other } }
	(low, high) = arrays.fold(notes, (0.0 - greatest, greatest), (bounds : (Float, Float), note : schemas.Note) {
		note
		|> (schemas.#Minimum(value)) { (math.max(bounds.0, size(value, bounds.0)), bounds.1) }
		 & (schemas.#Maximum(value)) { (bounds.0, math.min(bounds.1, size(value, bounds.1))) }
		 & (_) { bounds }
	})
	// Below 2 to the power of 53, every integer is a 'Float'.
	near = (value : Float) -> Int { to_int(math.max(-9007199254740992.0, math.min(9007199254740992.0, value))) }
	whole = to_float(between(near(low), near(high)))
	found = random.int(0, 4)
		|> (0) { whole }
		 & (1) { whole + to_float(random.int(0, 1000)) / 1000.0 }
		 & (2) { random.pick(arrays.of(0.1, 1.0e-7, 1.0e21, 5.0e-324, -0.0, greatest)) }
		 & (_) { random.pick(arrays.of(high, low)) }
	math.max(low, math.min(high, found))
}

greatest = 1.7976931348623157e308

// ---- Texts ----

text = (size : Int, notes : Array[schemas.Note]) <- (_ : #Random) -> String {
	(least, most) = arrays.fold(notes, (0, math.max_int), (bounds : (Int, Int), note : schemas.Note) {
		note
		|> (schemas.#MinLength(count)) { (math.max(bounds.0, count), bounds.1) }
		 & (schemas.#MaxLength(count)) { (bounds.0, math.min(bounds.1, count)) }
		 & (_) { bounds }
	})
	expressions = arrays.choose(notes, (note : schemas.Note) -> Option[String] { note |> (schemas.#Pattern(expression)) { #Some(expression) } & (_) { #None() } })
	formats = arrays.choose(notes, (note : schemas.Note) -> Option[String] { note |> (schemas.#Format(name) ? arrays.contains(known_formats, name)) { #Some(name) } & (_) { #None() } })
	fits = (made : String) {
		// Two surrogates are one character.
		length = arrays.count(strings.codes(made), (code) { code < 56320 || code > 57343 })
		length >= least && length <= most && arrays.all(expressions, (expression) { regex.is_match(made, expression) })
	}
	(arrays.first(expressions), arrays.first(formats))
	|> ((#Some(expression), _)) { accepted(() { matched(expression, math.max(size, least + 1)) }, fits) }
	 & ((_, #Some(name))) { accepted(() { formatted(name, size) }, fits) }
	 & (_) { characters(least, most, size) }
}

matched = (expression : String, size : Int) <- (_ : #Random) -> String {
	catch(() { patterns.matching(expression, () { characters(0, math.max_int, size / 2) }, () { random.int(0, size + 1) > 0 }) })
	|> (#Ok(made)) { made }
	 & (#Error(what)) { panic("samples: no text is made for the pattern '" <> expression <> "', because of " <> what <> ".") }
}

known_formats = arrays.of("byte", "date", "date-time", "email", "uri", "uuid")

formatted = (name : String, size : Int) <- (_ : #Random) -> String {
	// Seconds from the year 1 to the year 9999.
	moment = () { time.since_epoch(time.seconds(between(-62135596800, 253402300799))) }
	hex = (count : Int) { several(count, count, 0, () { strings.at("0123456789abcdef", random.int(0, 16)) }) |> strings.join("") }
	name
	|> ("byte") { encoding.to_base64(bytes.from_array(several(0, math.max_int, size, () { random.int(0, 256) }))) }
	 & ("date") { strings.take(time.format(moment()), 10) }
	 & ("date-time") { time.format(moment()) }
	 & ("email") { matched("^[a-z][a-z0-9.+-]*@[a-z][a-z0-9-]*\\.example$", size) }
	 & ("uri") { matched("^https?://[a-z][a-z0-9-]*\\.example(/[a-z0-9._~%&=+-]*)*(\\?[a-z0-9=&]*)?$", size) }
	 & (_) { hex(8) <> "-" <> hex(4) <> "-4" <> hex(3) <> "-a" <> hex(3) <> "-" <> hex(12) }
}

// Between 'least' and 'most' characters, as JSON Schema counts them.
characters = (least : Int, most : Int, size : Int) <- (_ : #Random) -> String {
	several(least, most, size, () { arrays.at(usual, random.int(0, arrays.length(usual))) }) |> strings.join("")
}

// The first is the simplest.
usual = arrays.append(
	strings.chars("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -_.,:;!?'\"`/\\|()[]{}<>@#$%^&*+=~\n\t\r"),
	arrays.of("\u{0}", "\u{7f}", "é", "ß", "İ", "日", "\u{301}", "\u{200d}", "\u{2028}", "\u{feff}", "😀"),
)
