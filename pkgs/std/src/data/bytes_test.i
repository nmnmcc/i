// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	(compare, hash) = std/core,
	std/data/bytes,
	std/data/encoding,
	std/data/math,
	std/data/schemas,
	(#None, #Some) = std/options,
	std/testing,
)

(
	integers_become_bytes,
	bytes_are_read_by_index,
	parts_are_taken,
	bytes_are_found,
	bytes_are_equal_by_what_they_hold,
	bytes_have_an_order,
	bytes_are_like_an_array,
)

word = encoding.to_utf8("hello, hello")

integers_become_bytes = () {
	testing.equal(bytes.to_array(bytes.from_array(arrays.of(0, 255))), arrays.of(0, 255))
	testing.equal(testing.panics(() { bytes.from_array(arrays.of(256)) }), "bytes: 256 is not a byte.")
	testing.equal(testing.panics(() { bytes.from_array(arrays.of(-1)) }), "bytes: -1 is not a byte.")
}

bytes_are_read_by_index = () {
	testing.equal((bytes.length(word), bytes.at(word, 0)), (12, 104))
	testing.equal((bytes.get(word, 11), bytes.get(word, 12), bytes.get(word, -1)), (#Some(111), #None(), #None()))
	testing.equal((bytes.is_empty(bytes.empty()), bytes.is_empty(word)), (#True(), #False()))
	testing.equal(testing.panics(() { bytes.at(word, 12) }), "Index 12 is out of range.")
}

// What is outside the sequence is left out, on both sides.
parts_are_taken = () {
	text = (part : bytes.Bytes) { encoding.from_utf8_lossy(part) }
	testing.equal(text(bytes.slice(word, 7, 100)), "hello")
	testing.equal(text(bytes.slice(word, -2, 4)), "he")
	testing.equal(text(bytes.slice(word, math.min_int, math.max_int)), "")
	testing.equal((text(bytes.take(word, 2)), text(bytes.skip(word, 10))), ("he", "lo"))
	testing.equal((bytes.take(word, -1), bytes.skip(word, -1)), (bytes.empty(), word))
	testing.equal((bytes.take(word, 99), bytes.skip(word, 99)), (word, bytes.empty()))
	testing.equal(bytes.concat(arrays.of(bytes.take(word, 5), bytes.skip(word, 5))), word)
	testing.equal(bytes.concat(arrays.of()), bytes.empty())
}

bytes_are_found = () {
	lo = encoding.to_utf8("lo")
	testing.equal((bytes.index_of(word, lo, 0), bytes.index_of(word, lo, 4), bytes.index_of(word, lo, 11)), (#Some(3), #Some(10), #None()))
	testing.equal(bytes.starts_with(word, encoding.to_utf8("hell")), #True())
	testing.equal(bytes.starts_with(word, encoding.to_utf8("ello")), #False())
}

bytes_are_equal_by_what_they_hold = () {
	testing.equal(bytes.take(word, 5), bytes.slice(word, 7, 5))
	testing.equal(hash(bytes.take(word, 5)), hash(bytes.slice(word, 7, 5)))
	testing.not_equal(bytes.take(word, 5), bytes.take(word, 4))
}

bytes_have_an_order = () {
	testing.equal((compare(bytes.take(word, 4), bytes.take(word, 5)), compare(encoding.to_utf8("b"), word)), (-1, -1))
	ages = maps.from_array(arrays.of((encoding.to_utf8("b"), 2), (encoding.to_utf8("a"), 1)))
	testing.equal(maps.values(ages), arrays.of(1, 2))
}

bytes_are_like_an_array = () {
	testing.property(@schemas.of((schemas.bytes, schemas.bytes)), ((first, second)) {
		testing.equal(bytes.from_array(bytes.to_array(first)), first)
		both = bytes.concat(arrays.of(first, second))
		testing.equal(bytes.to_array(both), arrays.append(bytes.to_array(first), bytes.to_array(second)))
		testing.equal(compare(first, second), compare(bytes.to_array(first), bytes.to_array(second)))
		at = bytes.length(first)
		testing.equal((bytes.take(both, at), bytes.skip(both, at)), (first, second))
	})
}
