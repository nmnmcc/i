// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(show) = std/core,
	std/data/bytes,
	std/data/encoding,
	std/data/schemas,
	std/data/strings,
	(#None, #Some) = std/options,
	std/testing,
)

(
	a_text_is_its_utf8_bytes,
	bytes_are_written_and_read_in_base64,
	bytes_are_written_and_read_in_the_base64_of_urls,
	bytes_are_written_and_read_in_hexadecimal,
	text_is_written_and_read_in_percent_encoding,
	the_characters_of_markup_are_escaped_for_html,
	gzip_gives_back_what_it_compressed,
	what_is_encoded_is_decoded,
)

// The bytes 255 and 254, which are not text.
no_text = bytes.from_array(arrays.of(255, 254))

a_text_is_its_utf8_bytes = () {
	testing.equal(bytes.to_array(encoding.to_utf8("é")), arrays.of(195, 169))
	testing.equal(encoding.from_utf8(encoding.to_utf8("héllo ☃😀")), #Some("héllo ☃😀"))
	testing.equal(encoding.from_utf8(no_text), #None())
	testing.equal(encoding.from_utf8_lossy(no_text), "��")
	// Half of a surrogate pair is no character.
	testing.equal(encoding.to_utf8(strings.at("😀", 0)), encoding.to_utf8("�"))
}

bytes_are_written_and_read_in_base64 = () {
	testing.equal(encoding.to_base64("héllo ☃"), "aMOpbGxvIOKYgw==")
	testing.equal(encoding.to_base64(no_text), "//4=")
	testing.equal(encoding.from_base64("//4="), #Some(no_text))
	testing.equal(encoding.from_base64(""), #Some(bytes.empty()))
	testing.each(arrays.of("!!", "//4", "A"), (text) { testing.equal(encoding.from_base64(text), #None()) })
}

bytes_are_written_and_read_in_the_base64_of_urls = () {
	testing.equal(encoding.to_base64_url(no_text), "__4")
	testing.equal(encoding.to_base64_url("a"), "YQ")
	testing.each(arrays.of("", "a", "ab", "abc", "abcd"), (text) {
		testing.equal(encoding.from_base64_url(encoding.to_base64_url(text)), #Some(encoding.to_utf8(text)))
	})
	testing.equal(encoding.from_base64_url("A"), #None())
}

bytes_are_written_and_read_in_hexadecimal = () {
	testing.equal((encoding.to_hex("AB"), encoding.to_hex(no_text)), ("4142", "fffe"))
	testing.equal(encoding.from_hex("FFfe"), #Some(no_text))
	testing.each(arrays.of("4", "4x", " 41"), (text) { testing.equal(encoding.from_hex(text), #None()) })
}

text_is_written_and_read_in_percent_encoding = () {
	testing.equal(encoding.to_url("a b&c=d/é"), "a%20b%26c%3Dd%2F%C3%A9")
	testing.equal(encoding.from_url("a%20b%26%c3%a9+é"), #Some("a b&é+é"))
	// '%ff' is a byte that is not text.
	testing.each(arrays.of("100%", "%4", "%zz", "%-1", "%ff"), (text) { testing.equal(encoding.from_url(text), #None()) })
}

the_characters_of_markup_are_escaped_for_html = () {
	testing.equal(
		encoding.to_html("<a href=\"x\">Tom & Jerry's</a>"),
		"&lt;a href=&quot;x&quot;&gt;Tom &amp; Jerry&#39;s&lt;/a&gt;",
	)
}

gzip_gives_back_what_it_compressed = () {
	text = strings.repeat("over and ", 1000)
	small = encoding.to_gzip(text)
	size = bytes.length(small)
	testing.check(size < 200, "The compressed text has " <> show(size) <> " bytes, not fewer than 200.")
	testing.equal(encoding.from_gzip(small), #Some(encoding.to_utf8(text)))
	testing.equal(encoding.from_gzip(encoding.to_gzip("")), #Some(bytes.empty()))
	// What 'gzip' of a command line writes for "hi".
	hi = options.or_panic(encoding.from_base64("H4sIAAAAAAAAA8vIBACsKpPYAgAAAA=="))
	testing.equal(encoding.from_gzip(hi), #Some(encoding.to_utf8("hi")))
	testing.equal(encoding.from_gzip(bytes.concat(arrays.of(hi, hi))), #Some(encoding.to_utf8("hihi")))
	testing.step("a limit leaves out the rest", () {
		testing.equal(encoding.from_gzip(small, limit = 4), #Some(encoding.to_utf8("over")))
		testing.equal(encoding.from_gzip(small, limit = 9000), #Some(encoding.to_utf8(text)))
	})
	testing.step("what is not gzip, or not all of it, is nothing", () {
		testing.equal(encoding.from_gzip(encoding.to_utf8("over and over and over")), #None())
		testing.equal(encoding.from_gzip(bytes.empty()), #None())
		testing.equal(encoding.from_gzip(bytes.take(small, bytes.length(small) - 9)), #None())
		testing.equal(encoding.from_gzip(bytes.take(small, 12)), #None())
		testing.equal(encoding.from_gzip(bytes.concat(arrays.of(small, encoding.to_utf8("more")))), #None())
	})
}

what_is_encoded_is_decoded = () {
	testing.property(schemas.bytes, (value) {
		testing.equal(encoding.from_base64(encoding.to_base64(value)), #Some(value))
		testing.equal(encoding.from_base64_url(encoding.to_base64_url(value)), #Some(value))
		testing.equal(encoding.from_hex(encoding.to_hex(value)), #Some(value))
	})
	testing.property(schemas.string, (text) {
		testing.equal(encoding.from_utf8(encoding.to_utf8(text)), #Some(text))
		testing.equal(encoding.from_url(encoding.to_url(text)), #Some(text))
	})
}
