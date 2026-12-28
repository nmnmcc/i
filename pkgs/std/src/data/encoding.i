// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Encodings of text and bytes: Base64, hexadecimal, percent-encoding, HTML, UTF-8, and gzip. The bytes of a text are
// its UTF-8. Decoding what is not valid yields '#None'.
//
//     key = encoding.to_hex("AB")             // "4142"
//     query = "?q=" <> encoding.to_url("a b") // "?q=a%20b"
//     data = encoding.from_base64("aGk=")     // #Some of the bytes of "hi"

(
	(Bytes) = std/data/bytes,
	std/data/math,
	std/data/strings,
	(csharp) = std/languages,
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

--- csharp pure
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

// from_utf8 returns the text that UTF-8 bytes stand for, or '#None' where they are not UTF-8.
public static Option<string> FromUtf8(Bytes data)
{
    try
    {
        return new Some<string>(Strict.GetString(data.Memory.Span));
    }
    catch (DecoderFallbackException)
    {
        return new None();
    }
}

public static string LossyText(Bytes data) => Encoding.UTF8.GetString(data.Memory.Span);

public static string Base64(Bytes data) => Convert.ToBase64String(data.Memory.Span);

// from_base64 returns the bytes that Base64 stands for, or '#None' where the text is not Base64. White space is
// skipped.
public static Option<Bytes> FromBase64(string encoded)
{
    var data = new byte[encoded.Length];
    return Convert.TryFromBase64String(encoded, data, out var count) ? new Some<Bytes>(Bytes.Own(data[..count])) : new None();
}

public static string Hex(Bytes data) => Convert.ToHexStringLower(data.Memory.Span);

// from_hex returns the bytes that hexadecimal digits of either case stand for, two digits for each, or '#None' where
// the text is not such digits.
public static Option<Bytes> FromHex(string encoded) =>
    encoded.Length % 2 == 0 && encoded.All(Uri.IsHexDigit)
        ? new Some<Bytes>(Bytes.Own(Convert.FromHexString(encoded)))
        : new None();

// to_url returns the text as a part of a URL: every character that has a meaning there is written as '%' and two
// digits.
public static string ToUrl(string text) => Uri.EscapeDataString(text);

// from_url returns the text that percent-encoding stands for, or '#None' where a '%' lacks its two digits or the bytes
// are not UTF-8. '+' is itself, as in a path; only a query writes a space so.
public static Option<string> FromUrl(string encoded)
{
    var source = Encoding.UTF8.GetBytes(encoded);
    var data = new byte[source.Length];
    var count = 0;
    for (var index = 0; index < source.Length; index++)
    {
        var value = source[index];
        if (value == '%')
        {
            var digits = source.AsSpan(index + 1, Math.Min(2, source.Length - index - 1));
            if (digits.Length < 2 || !byte.TryParse(digits, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out value))
                return new None();
            index += 2;
        }
        data[count++] = value;
    }
    return FromUtf8(Bytes.Own(data[..count]));
}

public static Bytes Gzip(Bytes data)
{
    var target = new byte[GZipEncoder.GetMaxCompressedLength(data.Length)];
    if (!GZipEncoder.TryCompress(data.Memory.Span, target, out var count, quality: 1)) throw new UnreachableException();
    return Bytes.Own(target[..count]);
}

public static Option<Bytes> Gunzip(Bytes data, long limit)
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
        if (status is OperationStatus.InvalidData or OperationStatus.NeedMoreData) return new None();
        if (target.WrittenCount >= limit || (status == OperationStatus.Done && source.IsEmpty))
            return new Some<Bytes>(Bytes.Own(target.WrittenSpan.ToArray()));
        // The data can have several parts, each with its own beginning.
        if (status == OperationStatus.Done) decoder.Reset();
    }
}

// to_html returns the text as the content of an element or an attribute of HTML.
public static string ToHtml(string text) => WebUtility.HtmlEncode(text);

--- i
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
// The result has at most 'limit' bytes and leaves out the rest, because a few bytes can stand for more than the memory
// holds.
from_gzip = (data : Bytes, limit : Int = math.max_int) -> Option[Bytes] { gunzip(data, limit) }

to_url_safe = (encoded : String) -> String {
	strings.replace(strings.replace(strings.replace(encoded, "+", "-"), "/", "_"), "=", "")
}
