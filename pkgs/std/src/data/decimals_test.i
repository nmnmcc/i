// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(compare, show) = std/core,
	std/data/decimals,
	std/data/json,
	std/data/schemas,
	(#None, #Some) = std/options,
	(#Error) = std/results,
	std/testing,
)

(
	numbers_are_read,
	equal_numbers_are_equal,
	arithmetic_is_exact,
	more_than_200000_places_stop_the_program,
	rounding_follows_its_mode,
	numbers_order_as_numbers,
	a_text_is_read_back,
	numbers_are_shown_as_their_source,
	a_schema_keeps_every_digit,
)

numbers_are_read = () {
	texts = arrays.of("12.50", "-3", "1.5e3", "+.5", "7.", "0.000", "-0", "123456789012345678901234567890.1")
	testing.equal(
		arrays.map(texts, (text) { options.map(decimals.parse(text), decimals.to_text) }),
		arrays.map(arrays.of("12.5", "-3", "1500", "0.5", "7", "0", "0", "123456789012345678901234567890.1"), #Some),
	)
	testing.each(arrays.of("", "-", ".", "1.2.3", "1,5", " 1", "1 ", "e5", "1e", "1e+", "0x10", "NaN", "1e999999"), (text) {
		testing.equal(decimals.parse(text), #None())
	})
	testing.equal(testing.panics(() { decimals.of("ten") }), "decimals.of: 'ten' is not a decimal number.")
	testing.equal(decimals.to_int(decimals.of("15e1")), #Some(150))
	testing.equal(decimals.to_int(decimals.of("1.5")), #None())
	testing.equal(decimals.to_int(decimals.of("1e19")), #None())
	testing.equal(decimals.from_int(-7), decimals.of("-7"))
	testing.equal(decimals.to_float(decimals.of("0.1")), 0.1)
}

equal_numbers_are_equal = () {
	one_and_a_half = decimals.of("1.5")
	testing.equal(decimals.of("1.50"), one_and_a_half)
	testing.equal(decimals.of("15e-1"), one_and_a_half)
	testing.equal(decimals.of("001.5"), one_and_a_half)
	testing.equal(decimals.of("-0.0"), decimals.of("0"))
}

arithmetic_is_exact = () {
	testing.equal(decimals.add(decimals.of("0.1"), decimals.of("0.2")), decimals.of("0.3"))
	testing.equal(
		decimals.subtract(decimals.of("1"), decimals.of("0.0000000000000000000001")),
		decimals.of("0.9999999999999999999999"),
	)
	testing.equal(decimals.multiply(decimals.of("-1.1"), decimals.of("1.1")), decimals.of("-1.21"))
	testing.equal(decimals.divide(decimals.of("1"), decimals.of("3"), 5), decimals.of("0.33333"))
	testing.equal(decimals.divide(decimals.of("-22"), decimals.of("7"), 2), decimals.of("-3.14"))
	testing.equal(decimals.divide(decimals.of("1e20"), decimals.of("0.001"), 0), decimals.of("1e23"))
	testing.equal(
		testing.panics(() { decimals.divide(decimals.of("1"), decimals.of("0"), 2) }),
		"decimals.divide: division by zero.",
	)
	amounts = arrays.of(decimals.of("19.99"), decimals.of("0.01"), decimals.of("-5"))
	testing.equal(decimals.sum(amounts), decimals.of("15"))
	testing.equal(decimals.sum(arrays.of()), decimals.of("0"))
	testing.equal(decimals.negate(decimals.of("-2.5")), decimals.of("2.5"))
	testing.equal(decimals.abs(decimals.of("-2.5")), decimals.of("2.5"))
	testing.equal(decimals.abs(decimals.of("2.5")), decimals.of("2.5"))
	testing.equal(decimals.sign(decimals.of("-2")), -1)
	testing.equal(decimals.sign(decimals.of("0")), 0)
	testing.equal(decimals.sign(decimals.of("0.01")), 1)
}

more_than_200000_places_stop_the_program = () {
	one = decimals.of("1")
	testing.equal(testing.panics(() { decimals.round(one, places = -200001) }), "decimals.round: there are too many places.")
	testing.equal(testing.panics(() { decimals.format(one, 200001) }), "decimals.format: there are too many places.")
	testing.equal(testing.panics(() { decimals.divide(one, one, 200001) }), "decimals.divide: there are too many places.")
}

rounding_follows_its_mode = () {
	values = arrays.map(arrays.of("2.5", "-2.5", "2.51", "-2.51", "3.5", "-0.4"), decimals.of)
	rounded = (rounding : decimals.Rounding) {
		arrays.map(values, (value) { decimals.to_text(decimals.round(value, rounding = rounding)) })
	}
	testing.equal(rounded(decimals.#HalfUp()), arrays.of("3", "-3", "3", "-3", "4", "0"))
	testing.equal(rounded(decimals.#HalfEven()), arrays.of("2", "-2", "3", "-3", "4", "0"))
	testing.equal(rounded(decimals.#Down()), arrays.of("2", "-2", "2", "-2", "3", "0"))
	testing.equal(rounded(decimals.#Floor()), arrays.of("2", "-3", "2", "-3", "3", "-1"))
	testing.equal(rounded(decimals.#Ceiling()), arrays.of("3", "-2", "3", "-2", "4", "0"))
	testing.equal(decimals.round(decimals.of("1234.5"), places = -2), decimals.of("1200"))
	testing.equal(decimals.format(decimals.of("12.5"), 2), "12.50")
	testing.equal(decimals.format(decimals.of("-3"), 2), "-3.00")
	testing.equal(decimals.format(decimals.of("0.005"), 2), "0.01")
	testing.equal(decimals.format(decimals.of("9.995"), 2), "10.00")
	testing.equal(decimals.format(decimals.of("1234.5"), 0, rounding = decimals.#HalfEven()), "1234")
}

// thousandths describes a number of thousandths, which 'Int' orders.
thousandths = schemas.int |> schemas.minimum(-10000000) |> schemas.maximum(10000000)

in_thousandths = (count : Int) -> decimals.#Decimal {
	decimals.divide(decimals.from_int(count), decimals.from_int(1000), 3)
}

numbers_order_as_numbers = () {
	testing.property(schemas.array(thousandths), (counts) {
		numbers = arrays.map(counts, in_thousandths)
		testing.equal(arrays.sort(numbers), arrays.map(arrays.sort(counts), in_thousandths))
	})
	unsorted = arrays.of("1e-9", "-1e9", "10", "2", "-0.12", "-0.123", "0", "0.12", "0.123")
	sorted = arrays.of("-1e9", "-0.123", "-0.12", "0", "1e-9", "0.12", "0.123", "2", "10")
	testing.equal(arrays.sort(arrays.map(unsorted, decimals.of)), arrays.map(sorted, decimals.of))
	testing.check(
		compare(decimals.of("-100"), decimals.of("-99.9999")) < 0,
		"-100 does not order before -99.9999.",
	)
}

a_text_is_read_back = () {
	testing.property(schemas.string |> schemas.pattern("^-?[0-9]{1,30}(\\.[0-9]{1,30})?$"), (text) {
		number = decimals.of(text)
		testing.equal(decimals.of(decimals.to_text(number)), number)
		testing.equal(decimals.add(number, decimals.negate(number)), decimals.of("0"))
	})
}

numbers_are_shown_as_their_source = () {
	numbers = arrays.of(decimals.of("-0.50"), decimals.of("1e3"))
	testing.equal(show(numbers), "arrays.of(decimals.of(\"-0.5\"), decimals.of(\"1000\"))")
}

a_schema_keeps_every_digit = () {
	price = @schemas.of((name = schemas.string, amount = decimals.schema))
	text = "{\"amount\":\"12345678901234567890.000000001\",\"name\":\"gold\"}"
	read = schemas.parse(price, text)
	testing.equal(read.amount, decimals.of("12345678901234567890.000000001"))
	testing.equal(schemas.stringify(price, read), text)
	// A number of JSON is not a decimal, because it can lose digits.
	testing.equal(
		schemas.validate(price, json.parse("{\"name\": \"a\", \"amount\": 1.5}")),
		#Error(arrays.of(schemas.#Issue(path = "$.amount", message = "Expected a string, but found a number."))),
	)
}
