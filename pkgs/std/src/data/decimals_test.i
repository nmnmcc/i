// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(compare, show) = std/core,
	std/data/decimals,
	std/data/json,
	std/data/schemas,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	std/testing,
)

(
	numbers_are_read,
	equal_numbers_are_equal,
	arithmetic_is_exact,
	rounding_follows_its_mode,
	numbers_order_as_numbers,
	a_text_is_read_back,
	numbers_are_shown_as_their_source,
	a_schema_keeps_every_digit,
)

of = decimals.of

numbers_are_read = () {
	texts = arrays.of("12.50", "-3", "1.5e3", "+.5", "7.", "0.000", "-0", "123456789012345678901234567890.1")
	testing.equal(
		arrays.map(texts, (text) { decimals.parse(text) |> (#Some(found)) { decimals.to_text(found) } & (#None()) { "no" } }),
		arrays.of("12.5", "-3", "1500", "0.5", "7", "0", "0", "123456789012345678901234567890.1"),
	)
	testing.each(arrays.of("", "-", ".", "1.2.3", "1,5", " 1", "1 ", "e5", "1e", "1e+", "0x10", "NaN", "1e999999"), (text) {
		testing.equal(decimals.parse(text), #None())
	})
	testing.equal(testing.panics(() { of("ten") }), "decimals.of: \"ten\" is not a decimal number.")
	testing.equal((decimals.to_int(of("15e1")), decimals.to_int(of("1.5")), decimals.to_int(of("1e19"))), (#Some(150), #None(), #None()))
	testing.equal((decimals.from_int(-7), decimals.to_float(of("0.1"))), (of("-7"), 0.1))
}

equal_numbers_are_equal = () {
	testing.equal((of("1.50"), of("15e-1"), of("001.5")), (of("1.5"), of("1.5"), of("1.5")))
	testing.equal(of("-0.0"), of("0"))
}

arithmetic_is_exact = () {
	testing.equal(decimals.add(of("0.1"), of("0.2")), of("0.3"))
	testing.equal(decimals.subtract(of("1"), of("0.0000000000000000000001")), of("0.9999999999999999999999"))
	testing.equal(decimals.multiply(of("-1.1"), of("1.1")), of("-1.21"))
	testing.equal(decimals.divide(of("1"), of("3"), 5), of("0.33333"))
	testing.equal(decimals.divide(of("-22"), of("7"), 2), of("-3.14"))
	testing.equal(decimals.divide(of("1e20"), of("0.001"), 0), of("1e23"))
	testing.equal(testing.panics(() { decimals.divide(of("1"), of("0"), 2) }), "decimals.divide: division by zero.")
	testing.equal(decimals.sum(arrays.of(of("19.99"), of("0.01"), of("-5"))), of("15"))
	testing.equal(decimals.sum(arrays.of()), of("0"))
	testing.equal((decimals.negate(of("-2.5")), decimals.abs(of("-2.5")), decimals.abs(of("2.5"))), (of("2.5"), of("2.5"), of("2.5")))
	testing.equal((decimals.sign(of("-2")), decimals.sign(of("0")), decimals.sign(of("0.01"))), (-1, 0, 1))
}

rounding_follows_its_mode = () {
	values = arrays.of(of("2.5"), of("-2.5"), of("2.51"), of("-2.51"), of("3.5"), of("-0.4"))
	rounded = (rounding : decimals.Rounding) { arrays.map(values, (value) { decimals.to_text(decimals.round(value, 0, rounding)) }) }
	testing.equal(rounded(decimals.#HalfUp()), arrays.of("3", "-3", "3", "-3", "4", "0"))
	testing.equal(rounded(decimals.#HalfEven()), arrays.of("2", "-2", "3", "-3", "4", "0"))
	testing.equal(rounded(decimals.#Down()), arrays.of("2", "-2", "2", "-2", "3", "0"))
	testing.equal(rounded(decimals.#Floor()), arrays.of("2", "-3", "2", "-3", "3", "-1"))
	testing.equal(rounded(decimals.#Ceiling()), arrays.of("3", "-2", "3", "-2", "4", "0"))
	testing.equal(decimals.round(of("1234.5"), -2), of("1200"))
	testing.equal(
		(decimals.format(of("12.5"), 2), decimals.format(of("-3"), 2), decimals.format(of("0.005"), 2), decimals.format(of("9.995"), 2)),
		("12.50", "-3.00", "0.01", "10.00"),
	)
	testing.equal(decimals.format(of("1234.5"), 0, decimals.#HalfEven()), "1234")
}

// A number as a whole number of thousandths, which 'Int' compares.
thousandths = schemas.int |> schemas.minimum(-10000000) |> schemas.maximum(10000000)

numbers_order_as_numbers = () {
	testing.property(schemas.array(thousandths), (counts) {
		numbers = arrays.map(counts, (count) { decimals.divide(decimals.from_int(count), decimals.from_int(1000), 3) })
		testing.equal(arrays.sort(numbers), arrays.map(arrays.sort(counts), (count) {
			decimals.divide(decimals.from_int(count), decimals.from_int(1000), 3)
		}))
	})
	testing.equal(
		arrays.sort(arrays.of(of("1e-9"), of("-1e9"), of("10"), of("2"), of("-0.12"), of("-0.123"), of("0"), of("0.12"), of("0.123"))),
		arrays.of(of("-1e9"), of("-0.123"), of("-0.12"), of("0"), of("1e-9"), of("0.12"), of("0.123"), of("2"), of("10")),
	)
	testing.check(compare(of("-100"), of("-99.9999")) < 0, "-100 is below -99.9999.")
}

a_text_is_read_back = () {
	testing.property(schemas.string |> schemas.pattern("^-?[0-9]{1,30}(\\.[0-9]{1,30})?$"), (text) {
		number = of(text)
		testing.equal(of(decimals.to_text(number)), number)
		testing.equal(decimals.add(number, decimals.negate(number)), of("0"))
	})
}

numbers_are_shown_as_their_source = () {
	testing.equal(show(arrays.of(of("-0.50"), of("1e3"))), "arrays.of(decimals.of(\"-0.5\"), decimals.of(\"1000\"))")
}

a_schema_keeps_every_digit = () {
	price = @schemas.of((name = schemas.string, amount = decimals.schema))
	text = "{\"amount\":\"12345678901234567890.000000001\",\"name\":\"gold\"}"
	read = schemas.parse(price, text)
	testing.equal(read.amount, of("12345678901234567890.000000001"))
	testing.equal(schemas.stringify(price, read), text)
	// A number of JSON is not a decimal, because it can lose digits.
	paths = schemas.validate(price, json.parse("{\"name\": \"a\", \"amount\": 1.5}"))
		|> (#Error(issues)) { arrays.map(issues, (issue) { issue.path }) }
		 & (#Ok(_)) { arrays.of() }
	testing.equal(paths, arrays.of("$.amount"))
}
