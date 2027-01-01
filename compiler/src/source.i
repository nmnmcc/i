// SPDX-License-Identifier: GPL-3.0-or-later

// Read source as bytes. A text file service may replace malformed UTF-8, which would let
// the compiler accept a different program from the one on disk [3.1].

(
	(#Place) = compiler/core,
	(#Fault, fail) = compiler/faults,
)

(
	decode,
)

// decode checks a source file before its text goes to the scanner.
decode = (file : Int, data : Bytes) <- (_ : #Fail[#Fault]) -> String {
	start = #Place(file = file, line = 1, column = 1)
	@if(options.is_some(bytes.index_of(data, encoding.to_utf8("\u{0}"), 0)), fail("3.1", start, "Unexpected zero byte."), ())
	encoding.from_utf8(data)
	|> (#Some(text)) { text }
	 & (#None()) {
		encoded = encoding.to_utf8(encoding.from_utf8_lossy(data))
		fail("3.1", invalid(start, data, encoded), "Invalid UTF-8.")
	 }
}

// Only a rejected file takes this path. A truncated character can share its first bytes with
// the replacement character. Stop at the start of that character and count UTF-16 columns.
invalid = (start : #Place, data : Bytes, encoded : Bytes) -> #Place {
	difference = (i : Int) -> Int {
		@if(i < bytes.length(data) && i < bytes.length(encoded) && bytes.at(data, i) == bytes.at(encoded, i), difference(i + 1), i)
	}
	lead = (i : Int) -> Int {
		@if(i > 0 && i < bytes.length(encoded) && bytes.at(encoded, i) / 64 == 2, lead(i - 1), i)
	}
	prefix = encoding.from_utf8_lossy(bytes.take(data, lead(difference(0))))
	lines = strings.split(@if(strings.starts_with(prefix, "\u{feff}"), strings.skip(prefix, 1), prefix), "\n")
	last = options.or_panic(arrays.last(lines))
	#Place(..start, line = arrays.length(lines), column = strings.length(last) + 1)
}
