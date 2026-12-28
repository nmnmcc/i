// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(not) = std/core,
	std/data/bytes,
	std/data/encoding,
	std/data/hashes,
	std/data/strings,
	std/testing,
)

(
	digests_are_those_of_the_standard,
	keyed_digests_are_those_of_the_standard,
	only_equal_digests_are_the_same,
	a_password_is_verified_against_its_hash,
	password_hashes_are_those_of_pbkdf2,
)

// The examples of FIPS 180-4.
digests_are_those_of_the_standard = () {
	testing.each(
		arrays.of(
			("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
			("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
			(
				"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
				"248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
			),
		),
		((text, digest)) {
			testing.equal(encoding.to_hex(hashes.sha256(text)), digest)
			testing.equal(encoding.to_hex(hashes.sha256(encoding.to_utf8(text))), digest)
		},
	)
}

// The second case of RFC 4231.
keyed_digests_are_those_of_the_standard = () {
	testing.equal(
		encoding.to_hex(hashes.hmac_sha256("what do ya want for nothing?", "Jefe")),
		"5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
	)
}

only_equal_digests_are_the_same = () {
	digest = hashes.sha256("abc")
	testing.check(hashes.is_same(digest, hashes.sha256("abc")), "They are digests of the same text.")
	testing.check(not(hashes.is_same(digest, hashes.sha256("abd"))), "They are digests of different texts.")
	testing.check(not(hashes.is_same(digest, bytes.from_array(arrays.of(1, 2)))), "A part is not the whole.")
}

a_password_is_verified_against_its_hash = () {
	first = hashes.hash_password("correct horse", iterations = 1000)
	second = hashes.hash_password("correct horse", iterations = 1000)
	testing.check(not(first == second), "Each hash has a salt of its own.")
	testing.check(hashes.verify_password("correct horse", first), "The password is verified.")
	testing.check(not(hashes.verify_password("correct horse ", first)), "Another password is not.")
	testing.check(strings.starts_with(hashes.hash_password(""), "$pbkdf2-sha256$i=600000$"), "OWASP asks for 600,000.")
}

// The test vectors of PBKDF2 with HMAC-SHA-256, for the password "password" and the salt "salt".
password_hashes_are_those_of_pbkdf2 = () {
	testing.check(hashes.verify_password("password", "$pbkdf2-sha256$i=1$c2FsdA$Eg+2z/z4syxD5yJSVsT4N6hlSMkszDVICAWYfLcL4Xs"), "One iteration.")
	testing.check(
		hashes.verify_password("password", "$pbkdf2-sha256$i=4096$c2FsdA$xeR41ZKIyEGqUw22hFxMjZYok6ABzk4RpJY4c6qYE0o"),
		"4096 iterations.",
	)
	testing.each(
		arrays.of(
			"",
			"$pbkdf2-sha256$i=0$c2FsdA$Eg+2z/z4syxD5yJSVsT4N6hlSMkszDVICAWYfLcL4Xs",
			"$pbkdf2-sha1$i=1$c2FsdA$Eg+2z/z4syxD5yJSVsT4N6hlSMkszDVICAWYfLcL4Xs",
			"$pbkdf2-sha256$i=1$c2FsdA$",
		),
		(stored) { testing.check(not(hashes.verify_password("password", stored)), "Nothing else is verified.") },
	)
}
