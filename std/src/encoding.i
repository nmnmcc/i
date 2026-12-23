// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Encodings of text and bytes: Base64, hexadecimal, percent-encoding, HTML, and UTF-8. A byte is an Int from 0 to
// 255, and the bytes of a text are its UTF-8. Decoding what is not valid yields '#None'.

(
	(#None, #Some, Option) = std/options,
	std/strings,
)

(
	to_utf8,
	from_utf8,
	to_base64,
	from_base64,
	to_base64_url,
	from_base64_url,
	to_hex,
	from_hex,
	to_url,
	from_url,
	to_html,
)

--- C#
using System;
using System.Linq;
using System.Net;
using System.Text;

private static readonly UTF8Encoding Strict = new(false, true);

private static byte[] Bytes(long[] values) => values.Select(value =>
    value is >= 0 and <= 255
        ? (byte)value
        : throw new InvalidOperationException("encoding: " + value + " is not a byte.")).ToArray();

private static long[] Numbers(byte[] bytes) => Array.ConvertAll(bytes, value => (long)value);

public static long[] Utf8(string text) => Numbers(Encoding.UTF8.GetBytes(text));

public static R Text<R>(long[] bytes, Func<string, R> found, Func<R> missing)
{
    try
    {
        return found(Strict.GetString(Bytes(bytes)));
    }
    catch (DecoderFallbackException)
    {
        return missing();
    }
}

public static string Base64(long[] bytes) => Convert.ToBase64String(Bytes(bytes));

public static R Unbase64<R>(string text, Func<long[], R> found, Func<R> missing)
{
    var bytes = new byte[text.Length];
    return Convert.TryFromBase64String(text, bytes, out var count) ? found(Numbers(bytes[..count])) : missing();
}

public static string Hex(long[] bytes) => Convert.ToHexStringLower(Bytes(bytes));

public static R Unhex<R>(string text, Func<long[], R> found, Func<R> missing)
{
    if (text.Length % 2 != 0 || !text.All(Uri.IsHexDigit)) return missing();
    return found(Numbers(Convert.FromHexString(text)));
}

// A text as a part of a URL: every character that has a meaning there is written as '%' and two digits.
public static string ToUrl(string text) => Uri.EscapeDataString(text);

public static R Unurl<R>(string text, Func<string, R> found, Func<R> missing)
{
    for (var index = 0; index < text.Length; index++)
        if (text[index] == '%' && (index + 2 >= text.Length || !Uri.IsHexDigit(text[index + 1]) || !Uri.IsHexDigit(text[index + 2])))
            return missing();
    return found(Uri.UnescapeDataString(text));
}

// A text as the content of an element or an attribute of HTML.
public static string ToHtml(string text) => WebUtility.HtmlEncode(text);

--- i
// The bytes of a text in UTF-8.
to_utf8 = (text : String) -> Array[Int] { utf8(text) }

// The text that UTF-8 bytes stand for.
from_utf8 = (bytes : Array[Int]) -> Option[String] {
	text(bytes, (found : String) -> Option[String] { #Some(found) }, () -> Option[String] { #None() })
}

// Bytes, or the bytes of a text, in Base64.
to_base64 = (value : String) -> String { base64(utf8(value)) } & (value : Array[Int]) -> String { base64(value) }

// The bytes that Base64 stands for.
from_base64 = (encoded : String) -> Option[Array[Int]] {
	unbase64(
		encoded,
		(found : Array[Int]) -> Option[Array[Int]] { #Some(found) },
		() -> Option[Array[Int]] { #None() },
	)
}

// Base64 with '-' and '_' and without '=' at the end, which needs no encoding in a URL.
to_base64_url = (value : String) -> String { url_safe(to_base64(value)) } & (value : Array[Int]) -> String {
	url_safe(to_base64(value))
}

from_base64_url = (encoded : String) -> Option[Array[Int]] {
	standard = strings.replace(strings.replace(encoded, "-", "+"), "_", "/")
	missing = { 4 - strings.length(standard) % 4 } % 4
	from_base64(standard <> strings.repeat("=", missing))
}

// Bytes, or the bytes of a text, as two hexadecimal digits each.
to_hex = (value : String) -> String { hex(utf8(value)) } & (value : Array[Int]) -> String { hex(value) }

from_hex = (encoded : String) -> Option[Array[Int]] {
	unhex(encoded, (found : Array[Int]) -> Option[Array[Int]] { #Some(found) }, () -> Option[Array[Int]] { #None() })
}

// The text that percent-encoding stands for.
from_url = (encoded : String) -> Option[String] {
	unurl(encoded, (found : String) -> Option[String] { #Some(found) }, () -> Option[String] { #None() })
}

url_safe = (encoded : String) -> String {
	strings.replace(strings.replace(strings.replace(encoded, "+", "-"), "/", "_"), "=", "")
}

// The region also defines:
// to_url(text) - the text as a part of a URL.
// to_html(text) - the text as the content of an element or an attribute of HTML.
