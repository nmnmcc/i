// SPDX-License-Identifier: GPL-3.0-or-later

// A builder owns a buffer in C. Only this module knows how to make or modify it.

(
	sqrt,
	max,
	pi,
	to_upper,
	split,
	join,
	longest,
	sort,
	Builder,
	builder,
	append,
	contents,
	disposable,
	dispose,
)

#Buffer = ()

// Builder is a handle to the buffer that holds the text.
Builder = Handle[#Buffer]

// sqrt returns the square root of a number.
sqrt : (Float) -> Float = @extern("sample_root", pure = #True(), plain = #True())
// max returns the greater integer.
max : (Int, Int) -> Int = @extern("sample_greater", pure = #True(), plain = #True())
// pi returns the ratio of circumference to diameter.
pi : () -> Float = @extern("sample_pi", pure = #True(), plain = #True())

// builder returns an empty buffer.
builder : () -> Builder = @extern("sample_buffer")
// append adds text and returns the same buffer.
append : (Builder, String) -> Builder = @extern("sample_append")
// contents returns a snapshot of the buffer.
contents : (Builder) -> String = @extern("sample_contents")

// to_upper returns 'text' in capitals.
to_upper = (text : String) -> String { strings.to_upper(text) }

// split returns the parts between occurrences of the separator.
split = (text : String, separator : String) -> Array[String] { strings.split(text, separator) }

// join returns the items with 'separator' between them.
join = (items : Array[String], separator : String) -> String { strings.join(items, separator) }

// longest returns the first of the longest items, if there is one.
longest = (items : Array[String]) -> Option[String] { arrays.max_by(items, strings.length) }

// sort returns the items in order of their code units.
sort = (items : Array[String]) -> Array[String] { arrays.sort(items) }

// disposable binds the cleanup to the console of its caller.
disposable = (cleanup : () <- (#Console) -> ()) <- (output : #Console) -> () -> () {
	() { cleanup() <- (output) }
}

// dispose calls the cleanup.
dispose = (cleanup : () -> ()) -> () { cleanup() }
