// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Encodings of text and bytes: Base64, hexadecimal, percent-encoding, HTML, UTF-8, and gzip. The bytes of a text are
// its UTF-8. Decoding what is not valid yields '#None'.
//
//     key = encoding.to_hex("AB")             // "4142"
//     query = "?q=" <> encoding.to_url("a b") // "?q=a%20b"
//     data = encoding.from_base64("aGk=")     // #Some of the bytes of "hi"

(
	std/collections/arrays,
	(if) = std/core,
	(Bytes) = std/data/bytes,
	std/data/math,
	std/data/strings,
	(#None, #Some, Option) = std/options,
)

(
	from_utf8,
	from_base64,
	from_hex,
	to_url,
	from_url,
	to_html,
	to_utf8,
	from_utf8_lossy,
	to_base64,
	to_base64_url,
	from_base64_url,
	to_hex,
	to_gzip,
	from_gzip,
)

utf8 : (text : String) -> Bytes = @extern("i_p_utf8_encode", pure = #True())
lossy_text : (data : Bytes) -> String = @extern("i_p_utf8_decode", pure = #True())
base64 : (Bytes) -> String = @extern("i_p_base64", pure = #True())
hex : (Bytes) -> String = @extern("i_p_hex", pure = #True())
read_hex : (String) -> Array[Bytes] = @extern("i_p_from_hex", pure = #True())
read_base64 : (String) -> Array[Bytes] = @extern("i_p_from_base64", pure = #True())
// to_url escapes the text for use as a part of a URL.
to_url : (text : String) -> String = @extern("i_p_to_url", pure = #True())
url_bytes : (String) -> Array[Bytes] = @extern("i_p_from_url", pure = #True())
gzip : (Bytes) -> Bytes = @extern("i_p_gzip", pure = #True())
gunzip : (Bytes, Int) -> Array[Bytes] = @extern("i_p_gunzip", pure = #True())

// from_utf8 returns the text of the bytes, or '#None' for invalid UTF-8.
from_utf8 = (data : Bytes) -> Option[String] {
	text = from_utf8_lossy(data)
	@if(to_utf8(text) == data, #Some(text), #None())
}

// from_base64 returns the bytes that Base64 stands for, ignoring ASCII white space.
from_base64 = (encoded : String) -> Option[Bytes] { arrays.first(read_base64(encoded)) }

// from_hex returns the bytes that hexadecimal digits of either case stand for, two digits per byte.
from_hex = (encoded : String) -> Option[Bytes] { arrays.first(read_hex(encoded)) }

// from_url decodes percent escapes as UTF-8. A plus sign stands for itself.
from_url = (encoded : String) -> Option[String] { options.flat_map(arrays.first(url_bytes(encoded)), from_utf8) }

// to_html escapes the characters of markup for HTML text or a quoted attribute.
to_html = (text : String) -> String {
	text
	|> strings.replace("&", "&amp;")
	|> strings.replace("<", "&lt;")
	|> strings.replace(">", "&gt;")
	|> strings.replace("\"", "&quot;")
	|> strings.replace("'", "&#39;")
}

// to_utf8 returns the bytes of a text in UTF-8. Half of a surrogate pair becomes U+FFFD.
to_utf8 = (text : String) -> Bytes { utf8(text) }

// from_utf8_lossy returns the text that UTF-8 bytes stand for, where what is not UTF-8 becomes U+FFFD, as when a file
// is read as text.
from_utf8_lossy = (data : Bytes) -> String { lossy_text(data) }

// to_base64 returns bytes, or the bytes of a text, in Base64.
to_base64 =
	  (value : String) -> String { base64(utf8(value)) }
	& (value : Bytes) -> String { base64(value) }

// to_base64_url returns bytes, or the bytes of a text, in the Base64 of URLs: with '-' and '_', and without '=' at the
// end, which need no encoding there.
to_base64_url =
	  (value : String) -> String { to_url_safe(to_base64(value)) }
	& (value : Bytes) -> String { to_url_safe(to_base64(value)) }

// from_base64_url returns the bytes that the Base64 of URLs stands for, or '#None' where the text is not such Base64.
from_base64_url = (encoded : String) -> Option[Bytes] {
	standard = strings.replace(strings.replace(encoded, "-", "+"), "_", "/")
	missing = { 4 - strings.length(standard) % 4 } % 4
	from_base64(standard <> strings.repeat("=", missing))
}

// to_hex returns bytes, or the bytes of a text, as two lowercase hexadecimal digits each.
to_hex =
	  (value : String) -> String { hex(utf8(value)) }
	& (value : Bytes) -> String { hex(value) }

// to_gzip returns bytes, or the bytes of a text, compressed in the format of gzip. It favors speed over the size of the
// result.
to_gzip =
	  (value : String) -> Bytes { gzip(utf8(value)) }
	& (value : Bytes) -> Bytes { gzip(value) }

// from_gzip returns the bytes that were compressed with gzip, or '#None' where the data is not gzip or not all of it.
// The result has at most 'size' bytes and leaves out the rest, because a few bytes can stand for more than the memory
// holds.
from_gzip = (data : Bytes, size : Int = math.max_int) -> Option[Bytes] { arrays.first(gunzip(data, size)) }

to_url_safe = (encoded : String) -> String {
	strings.replace(strings.replace(strings.replace(encoded, "+", "-"), "/", "_"), "=", "")
}
