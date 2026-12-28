// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Values that a schema accepts, made of pseudo-random choices, as examples and for tests:
//
//     samples.of(schemas.array(schemas.int)) // such as 'arrays.of(3, -70, 0)'
//
// Every kind of value starts with the simplest: choices that are all 0 give 0, "", an empty array, '#None', or the
// first case of a union. 'testing.property' relies on that to find the simplest value for which something fails. Among
// the values are those that programs forget: the greatest integer, a text with a quote, a line break, or an emoji.

(
	std/collections/arrays,
	std/collections/lists,
	(#Map) = std/collections/maps,
	(if, to_float, to_int) = std/core,
	std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/math,
	std/data/regex,
	std/data/samples/patterns,
	std/data/schemas,
	std/data/strings,
	(catch) = std/failures,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	(#Random) = std/system/random,
	std/system/time,
)

(
	of,
)

// of returns a value that the schema accepts. 'size' is about how many elements an array has; the arrays inside it are
// half as long, so that the whole stays small. It stops the program for a pattern that no text is made for, and for a
// check that refuses 1,000 values in a row.
of = [A](schema : schemas.#Schema[A], size : Int = 10) <- (_ : #Random) -> A {
	schemas.validate(schema, sample(schema.shape, size, arrays.of()))
	|> (#Ok(value)) { value }
	 & (#Error(issues)) { panic("samples.of: the schema does not accept what its shape says. " <> schemas.report(issues)) }
}

// The notes are those that the shape has around it, from the outside in.
sample = (shape : schemas.Shape, size : Int, notes : Array[schemas.Note]) <- (_ : #Random) -> Json {
	shape
	|> (schemas.#Boolean()) { random.bool() }
	 & (schemas.#Integer()) { integer(notes) }
	 & (schemas.#Number()) { number(notes) }
	 & (schemas.#Text()) { text(size, notes) }
	 & (schemas.#Sequence(element)) {
		(least, most) = arrays.fold(notes, (least = 0, most = math.max_int), (bounds, note) {
			note
			|> (schemas.#MinItems(count)) { (least = math.max(bounds.least, count), most = bounds.most) }
			 & (schemas.#MaxItems(count)) { (least = bounds.least, most = math.min(bounds.most, count)) }
			 & (_) { bounds }
		})
		several(least, most, size, () { sample(element, size / 2, arrays.of()) })
	 }
	 & (schemas.#Dictionary(member)) {
		maps.from_array(several(0, math.max_int, size, () {
			(characters(0, math.max_int, size / 2), sample(member, size / 2, arrays.of()))
		}))
	 }
	 & (schemas.#Nullable(inner)) {
		@if(size == 0 || random.int(0, 4) == 0, json.#Null(), sample(inner, size, notes))
	 }
	 & (schemas.#Object(members)) { object(members, size) }
	 & (schemas.#Tuple(items)) { arrays.map(items, (item) { sample(item, size, arrays.of()) }) }
	 & (schemas.#Choice(values)) { random.pick(values) }
	 & (schemas.#Union(cases)) {
		(name, inner) = random.pick(@if(size == 0, finite_cases(cases, 0), cases))
		keys = schemas.plain(inner) |> (schemas.#Object(members)) { members } & (_) { arrays.of() }
		members = object(keys, size)
		@if(maps.is_empty(members), name, maps.insert(members, "$type", name))
	 }
	 & (schemas.#Named(shape = inner, ..)) { sample(inner, size, notes) }
	 & (schemas.#Lazy(later)) { sample(later(), size / 2, notes) }
	 & (schemas.#Noted(inner, schemas.#Accepts(accepts))) { first_accepted(() { sample(inner, size, notes) }, accepts) }
	 & (schemas.#Noted(inner, schemas.#Default(value))) { @if(random.int(0, 4) == 0, value, sample(inner, size, notes)) }
	 & (schemas.#Noted(inner, note)) { sample(inner, size, arrays.append(notes, arrays.of(note))) }
	 & (schemas.#Anything()) { anything(size) }
}

object = (members : Array[(String, schemas.Shape)], size : Int) <- (_ : #Random) -> #Map[String, Json] {
	maps.from_array(arrays.map(members, ((name, shape)) { (name, sample(shape, size, arrays.of())) }))
}

anything = (size : Int) <- (_ : #Random) -> Json {
	random.int(0, @if(size == 0, 5, 7))
	|> (0) { json.#Null() }
	 & (1) { random.bool() }
	 & (2) { integer(arrays.of()) }
	 & (3) { number(arrays.of()) }
	 & (4) { text(size, arrays.of()) }
	 & (5) { sample(schemas.#Sequence(schemas.#Anything()), size, arrays.of()) }
	 & (_) { sample(schemas.#Dictionary(schemas.#Anything()), size, arrays.of()) }
}

// The first value of 'make' that 'wanted' accepts.
first_accepted = [A, N](make : () <- (..N) -> A, wanted : (A) -> Bool, tries : Int = 1000) -> A {
	value = make()
	@if(
		wanted(value),
		value,
		@if(
			tries > 1,
			first_accepted(make, wanted, tries = tries - 1),
			panic("samples.of: a check of the schema refused 1,000 values in a row. Bounds or a pattern would guide the choice."),
		),
	)
}

// Between 'least' and 'most' values, and about 'size' if both allow it. Each has a choice of its own to be there, so
// that a value can be taken out of the middle.
several = [A, N](least : Int, most : Int, size : Int, make : () <- (..N, #Random) -> A) <- (_ : #Random) -> Array[A] {
	continues = (count : Int) { count < least || { count < most && random.int(0, size + 1) > 0 } }
	collect(continues, make)
}

collect = [A, N](
	continues : (Int) <- (..N) -> Bool,
	make      : () <- (..N) -> A,
	count     : Int = 0,
	items     : lists.List[A] = lists.#Nil(),
) -> Array[A] {
	@if(
		continues(count),
		collect(continues, make, count = count + 1, items = lists.#Cons(make(), items)),
		arrays.reverse(lists.to_array(items)),
	)
}

// The cases that come to an end after as few steps into the schema of recursive data as possible.
finite_cases = (cases : Array[(String, schemas.Shape)], steps : Int) -> Array[(String, schemas.Shape)] {
	found = arrays.filter(cases, ((_, shape)) { ends(shape, steps) })
	@if(arrays.is_empty(found), @if(steps < 10, finite_cases(cases, steps + 1), cases), found)
}

// The shapes of data that can be made without another level of the shape: an array and a dictionary can be empty, and a
// value can be null.
Finite =
	schemas.#Anything | schemas.#Boolean | schemas.#Integer | schemas.#Number | schemas.#Text | schemas.#Sequence |
	schemas.#Dictionary | schemas.#Nullable | schemas.#Choice

ends = (shape : schemas.Shape, steps : Int) -> Bool {
	shape
	|> (schemas.#Lazy(later)) { steps > 0 && ends(later(), steps - 1) }
	 & (schemas.#Object(members)) { arrays.all(members, ((_, inner)) { ends(inner, steps) }) }
	 & (schemas.#Tuple(items)) { arrays.all(items, (inner) { ends(inner, steps) }) }
	 & (schemas.#Union(cases)) { arrays.exists(cases, ((_, inner)) { ends(inner, steps) }) }
	 & (schemas.#Named(shape = inner, ..)) { ends(inner, steps) }
	 & (schemas.#Noted(inner, _)) { ends(inner, steps) }
	 & (_ : Finite) { #True() }
}

// ---- Numbers ----

integer = (notes : Array[schemas.Note]) <- (_ : #Random) -> Int {
	bound_of = (value : Json, other : Int) -> Int { value |> (number : Int) { number } & (_) { other } }
	(low, high) = arrays.fold(notes, (low = math.min_int, high = math.max_int), (bounds, note) {
		note
		|> (schemas.#Minimum(value)) { (low = math.max(bounds.low, bound_of(value, math.min_int)), high = bounds.high) }
		 & (schemas.#Maximum(value)) { (low = bounds.low, high = math.min(bounds.high, bound_of(value, math.max_int))) }
		 & (_) { bounds }
	})
	integer_between(low, high)
}

// An integer from 'low' to 'high'. The nearest one to 0 is the simplest. Numbers of any length are equally frequent, so
// that small ones are not rare, and the two bounds are frequent as well. Every number takes the same choices, so that
// one of them made less leads from a bound to a large number, and from that to a small one.
integer_between = (low : Int, high : Int) <- (_ : #Random) -> Int {
	start = math.max(low, math.min(high, 0))
	above = high - start
	below = @if(low == math.min_int, math.max_int, start - low)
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
	bound_of = (value : Json, other : Float) -> Float {
		value
		|> (number : Float) { number }
		 & (number : Int) { to_float(number) }
		 & (_) { other }
	}
	(low, high) = arrays.fold(notes, (low = -max_float, high = max_float), (bounds, note) {
		note
		|> (schemas.#Minimum(value)) { (low = math.max(bounds.low, bound_of(value, bounds.low)), high = bounds.high) }
		 & (schemas.#Maximum(value)) { (low = bounds.low, high = math.min(bounds.high, bound_of(value, bounds.high))) }
		 & (_) { bounds }
	})
	// Below 2 to the power of 53, every integer is a 'Float'.
	exact_int = (value : Float) -> Int { to_int(math.max(-9007199254740992.0, math.min(9007199254740992.0, value))) }
	whole = to_float(integer_between(exact_int(low), exact_int(high)))
	candidate = random.int(0, 4)
		|> (0) { whole }
		 & (1) { whole + to_float(random.int(0, 1000)) / 1000.0 }
		 & (2) { random.pick(arrays.of(0.1, 1.0e-7, 1.0e21, 5.0e-324, -0.0, max_float)) }
		 & (_) { random.pick(arrays.of(high, low)) }
	math.max(low, math.min(high, candidate))
}

max_float = 1.7976931348623157e308

// ---- Texts ----

text = (size : Int, notes : Array[schemas.Note]) <- (_ : #Random) -> String {
	(least, most) = arrays.fold(notes, (least = 0, most = math.max_int), (bounds, note) {
		note
		|> (schemas.#MinLength(count)) { (least = math.max(bounds.least, count), most = bounds.most) }
		 & (schemas.#MaxLength(count)) { (least = bounds.least, most = math.min(bounds.most, count)) }
		 & (_) { bounds }
	})
	expressions = arrays.choose(notes, (note) {
		note |> (schemas.#Pattern(expression)) { #Some(expression) } & (_) { #None() }
	})
	formats = arrays.choose(notes, (note) {
		note |> (schemas.#Format(name : KnownFormat)) { #Some(name) } & (_) { #None() }
	})
	fits = (candidate : String) {
		// Two surrogates are one character.
		length = arrays.count(strings.codes(candidate), (code) { code < 56320 || code > 57343 })
		length >= least && length <= most && arrays.all(expressions, (expression) { regex.is_match(candidate, expression) })
	}
	(arrays.first(expressions), arrays.first(formats))
	|> ((#Some(expression), _)) { first_accepted(() { matching_text(expression, math.max(size, least + 1)) }, fits) }
	 & ((_, #Some(name))) { first_accepted(() { formatted_text(name, size) }, fits) }
	 & (_) { characters(least, most, size) }
}

matching_text = (expression : String, size : Int) <- (_ : #Random) -> String {
	catch(() {
		patterns.matching(expression, () { characters(0, math.max_int, size / 2) }, () { random.int(0, size + 1) > 0 })
	})
	|> (#Ok(match)) { match }
	 & (#Error(patterns.#Unsupported(construct))) {
		panic("samples.of: no text is made for the pattern '" <> expression <> "', because of " <> construct <> ".")
	 }
}

// The formats of which texts are made.
KnownFormat = "byte" | "date" | "date-time" | "email" | "uri" | "uuid"

formatted_text = (format : KnownFormat, size : Int) <- (_ : #Random) -> String {
	// Seconds from the year 1 to the year 9999.
	moment = () { time.since_epoch(time.seconds(integer_between(-62135596800, 253402300799))) }
	hex = (count : Int) {
		several(count, count, 0, () { strings.at("0123456789abcdef", random.int(0, 16)) }) |> strings.join("")
	}
	format
	|> ("byte") { encoding.to_base64(bytes.from_array(several(0, math.max_int, size, () { random.int(0, 256) }))) }
	 & ("date") { strings.take(time.format(moment()), 10) }
	 & ("date-time") { time.format(moment()) }
	 & ("email") { matching_text("^[a-z][a-z0-9.+-]*@[a-z][a-z0-9-]*\\.example$", size) }
	 & ("uri") { matching_text("^https?://[a-z][a-z0-9-]*\\.example(/[a-z0-9._~%&=+-]*)*(\\?[a-z0-9=&]*)?$", size) }
	 & ("uuid") { hex(8) <> "-" <> hex(4) <> "-4" <> hex(3) <> "-a" <> hex(3) <> "-" <> hex(12) }
}

// Between 'least' and 'most' characters, as JSON Schema counts them.
characters = (least : Int, most : Int, size : Int) <- (_ : #Random) -> String {
	several(least, most, size, () { arrays.at(usual_characters, random.int(0, arrays.length(usual_characters))) })
	|> strings.join("")
}

// The first is the simplest.
usual_characters = arrays.append(
	strings.chars("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -_.,:;!?'\"`/\\|()[]{}<>@#$%^&*+=~\n\t\r"),
	arrays.of("\u{0}", "\u{7f}", "é", "ß", "İ", "日", "\u{301}", "\u{200d}", "\u{2028}", "\u{feff}", "😀"),
)
