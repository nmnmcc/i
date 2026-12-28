// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Text. A String is a sequence of UTF-16 code units, as in .NET, and indexes count those units. A single character
// is a String of one unit, or its code as an Int. Comparisons are by code unit, without regard to a culture.
//
//     names = strings.split("ada, alan", ", ") // arrays.of("ada", "alan")
//     number = strings.pad_start("7", 3, "0")  // "007"

(
	(if) = std/core,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	length,
	at,
	code_at,
	codes,
	from_codes,
	chars,
	slice,
	skip,
	split,
	lines,
	words,
	join,
	concat,
	contains,
	starts_with,
	ends_with,
	index_of,
	last_index_of,
	replace,
	trim,
	trim_start,
	trim_end,
	to_upper,
	to_lower,
	pad_start,
	pad_end,
	repeat,
	reverse,
	parse_int,
	parse_float,
	format,
	is_digit,
	is_letter,
	is_whitespace,
	is_empty,
	get,
	take,
)

--- csharp pure
using System;
using System.Collections.Immutable;
using System.Globalization;
using System.Linq;
using I.Runtime;

// length returns the number of code units.
public static long Length(string text) => text.Length;

// at returns the character at 'index', counting from 0. An index outside the string stops the program.
public static string At(string text, long index) => text[CheckedIndex(text, index, "at")].ToString();

// code_at returns the code of the character at 'index'. An index outside the string stops the program.
public static long CodeAt(string text, long index) => text[CheckedIndex(text, index, "code_at")];

// codes returns the codes of the characters.
public static long[] Codes(string text) => text.Select(c => (long)c).ToArray();

// from_codes returns the string of the characters with these codes. A code outside 0 to 65535 stops the program.
public static string FromCodes(ImmutableArray<long> codes) =>
    string.Create(codes.Length, codes, (characters, codes) =>
    {
        for (var i = 0; i < codes.Length; i++)
            characters[i] = codes[i] is >= char.MinValue and <= char.MaxValue
                ? (char)codes[i]
                : throw new ProgramStoppedException($"strings.from_codes: {codes[i]} is not the code of a character.");
    });

// chars returns the characters, each as a string.
public static string[] Chars(string text) => text.Select(c => c.ToString()).ToArray();

// slice returns up to 'count' characters from the index 'start'. Parts outside the string are left out.
public static string Slice(string text, long start, long count)
{
    var from = (int)Math.Clamp(start, 0, text.Length);
    // What is before the first character counts.
    var inside = Math.Max(count, 0) + Math.Min(start, 0);
    return text.Substring(from, (int)Math.Clamp(inside, 0, text.Length - from));
}

// skip returns the characters after the first 'count'.
public static string Skip(string text, long count) => text[(int)Math.Clamp(count, 0, text.Length)..];

// split returns the parts between the occurrences of 'separator'. An empty separator stops the program.
public static string[] Split(string text, string separator) =>
    separator.Length == 0
        ? throw new ProgramStoppedException("strings.split: the separator is empty.")
        : text.Split(separator);

// lines returns the lines without their line breaks. A line break at the end starts no further line.
public static string[] Lines(string text)
{
    var lines = text.ReplaceLineEndings("\n").Split('\n');
    return lines[^1].Length == 0 ? lines[..^1] : lines;
}

// words returns the parts between runs of white space.
public static string[] Words(string text) => text.Split((char[])null, StringSplitOptions.RemoveEmptyEntries);

// join returns the parts with 'separator' between each two.
public static string Join(ImmutableArray<string> parts, string separator) => string.Join(separator, parts.AsSpan());

// concat returns the parts, one after the other.
public static string Concat(ImmutableArray<string> parts) => string.Concat(parts.AsSpan());

// contains reports whether 'part' occurs in the text.
public static bool Contains(string text, string part) => text.Contains(part, StringComparison.Ordinal);

// starts_with reports whether the text begins with 'part'.
public static bool StartsWith(string text, string part) => text.StartsWith(part, StringComparison.Ordinal);

// ends_with reports whether the text ends with 'part'.
public static bool EndsWith(string text, string part) => text.EndsWith(part, StringComparison.Ordinal);

// index_of returns where 'part' first occurs, or '#None' if it does not.
public static Option<long> IndexOf(string text, string part) => FoundAt(text.IndexOf(part, StringComparison.Ordinal));

// last_index_of returns where 'part' last occurs, or '#None' if it does not.
public static Option<long> LastIndexOf(string text, string part) =>
    FoundAt(text.LastIndexOf(part, StringComparison.Ordinal));

private static Option<long> FoundAt(int index) => index < 0 ? new None() : new Some<long>(index);

// replace returns the text with every occurrence of 'part' replaced with 'other'. An empty 'part' stops the program.
public static string Replace(string text, string part, string other) =>
    part.Length == 0
        ? throw new ProgramStoppedException("strings.replace: the part to replace is empty.")
        : text.Replace(part, other, StringComparison.Ordinal);

// trim returns the text without the white space at either end.
public static string Trim(string text) => text.Trim();

// trim_start returns the text without the white space at its start.
public static string TrimStart(string text) => text.TrimStart();

// trim_end returns the text without the white space at its end.
public static string TrimEnd(string text) => text.TrimEnd();

// to_upper returns the text in upper case, without regard to a culture.
public static string ToUpper(string text) => text.ToUpperInvariant();

// to_lower returns the text in lower case, without regard to a culture.
public static string ToLower(string text) => text.ToLowerInvariant();

// pad_start returns the text filled with 'filler', a string of one character, on the left up to 'width' characters. It
// stops the program if 'filler' is not one character or 'width' is negative.
public static string PadStart(string text, long width, string filler) =>
    text.PadLeft(CheckedSize(width, "pad_start"), FillerCharacter(filler, "pad_start"));

// pad_end returns the text filled with 'filler', a string of one character, on the right up to 'width' characters. It
// stops the program if 'filler' is not one character or 'width' is negative.
public static string PadEnd(string text, long width, string filler) =>
    text.PadRight(CheckedSize(width, "pad_end"), FillerCharacter(filler, "pad_end"));

// repeat returns the text 'count' times in a row. It stops the program if 'count' is negative or the result is too
// long.
public static string Repeat(string text, long count)
{
    var times = CheckedSize(count, "repeat");
    return CheckedSize((long)times * text.Length, "repeat") == 0 ? "" : string.Concat(Enumerable.Repeat(text, times));
}

// reverse returns the characters in the opposite order. A pair of surrogates stays together.
public static string Reverse(string text) => string.Concat(text.EnumerateRunes().Reverse().Select(r => r.ToString()));

// parse_int returns the integer that the whole string writes, with an optional sign, or '#None' if it writes none.
public static Option<long> ParseInt(string text) =>
    long.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var value)
        ? new Some<long>(value)
        : new None();

// parse_float returns the number that the whole string writes, with an optional sign, fraction, and exponent, or
// '#None' if it writes none. 'NaN', 'Infinity', and a number outside the range of 'Float' are none.
public static Option<double> ParseFloat(string text)
{
    const NumberStyles styles =
        NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint | NumberStyles.AllowExponent;
    // .NET reads 'NaN' and 'Infinity', and as infinity what is outside the range of Float.
    return double.TryParse(text, styles, CultureInfo.InvariantCulture, out var value) && double.IsFinite(value)
        ? new Some<double>(value)
        : new None();
}

// format returns the number with 'places' places after the point, of which there are at most 99.
public static string Format(double value, long places) =>
    value.ToString("F" + Math.Clamp(places, 0, 99), CultureInfo.InvariantCulture);

// is_digit reports whether the string is one of the digits '0' to '9'.
public static bool IsDigit(string text) => text.Length == 1 && char.IsAsciiDigit(text[0]);

// is_letter reports whether the string is one letter.
public static bool IsLetter(string text) => text.Length == 1 && char.IsLetter(text[0]);

// is_whitespace reports whether the string is one white-space character.
public static bool IsWhitespace(string text) => text.Length == 1 && char.IsWhiteSpace(text[0]);

private static int CheckedIndex(string text, long index, string function) =>
    index >= 0 && index < text.Length
        ? (int)index
        : throw new ProgramStoppedException($"strings.{function}: the index {index} is out of range.");

private static int CheckedSize(long count, string function) =>
    count >= 0 && count <= int.MaxValue / 2
        ? (int)count
        : throw new ProgramStoppedException($"strings.{function}: a string cannot have {count} characters.");

private static char FillerCharacter(string filler, string function) =>
    filler.Length == 1
        ? filler[0]
        : throw new ProgramStoppedException($"strings.{function}: the filler must be one character.");

--- i
// is_empty reports whether the text has no characters.
is_empty = (text : String) -> Bool { text == "" }

// get returns the character at 'index', or '#None' if the string has none there.
get = (text : String, index : Int) -> Option[String] {
	@if(index >= 0 && index < length(text), #Some(at(text, index)), #None())
}

// take returns the first 'count' characters, or all of them if there are fewer.
take = (text : String, count : Int) -> String { slice(text, 0, count) }
