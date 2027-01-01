// SPDX-License-Identifier: GPL-3.0-or-later

// Preserve the boundaries between inputs, including empty strings,
// embedded zeros and inputs supplied separately from the evaluator.

(
	compiler/driver/cache,
	compiler/driver/storage,
)

(
	boundaries,
	separate_keys,
)

boundaries = () {
	hash = (..parts : String) { storage.digest(arrays.of(..parts)) }
	testing.equal(hash("abc", "def") == hash("ab", "cdef"), #False())
	testing.equal(hash("abc") == hash("abc", ""), #False())
	testing.equal(hash("a\u{0}b") == hash("a"), #False())
	testing.equal(hash("你", "好"), hash("你", "好"))
}

separate_keys = () {
	first = "/cache/programs/A"
	next = "/cache/programs/B"
	testing.equal(cache.expansion("", "input"), "")
	testing.equal(cache.expansion(first, "") == cache.expansion(first, "closed"), #False())
	testing.equal(cache.expansion(first, "one") == cache.expansion(first, "two"), #False())
	testing.equal(cache.expansion(first, "one") == cache.expansion(next, "one"), #False())
	key = cache.expansion(first, "one")
	testing.equal(paths.directory(key), "/cache/expansions")
	testing.equal(strings.length(paths.name(key)), 32)
}
