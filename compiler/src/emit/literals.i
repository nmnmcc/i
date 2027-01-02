// SPDX-License-Identifier: GPL-3.0-or-later

// Write one static object for each distinct value. The C compiler reads
// hexadecimal floats, preserving the binary64 value chosen by i [3.2].

(
	(Code, Place) = compiler/emit/code,
	(#Frame, #Generator, temp) = compiler/emit/storage,
	(#Fault) = compiler/faults,
	(unescape) = compiler/literals,
	(#Modules) = compiler/modules,
	(#Node) = compiler/syntax,
	(#Table) = compiler/tables,
	(bit_and, float_bits, shift_right) = std/primitives/values,
)

(
	hexadecimal,
	literal,
	label,
	location,
	checked,
)

digit = (n : Int) -> String { strings.at("0123456789abcdef", n) }

fraction = (bits : Int, shift : Int) -> String {
	@if(bits == 0, "", {
		d = shift_right(bits, shift)
		digit(d) <> fraction(bits - values.shift_left(d, shift), shift - 4)
	})
}

// hexadecimal normalizes subnormal numbers too, so the spelling is
// independent of the host C library. Keep the sign of a negative zero.
hexadecimal = (number : Float) -> String {
	bits = float_bits(number)
	sign = @if(bits < 0, "-", "")
	exponent = bit_and(shift_right(bits, 52), 2047)
	mantissa = bit_and(bits, 4503599627370495)
	normalize = (m : Int, e : Int) -> (Int, Int) {
		@if(m >= 4503599627370496, (m - 4503599627370496, e), normalize(m * 2, e - 1))
	}
	@if(mantissa == 0 && exponent == 0, sign <> "0x0p+0", {
		(m, e) = @if(exponent == 0, normalize(mantissa, -1022), (mantissa, exponent - 1023))
		places = @if(m == 0, "", "." <> fraction(m, 48))
		sign <> "0x1" <> places <> "p" <> @if(e >= 0, "+", "") <> show(e)
	})
}

intern = [N](index : #Table[String, Int], key : String, declare : (Int) <- (..N) -> ()) -> Int {
	index.find(key)
	|> (#Some(i)) { i }
	 & (#None()) {
		i = maps.size(index.read())
		index.put(key, i)
		declare(i)
		i
	 }
}

string = (quoted : String, value : () <- (#Fail[#Fault]) -> String) <- (g : #Generator, _ : #Fail[#Fault]) -> String {
	index = intern(g.strings, quoted, (i) {
		units = strings.codes(value())
		items = strings.concat(arrays.map(units, (unit) { show(unit) <> "," }))
		head = "static const String str" <> show(i) <> "={{-1,I_STRING,0,0}," <> show(arrays.length(units))
		g.declarations.add(head <> ",{" <> items <> "0}};\n")
	})
	"((I)&str" <> show(index) <> ")"
}

// label returns a static string for an identifier or source path.
label = (name : String) <- (_ : #Generator, _ : #Fail[#Fault]) -> String {
	string(show(name), () { name })
}

// literal selects a tagged integer or the address of an immutable object.
literal = (x : #Node) <- (g : #Generator, _ : #Fail[#Fault]) -> String {
	x.token.kind
	|> ("string") { string(x.name, () { unescape(x.name, x.token.at) }) }
	 & ("float") {
		bits = hexadecimal(options.or_panic(strings.parse_float(x.name)))
		index = intern(g.floats, bits, (i) {
			g.declarations.add("static const Float float" <> show(i) <> "={{-1,I_FLOAT,0,0}," <> bits <> "};\n")
		})
		"((I)&float" <> show(index) <> ")"
	 }
	 & (_) {
		n = options.or_panic(strings.parse_int(x.name))
		code = "INT64_C(" <> x.name <> ")"
		@if(n >= -4611686018427387904 && n < 4611686018427387904, "I_SMALL(" <> code <> ")", {
			index = intern(g.integers, x.name, (i) {
				bits = @if(n == -9223372036854775808, "INT64_MIN", code)
				g.declarations.add("static const Integer integer" <> show(i) <> "={{-1,I_INTEGER,0,0}," <> bits <> "};\n")
			})
			"((I)&integer" <> show(index) <> ")"
		})
	 }
}

relative = (path : String) -> String {
	@if(strings.starts_with(path, "./"), relative(strings.skip(path, 2)), path)
}

// location returns a source position for the failure path. A library wrapper
// passes its caller's position through. Evaluators do not need panic traces.
location = (x : #Node) <- (g : #Generator, _ : #Modules, _ : #Fail[#Fault]) -> String {
	at = x.token.at
	@if(at.file < 0 || at.line <= 0 || g.evaluation, "", {
		path = modules.module(at.file).file
		@if(strings.starts_with(path, "<") || strings.starts_with(path, modules.layout().library <> "/"), "", {
			label(relative(path) <> "(" <> show(at.line) <> "," <> show(at.column) <> ")")
		})
	})
}

// checked records the call site only if evaluating the expression fails.
checked = (f : #Frame, x : #Node, code : Code) <- (_ : #Generator, _ : #Modules, _ : #Fail[#Fault]) -> Place {
	temp(f, code, location(x))
}
