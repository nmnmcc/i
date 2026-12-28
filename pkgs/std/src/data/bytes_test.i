// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/collections/maps,
	(compare, hash, not) = std/core,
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
	testing.equal(testing.panics(() { bytes.from_array(arrays.of(256)) }), "bytes.from_array: 256 is not a byte.")
	testing.equal(testing.panics(() { bytes.from_array(arrays.of(-1)) }), "bytes.from_array: -1 is not a byte.")
}

bytes_are_read_by_index = () {
	testing.equal(bytes.length(word), 12)
	testing.equal(bytes.at(word, 0), 104)
	testing.equal((bytes.get(word, 11), bytes.get(word, 12), bytes.get(word, -1)), (#Some(111), #None(), #None()))
	testing.check(bytes.is_empty(bytes.empty()), "The sequence without bytes is not empty.")
	testing.check(not(bytes.is_empty(word)), "The bytes of a word are empty.")
	testing.equal(testing.panics(() { bytes.at(word, 12) }), "bytes.at: the index 12 is out of range.")
}

// What is outside the sequence is left out, on both sides.
parts_are_taken = () {
	testing.equal(encoding.from_utf8_lossy(bytes.slice(word, 7, 100)), "hello")
	testing.equal(encoding.from_utf8_lossy(bytes.slice(word, -2, 4)), "he")
	testing.equal(encoding.from_utf8_lossy(bytes.slice(word, math.min_int, math.max_int)), "")
	testing.equal(encoding.from_utf8_lossy(bytes.take(word, 2)), "he")
	testing.equal(encoding.from_utf8_lossy(bytes.skip(word, 10)), "lo")
	testing.equal(bytes.take(word, -1), bytes.empty())
	testing.equal(bytes.skip(word, -1), word)
	testing.equal(bytes.take(word, 99), word)
	testing.equal(bytes.skip(word, 99), bytes.empty())
	testing.equal(bytes.concat(arrays.of(bytes.take(word, 5), bytes.skip(word, 5))), word)
	testing.equal(bytes.concat(arrays.of()), bytes.empty())
}

bytes_are_found = () {
	lo = encoding.to_utf8("lo")
	testing.equal(bytes.index_of(word, lo, 0), #Some(3))
	testing.equal(bytes.index_of(word, lo, 4), #Some(10))
	testing.equal(bytes.index_of(word, lo, 11), #None())
	testing.check(bytes.starts_with(word, encoding.to_utf8("hell")), "The word does not start with 'hell'.")
	testing.check(not(bytes.starts_with(word, encoding.to_utf8("ello"))), "The word starts with 'ello'.")
}

bytes_are_equal_by_what_they_hold = () {
	testing.equal(bytes.take(word, 5), bytes.slice(word, 7, 5))
	testing.equal(hash(bytes.take(word, 5)), hash(bytes.slice(word, 7, 5)))
	testing.not_equal(bytes.take(word, 5), bytes.take(word, 4))
}

bytes_have_an_order = () {
	testing.equal(compare(bytes.take(word, 4), bytes.take(word, 5)), -1)
	testing.equal(compare(encoding.to_utf8("b"), word), -1)
	ages = maps.from_array(arrays.of((encoding.to_utf8("b"), 2), (encoding.to_utf8("a"), 1)))
	testing.equal(maps.values(ages), arrays.of(1, 2))
}

bytes_are_like_an_array = () {
	testing.property(@schemas.of((schemas.bytes, schemas.bytes)), ((first, second)) {
		testing.equal(bytes.from_array(bytes.to_array(first)), first)
		both = bytes.concat(arrays.of(first, second))
		testing.equal(bytes.to_array(both), arrays.append(bytes.to_array(first), bytes.to_array(second)))
		testing.equal(compare(first, second), compare(bytes.to_array(first), bytes.to_array(second)))
		index = bytes.length(first)
		testing.equal((bytes.take(both, index), bytes.skip(both, index)), (first, second))
	})
}
