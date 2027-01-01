// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Digests, which tell whether data is what it was. They take bytes, or the bytes of a text as UTF-8:
//
//     hashes.sha256("Emma") |> encoding.to_hex
//
// 'hmac_sha256' also takes a key, so that only who knows it can make the digest, as the sender of a webhook does.
// Compare such a digest with 'is_same', which takes as long for a wrong one as for the right one, so that nobody can
// guess it byte by byte.
//
// A password needs a hash that is slow to make, so that guessing passwords from a stolen hash is too. 'hash_password'
// makes one with a salt of its own, and 'verify_password' checks a password against it:
//
//     stored = hashes.hash_password("correct horse")  // $pbkdf2-sha256$i=600000$...
//     hashes.verify_password("correct horse", stored) // #True()

(
	std/collections/arrays,
	(if, show, to_float, to_int) = std/core,
	std/data/bytes,
	std/data/encoding,
	std/data/math,
	std/data/strings,
	(#Some, Option) = std/options,
	std/primitives/values,
	(#Random) = std/system/random,
)

(
	is_same,
	sha256,
	hmac_sha256,
	hash_password,
	verify_password,
)

// ---- SHA-256 [FIPS 180-4] ----

// The state between two blocks is eight words of 32 bits, and a block is 16 words, each of them an 'Int'.
Words = Array[Int]

word_mask = 4294967295

// The first 32 bits of the fractional parts of the roots of the first primes, which are the constants of the standard.
fractions_of_roots = (count : Int, exponent : Float) -> Words {
	is_prime = (n : Int) -> Bool { arrays.all(arrays.range(2, n), (divisor) { n % divisor != 0 }) }
	primes = arrays.take(arrays.filter(arrays.range(2, 312), is_prime), count)
	arrays.map(primes, (prime) {
		root = math.pow(to_float(prime), exponent)
		to_int({ root - math.floor(root) } * 4294967296.0)
	})
}

initial_state = fractions_of_roots(8, 0.5)

round_constants = fractions_of_roots(64, 1.0 / 3.0)

// The word turned to the right by 'places' in its lowest 32 bits. What is above them has no meaning.
turned = (word : Int, places : Int) -> Int {
	values.bit_or(values.shift_right(word, places), values.shift_left(word, 32 - places))
}

// The state after one more block.
compress = (state : Words, block : Words) -> Words {
	words = schedule(block, 16)
	first = (index : Int) -> Int { values.array_at(state, index) }
	(a, e) = rounds(words, 0, arrays.of(first(3), first(2), first(1), first(0)), arrays.of(first(7), first(6), first(5), first(4)))
	arrays.init(8, (index) {
		latest = @if(index < 4, values.array_at(a, 67 - index), values.array_at(e, 71 - index))
		values.bit_and(values.array_at(state, index) + latest, word_mask)
	})
}

// The 16 words of a block, and the 48 that follow from them.
schedule = (words : Words, index : Int) -> Words {
	@if(index == 64, words, {
		before = values.array_at(words, index - 15)
		recent = values.array_at(words, index - 2)
		first = values.bit_xor(values.bit_xor(turned(before, 7), turned(before, 18)), values.shift_right(before, 3))
		second = values.bit_xor(values.bit_xor(turned(recent, 17), turned(recent, 19)), values.shift_right(recent, 10))
		sum = values.array_at(words, index - 16) + values.array_at(words, index - 7)
			+ values.bit_and(first, word_mask) + values.bit_and(second, word_mask)
		schedule(values.array_push(words, values.bit_and(sum, word_mask)), index + 1)
	})
}

// The standard moves eight variables along in each round. Three of four only move, so 'a' and 'e' have all values that
// the variables of these names take: at 'index' is the fourth from the end, which the standard calls 'd' and 'h'.
rounds = (words : Words, index : Int, a : Words, e : Words) -> (Words, Words) {
	@if(index == 64, (a, e), {
		(d, c, b, a_now) = (values.array_at(a, index), values.array_at(a, index + 1), values.array_at(a, index + 2), values.array_at(a, index + 3))
		(h, g, f, e_now) = (values.array_at(e, index), values.array_at(e, index + 1), values.array_at(e, index + 2), values.array_at(e, index + 3))
		chosen = values.bit_xor(g, values.bit_and(e_now, values.bit_xor(f, g)))
		mixed = values.bit_xor(values.bit_xor(turned(e_now, 6), turned(e_now, 11)), turned(e_now, 25))
		first = h + values.bit_and(mixed, word_mask) + chosen + values.array_at(round_constants, index) + values.array_at(words, index)
		majority = values.bit_or(values.bit_and(a_now, values.bit_or(b, c)), values.bit_and(b, c))
		other = values.bit_xor(values.bit_xor(turned(a_now, 2), turned(a_now, 13)), turned(a_now, 22))
		rounds(
			words,
			index + 1,
			values.array_push(a, values.bit_and(first + values.bit_and(other, word_mask) + majority, word_mask)),
			values.array_push(e, values.bit_and(d + first, word_mask)),
		)
	})
}

// The digest of what the state has taken before, which are 'before' bytes in whole blocks, and 'data' after it.
finish = (state : Words, data : bytes.Bytes, before : Int) -> Words {
	length = before + bytes.length(data)
	zeros = { 119 - length % 64 } % 64
	ending = arrays.concat(arrays.of(arrays.of(128), arrays.repeat(0, zeros), big_endian(8 * length, 8)))
	padded = bytes.concat(arrays.of(data, bytes.from_array(ending)))
	arrays.fold(arrays.range(0, bytes.length(padded) / 64), state, (state, block) {
		compress(state, arrays.init(16, (index) { word_at(padded, 64 * block + 4 * index) }))
	})
}

word_at = (data : bytes.Bytes, index : Int) -> Int {
	pair = (index : Int) -> Int { 256 * values.bytes_at(data, index) + values.bytes_at(data, index + 1) }
	65536 * pair(index) + pair(index + 2)
}

// The last 'count' bytes of the number, the highest first.
big_endian = (number : Int, count : Int) -> Array[Int] {
	arrays.init(count, (index) { values.bit_and(values.shift_right(number, 8 * { count - 1 - index }), 255) })
}

to_bytes = (digest : Words) -> bytes.Bytes { bytes.from_array(arrays.flat_map(digest, (word) { big_endian(word, 4) })) }

// sha256 returns the 32 bytes of the SHA-256 digest.
sha256 = (data : bytes.Bytes | String) -> bytes.Bytes { to_bytes(finish(initial_state, bytes_of(data), 0)) }

bytes_of =
	  (data : bytes.Bytes) -> bytes.Bytes { data }
	& (data : String) -> bytes.Bytes { encoding.to_utf8(data) }

// ---- HMAC [RFC 2104] ----

// A key as the states after its block, with which the digest of the data and then the digest of that begin.
Key = (inner = Words, outer = Words)

key_of = (key : bytes.Bytes) -> Key {
	short = @if(bytes.length(key) > 64, sha256(key), key)
	block = bytes.concat(arrays.of(short, bytes.from_array(arrays.repeat(0, 64 - bytes.length(short)))))
	// 'mask' has the same byte four times.
	state = (mask : Int) -> Words {
		compress(initial_state, arrays.init(16, (index) { values.bit_xor(word_at(block, 4 * index), mask) }))
	}
	(inner = state(909522486), outer = state(1549556828))
}

keyed_digest = (key : Key, data : bytes.Bytes) -> Words { finish(key.outer, to_bytes(finish(key.inner, data, 64)), 64) }

// hmac_sha256 returns the 32 bytes of the HMAC-SHA-256 digest of 'data' with 'key'.
hmac_sha256 = (data : bytes.Bytes | String, key : bytes.Bytes | String) -> bytes.Bytes {
	to_bytes(keyed_digest(key_of(bytes_of(key)), bytes_of(data)))
}

// is_same reports whether two digests are the same. It takes as long for a wrong one as for the right one.
is_same = (first : bytes.Bytes, second : bytes.Bytes) -> Bool {
	difference = (index : Int, bits : Int) -> Int {
		@if(
			index == bytes.length(first),
			bits,
			difference(index + 1, values.bit_or(bits, values.bit_xor(values.bytes_at(first, index), values.bytes_at(second, index)))),
		)
	}
	bytes.length(first) == bytes.length(second) && difference(0, 0) == 0
}

// ---- PBKDF2 [RFC 8018] ----

// The first 'size' bytes of what the password and the salt give after so many iterations.

derive_bytes : (bytes.Bytes, bytes.Bytes, Int, Int) -> bytes.Bytes = @extern("i_p_pbkdf2", pure = #True())

derive = (password : String, salt : bytes.Bytes, iterations : Int, size : Int) -> bytes.Bytes {
	derive_bytes(encoding.to_utf8(password), salt, iterations, size)
}

// hash_password returns a hash of a password to keep: PBKDF2 with HMAC-SHA-256 and a new salt of 16 bytes, with as many
// iterations as OWASP asks for, which takes a few tenths of a second. It stops the program if 'iterations' is not
// positive.
hash_password = (password : String, iterations : Int = 600000) <- (_ : #Random) -> String {
	@if(
		iterations < 1 || iterations > max_iterations,
		panic("hashes.hash_password: " <> show(iterations) <> " is not a number of iterations."),
		(),
	)
	salt = random.bytes(16)
	hash = derive(password, salt, iterations, 32)
	// The format of the Password Hashing Competition.
	strings.join(arrays.of("", method, "i=" <> show(iterations), to_base64(salt), to_base64(hash)), "$")
}

method = "pbkdf2-sha256"

max_iterations = 2147483647

// verify_password reports whether 'password' is the one of a hash that 'hash_password' has made, and '#False()' for a
// text that is no such hash. The hash says how many iterations it was made with, so that hashes stay valid when the
// number is raised.
verify_password = (password : String, hash : String) -> Bool {
	parts = strings.split(hash, "$")
	@if(arrays.length(parts) != 5 || arrays.at(parts, 0) != "" || arrays.at(parts, 1) != method, #False(), {
		setting = arrays.at(parts, 2)
		iterations = options.default_value(strings.parse_int(strings.skip(setting, 2)), 0)
		(from_base64(arrays.at(parts, 3)), from_base64(arrays.at(parts, 4)))
		|> ((#Some(salt), #Some(expected)) ? setting == "i=" <> show(iterations) && iterations > 0 && iterations <= max_iterations) {
			size = bytes.length(expected)
			size > 0 && size <= 64 && is_same(derive(password, salt, iterations, size), expected)
		}
		 & (_) { #False() }
	})
}

// Base64 without the padding at its end.
to_base64 = (data : bytes.Bytes) -> String { strings.replace(encoding.to_base64(data), "=", "") }

from_base64 = (text : String) -> Option[bytes.Bytes] {
	encoding.from_base64(strings.pad_end(text, { strings.length(text) + 3 } / 4 * 4, "="))
}
