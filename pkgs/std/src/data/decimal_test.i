// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(compare, show) = std/core,
	std/data/decimal,
	std/data/json,
	std/data/schema,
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

of = decimal.of

numbers_are_read = () {
	texts = arrays.of("12.50", "-3", "1.5e3", "+.5", "7.", "0.000", "-0", "123456789012345678901234567890.1")
	testing.equal(
		arrays.map(texts, (text) { decimal.parse(text) |> (#Some(found)) { decimal.text(found) } & (#None()) { "no" } }),
		arrays.of("12.5", "-3", "1500", "0.5", "7", "0", "0", "123456789012345678901234567890.1"),
	)
	testing.each(arrays.of("", "-", ".", "1.2.3", "1,5", " 1", "1 ", "e5", "1e", "1e+", "0x10", "NaN", "1e999999"), (text) {
		testing.equal(decimal.parse(text), #None())
	})
	testing.equal(testing.panics(() { of("ten") }), "decimal.of: \"ten\" is not a decimal number.")
	testing.equal((decimal.to_int(of("15e1")), decimal.to_int(of("1.5")), decimal.to_int(of("1e19"))), (#Some(150), #None(), #None()))
	testing.equal((decimal.of_int(-7), decimal.to_float(of("0.1"))), (of("-7"), 0.1))
}

equal_numbers_are_equal = () {
	testing.equal((of("1.50"), of("15e-1"), of("001.5")), (of("1.5"), of("1.5"), of("1.5")))
	testing.equal(of("-0.0"), of("0"))
}

arithmetic_is_exact = () {
	testing.equal(decimal.add(of("0.1"), of("0.2")), of("0.3"))
	testing.equal(decimal.subtract(of("1"), of("0.0000000000000000000001")), of("0.9999999999999999999999"))
	testing.equal(decimal.multiply(of("-1.1"), of("1.1")), of("-1.21"))
	testing.equal(decimal.divide(of("1"), of("3"), 5), of("0.33333"))
	testing.equal(decimal.divide(of("-22"), of("7"), 2), of("-3.14"))
	testing.equal(decimal.divide(of("1e20"), of("0.001"), 0), of("1e23"))
	testing.equal(testing.panics(() { decimal.divide(of("1"), of("0"), 2) }), "decimal.divide: division by zero.")
	testing.equal(decimal.sum(arrays.of(of("19.99"), of("0.01"), of("-5"))), of("15"))
	testing.equal(decimal.sum(arrays.of()), of("0"))
	testing.equal((decimal.negate(of("-2.5")), decimal.abs(of("-2.5")), decimal.abs(of("2.5"))), (of("2.5"), of("2.5"), of("2.5")))
	testing.equal((decimal.sign(of("-2")), decimal.sign(of("0")), decimal.sign(of("0.01"))), (-1, 0, 1))
}

rounding_follows_its_mode = () {
	values = arrays.of(of("2.5"), of("-2.5"), of("2.51"), of("-2.51"), of("3.5"), of("-0.4"))
	rounded = (rounding : decimal.Rounding) { arrays.map(values, (value) { decimal.text(decimal.round(value, 0, rounding)) }) }
	testing.equal(rounded(decimal.#HalfUp()), arrays.of("3", "-3", "3", "-3", "4", "0"))
	testing.equal(rounded(decimal.#HalfEven()), arrays.of("2", "-2", "3", "-3", "4", "0"))
	testing.equal(rounded(decimal.#Down()), arrays.of("2", "-2", "2", "-2", "3", "0"))
	testing.equal(rounded(decimal.#Floor()), arrays.of("2", "-3", "2", "-3", "3", "-1"))
	testing.equal(rounded(decimal.#Ceiling()), arrays.of("3", "-2", "3", "-2", "4", "0"))
	testing.equal(decimal.round(of("1234.5"), -2), of("1200"))
	testing.equal(
		(decimal.format(of("12.5"), 2), decimal.format(of("-3"), 2), decimal.format(of("0.005"), 2), decimal.format(of("9.995"), 2)),
		("12.50", "-3.00", "0.01", "10.00"),
	)
	testing.equal(decimal.format(of("1234.5"), 0, decimal.#HalfEven()), "1234")
}

// A number as a whole number of thousandths, which 'Int' compares.
thousandths = schema.int |> schema.minimum(-10000000) |> schema.maximum(10000000)

numbers_order_as_numbers = () {
	testing.property(schema.array(thousandths), (given) {
		numbers = arrays.map(given, (count) { decimal.divide(decimal.of_int(count), decimal.of_int(1000), 3) })
		testing.equal(arrays.sort(numbers), arrays.map(arrays.sort(given), (count) {
			decimal.divide(decimal.of_int(count), decimal.of_int(1000), 3)
		}))
	})
	testing.equal(
		arrays.sort(arrays.of(of("1e-9"), of("-1e9"), of("10"), of("2"), of("-0.12"), of("-0.123"), of("0"), of("0.12"), of("0.123"))),
		arrays.of(of("-1e9"), of("-0.123"), of("-0.12"), of("0"), of("1e-9"), of("0.12"), of("0.123"), of("2"), of("10")),
	)
	testing.check(compare(of("-100"), of("-99.9999")) < 0, "-100 is below -99.9999.")
}

a_text_is_read_back = () {
	testing.property(schema.string |> schema.pattern("^-?[0-9]{1,30}(\\.[0-9]{1,30})?$"), (text) {
		number = of(text)
		testing.equal(of(decimal.text(number)), number)
		testing.equal(decimal.add(number, decimal.negate(number)), of("0"))
	})
}

numbers_are_shown_as_their_source = () {
	testing.equal(show(arrays.of(of("-0.50"), of("1e3"))), "arrays.of(decimal.of(\"-0.5\"), decimal.of(\"1000\"))")
}

a_schema_keeps_every_digit = () {
	price = @schema.of((name = schema.string, amount = decimal.schema))
	text = "{\"amount\":\"12345678901234567890.000000001\",\"name\":\"gold\"}"
	read = schema.parse(price, text)
	testing.equal(read.amount, of("12345678901234567890.000000001"))
	testing.equal(schema.stringify(price, read), text)
	// A number of JSON is not a decimal, because it can lose digits.
	paths = schema.validate(price, json.parse("{\"name\": \"a\", \"amount\": 1.5}"))
		|> (#Error(issues)) { arrays.map(issues, (issue) { issue.path }) }
		 & (#Ok(_)) { arrays.of() }
	testing.equal(paths, arrays.of("$.amount"))
}
