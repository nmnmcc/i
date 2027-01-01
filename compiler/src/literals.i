// SPDX-License-Identifier: GPL-3.0-or-later

// Literal spelling is kept until the parser knows whether a minus sign belongs to a number.
// Strings are sequences of UTF-16 code units [3.3].

(
	(#Place) = compiler/core,
	(#Fault, fail) = compiler/faults,
)

(
	code,
	digit,
	point,
	end_of_string,
	unescape,
)

// code reads a code unit or returns -1 at the end of the input.
code = (text : String, index : Int) -> Int {
	@if(index < strings.length(text), strings.code_at(text, index), -1)
}

// digit recognizes an ASCII decimal digit.
digit = (c : Int) -> Bool { c >= 48 && c <= 57 }

hex = (c : Int) -> Int {
	c
	|> (_ ? digit(c)) { c - 48 }
	 & (_ ? c >= 65 && c <= 70) { c - 55 }
	 & (_ ? c >= 97 && c <= 102) { c - 87 }
	 & (_) { -1 }
}

unicode = (text : String, start : Int, at : #Place) <- (_ : #Fail[#Fault]) -> (Int, Int) {
	// Each digit adds at most four bits to a value with at most six digits.
	read = (index : Int, value : Int) -> (Int, Int) {
		c = code(text, index)
		d = hex(c)
		c
		|> (125 ? index > start && value <= 1114111) { (index + 1, value) }
		 & (_ ? d < 0) { fail("3.3", at, "Invalid Unicode escape.") }
		 & (_ ? index - start == 6) { fail("3.3", at, "A Unicode escape has at most six digits.") }
		 & (_) { read(index + 1, value * 16 + d) }
	}
	read(start, 0)
}

// Return the index after the escape and its code point.
escape = (text : String, index : Int, at : #Place) <- (_ : #Fail[#Fault]) -> (Int, Int) {
	code(text, index + 1)
	|> (116) { (index + 2, 9) }
	 & (110) { (index + 2, 10) }
	 & (114) { (index + 2, 13) }
	 & (92) { (index + 2, 92) }
	 & (34) { (index + 2, 34) }
	 & (117) {
		@if(code(text, index + 2) == 123, unicode(text, index + 3, at), fail("3.3", at, "Expected '{' after '\\u'."))
	 }
	 & (_) { fail("3.3", at, "Unknown escape sequence.") }
}

closing_quote = (text : String, index : Int, at : #Place) <- (_ : #Fail[#Fault]) -> Int {
	c = code(text, index)
	next = @if(c == 92, index + 1, index)
	code(text, next)
	|> (_ : -1 | 10 | 13) { fail("3.3", at, "Unterminated string.") }
	 & (_ ? c == 34) { index }
	 & (_) { closing_quote(text, next + 1, at) }
}

validate = (text : String, index : Int, end : Int, at : #Place) <- (_ : #Fail[#Fault]) -> () {
	c = code(text, index)
	c
	|> (_ ? index >= end) { () }
	 & (92) { validate(text, escape(text, index, at).0, end, at) }
	 & (_ ? c < 32 && c != 9) { fail("3.3", at, "Escape this control character.") }
	 & (_) { validate(text, index + 1, end, at) }
}

// point reads one character of a quoted literal, returning the index after
// its spelling and its code point. Both units of a supplementary character
// refer to the same source position.
point = (text : String, index : Int, at : #Place) <- (_ : #Fail[#Fault]) -> (Int, Int) {
	c = code(text, index)
	c
	|> (92) { escape(text, index, at) }
	 & (_ ? c >= 55296 && c < 56320 && code(text, index + 1) >= 56320 && code(text, index + 1) < 57344) {
		(index + 2, 65536 + { c - 55296 } * 1024 + code(text, index + 1) - 56320)
	 }
	 & (_) { (index + 1, c) }
}

// end_of_string checks a quoted literal and returns the first index after it.
end_of_string = (text : String, start : Int, at : #Place) <- (_ : #Fail[#Fault]) -> Int {
	end = closing_quote(text, start + 1, at)
	validate(text, start + 1, end, at)
	end + 1
}

// unescape decodes a quoted string. A supplementary code point occupies two units.
unescape = (text : String, at : #Place) <- (_ : #Fail[#Fault]) -> String {
	units = coroutines.collect((emit : (Int) -> ()) {
		read = (index : Int) -> () {
			@if(index >= strings.length(text) - 1, (), {
				(next, value) = point(text, index, at)
				@if(value < 65536, emit(value), {
					emit(55296 + { value - 65536 } / 1024)
					emit(56320 + value % 1024)
				})
				read(next)
			})
		}
		read(1)
	})
	strings.from_codes(units)
}
