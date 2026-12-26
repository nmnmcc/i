// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Encodings of text and bytes: Base64, hexadecimal, percent-encoding, HTML, UTF-8, and gzip. The bytes of a text are its
// UTF-8. Decoding what is not valid yields '#None'.

(
	(Bytes) = std/bytes,
	(#None, #Some, Option) = std/options,
	std/strings,
)

(
	to_utf8,
	from_utf8,
	from_utf8_lossy,
	to_base64,
	from_base64,
	to_base64_url,
	from_base64_url,
	to_hex,
	from_hex,
	to_url,
	from_url,
	to_html,
	to_gzip,
	from_gzip,
)

--- C# pure
using System;
using System.Buffers;
using System.Diagnostics;
using System.Globalization;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Text;
using I.Runtime;
using System.Threading.Tasks;

private static readonly UTF8Encoding Strict = new(false, true);

public static Bytes Utf8(string text) => Bytes.Own(Encoding.UTF8.GetBytes(text));

public static ValueTask<R> Text<R>(Bytes data, Func<string, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    try
    {
        return found(Strict.GetString(data.Memory.Span));
    }
    catch (DecoderFallbackException)
    {
        return missing();
    }
}

public static string LossyText(Bytes data) => Encoding.UTF8.GetString(data.Memory.Span);

public static string Base64(Bytes data) => Convert.ToBase64String(data.Memory.Span);

public static ValueTask<R> Unbase64<R>(string text, Func<Bytes, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    var data = new byte[text.Length];
    return Convert.TryFromBase64String(text, data, out var count) ? found(Bytes.Own(data[..count])) : missing();
}

public static string Hex(Bytes data) => Convert.ToHexStringLower(data.Memory.Span);

public static ValueTask<R> Unhex<R>(string text, Func<Bytes, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    if (text.Length % 2 != 0 || !text.All(Uri.IsHexDigit)) return missing();
    return found(Bytes.Own(Convert.FromHexString(text)));
}

// A text as a part of a URL: every character that has a meaning there is written as '%' and two digits.
public static string ToUrl(string text) => Uri.EscapeDataString(text);

public static ValueTask<R> Unurl<R>(string text, Func<string, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    var encoded = Encoding.UTF8.GetBytes(text);
    var data = new byte[encoded.Length];
    var count = 0;
    for (var index = 0; index < encoded.Length; index++)
    {
        var value = encoded[index];
        if (value == '%')
        {
            var digits = encoded.AsSpan(index + 1, Math.Min(2, encoded.Length - index - 1));
            if (digits.Length < 2 || !byte.TryParse(digits, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out value))
                return missing();
            index += 2;
        }
        data[count++] = value;
    }
    return Text(Bytes.Own(data[..count]), found, missing);
}

public static Bytes Gzip(Bytes data)
{
    var target = new byte[GZipEncoder.GetMaxCompressedLength(data.Length)];
    if (!GZipEncoder.TryCompress(data.Memory.Span, target, out var count, quality: 1)) throw new UnreachableException();
    return Bytes.Own(target[..count]);
}

public static ValueTask<R> Gunzip<R>(Bytes data, long limit, Func<Bytes, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    using var decoder = new GZipDecoder();
    var source = data.Memory.Span;
    var target = new ArrayBufferWriter<byte>();
    while (true)
    {
        var room = target.GetSpan();
        var left = limit - target.WrittenCount;
        var status = decoder.Decompress(source, left < room.Length ? room[..(int)left] : room, out var read, out var written);
        source = source[read..];
        target.Advance(written);
        if (status is OperationStatus.InvalidData or OperationStatus.NeedMoreData) return missing();
        if (target.WrittenCount >= limit || (status == OperationStatus.Done && source.IsEmpty))
            return found(Bytes.Own(target.WrittenSpan.ToArray()));
        // The data can have several parts, each with its own beginning.
        if (status == OperationStatus.Done) decoder.Reset();
    }
}

// A text as the content of an element or an attribute of HTML.
public static string ToHtml(string text) => WebUtility.HtmlEncode(text);

--- i
// The bytes of a text in UTF-8.
to_utf8 = (text : String) -> Bytes { utf8(text) }

// The text that UTF-8 bytes stand for.
from_utf8 = (data : Bytes) -> Option[String] {
	text(data, (found : String) -> Option[String] { #Some(found) }, () -> Option[String] { #None() })
}

// The text that UTF-8 bytes stand for, where what is not UTF-8 becomes U+FFFD, as when a file is read as text.
from_utf8_lossy = (data : Bytes) -> String { lossy_text(data) }

// Bytes, or the bytes of a text, in Base64.
to_base64 = (value : String) -> String { base64(utf8(value)) } & (value : Bytes) -> String { base64(value) }

// The bytes that Base64 stands for.
from_base64 = (encoded : String) -> Option[Bytes] {
	unbase64(encoded, (found : Bytes) -> Option[Bytes] { #Some(found) }, () -> Option[Bytes] { #None() })
}

// Base64 with '-' and '_' and without '=' at the end, which needs no encoding in a URL.
to_base64_url = (value : String) -> String { url_safe(to_base64(value)) } & (value : Bytes) -> String {
	url_safe(to_base64(value))
}

from_base64_url = (encoded : String) -> Option[Bytes] {
	standard = strings.replace(strings.replace(encoded, "-", "+"), "_", "/")
	missing = { 4 - strings.length(standard) % 4 } % 4
	from_base64(standard <> strings.repeat("=", missing))
}

// Bytes, or the bytes of a text, as two hexadecimal digits each.
to_hex = (value : String) -> String { hex(utf8(value)) } & (value : Bytes) -> String { hex(value) }

from_hex = (encoded : String) -> Option[Bytes] {
	unhex(encoded, (found : Bytes) -> Option[Bytes] { #Some(found) }, () -> Option[Bytes] { #None() })
}

// The text that percent-encoding stands for. '+' is itself, as in a path; only a query writes a space so.
from_url = (encoded : String) -> Option[String] {
	unurl(encoded, (found : String) -> Option[String] { #Some(found) }, () -> Option[String] { #None() })
}

// Bytes, or the bytes of a text, as fewer bytes, in the format of gzip. This favors speed over the last bytes.
to_gzip = (value : String) -> Bytes { gzip(utf8(value)) } & (value : Bytes) -> Bytes { gzip(value) }

// The bytes that were compressed with gzip. 'limit' is the most that the result has, and the rest is left out, because a few
// bytes can stand for more than the memory holds.
from_gzip = (data : Bytes, limit : Int = 9223372036854775807) -> Option[Bytes] {
	gunzip(data, limit, (found : Bytes) -> Option[Bytes] { #Some(found) }, () -> Option[Bytes] { #None() })
}

url_safe = (encoded : String) -> String {
	strings.replace(strings.replace(strings.replace(encoded, "+", "-"), "/", "_"), "=", "")
}

// The region also defines:
// to_url(text) - the text as a part of a URL.
// to_html(text) - the text as the content of an element or an attribute of HTML.
