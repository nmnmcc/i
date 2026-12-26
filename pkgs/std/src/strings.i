// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Text. A String is a sequence of UTF-16 code units, as in .NET, and indexes count those units. A single character
// is a String of one unit, or its code as an Int. Comparisons are by code unit, without regard to a culture.

(
	(#None, #Some, Option) = std/options,
)

(
	length,
	is_empty,
	at,
	get,
	code_at,
	codes,
	from_codes,
	chars,
	slice,
	take,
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
)

--- C# pure
using System;
using System.Globalization;
using System.Linq;
using I.Runtime;
using System.Threading.Tasks;

// The number of code units.
public static long Length(string text) => text.Length;

// The character at an index, counting from 0. An index outside the string stops the program.
public static string At(string text, long index) => text[Index(text, index)].ToString();

// The code of the character at an index.
public static long CodeAt(string text, long index) => text[Index(text, index)];

public static long[] Codes(string text) => text.Select(c => (long)c).ToArray();

// The string of these codes. A code outside 0 to 65535 stops the program.
public static string FromCodes(long[] codes) =>
    string.Create(codes.Length, codes, (characters, codes) =>
    {
        for (var i = 0; i < codes.Length; i++)
            characters[i] = codes[i] is >= char.MinValue and <= char.MaxValue
                ? (char)codes[i]
                : throw new ProgramStoppedException($"{codes[i]} is not the code of a character.");
    });

// The characters, each as a string.
public static string[] Chars(string text) => text.Select(c => c.ToString()).ToArray();

// Up to 'number' characters from the index 'start'. Parts outside the string are left out.
public static string Slice(string text, long start, long number)
{
    var from = (int)Math.Clamp(start, 0, text.Length);
    // What is before the first character counts.
    var inside = Math.Max(number, 0) + Math.Min(start, 0);
    return text.Substring(from, (int)Math.Clamp(inside, 0, text.Length - from));
}

// The characters after the first 'number'.
public static string Skip(string text, long number) => text[(int)Math.Clamp(number, 0, text.Length)..];

// The parts between occurrences of a separator.
public static string[] Split(string text, string separator) =>
    separator.Length == 0
        ? throw new ProgramStoppedException("strings.split: the separator is empty.")
        : text.Split(separator);

// The lines, without their line breaks.
public static string[] Lines(string text)
{
    var lines = text.ReplaceLineEndings("\n").Split('\n');
    return lines[^1].Length == 0 ? lines[..^1] : lines;
}

// The parts between runs of white space.
public static string[] Words(string text) => text.Split((char[])null, StringSplitOptions.RemoveEmptyEntries);

// The parts with the separator between each two.
public static string Join(string[] parts, string separator) => string.Join(separator, parts);

public static string Concat(string[] parts) => string.Concat(parts);

public static bool Contains(string text, string part) => text.Contains(part, StringComparison.Ordinal);

public static bool StartsWith(string text, string part) => text.StartsWith(part, StringComparison.Ordinal);

public static bool EndsWith(string text, string part) => text.EndsWith(part, StringComparison.Ordinal);

public static ValueTask<R> Search<R>(string text, string part, Func<long, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    var at = text.IndexOf(part, StringComparison.Ordinal);
    return at < 0 ? missing() : found(at);
}

public static ValueTask<R> SearchLast<R>(string text, string part, Func<long, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    var at = text.LastIndexOf(part, StringComparison.Ordinal);
    return at < 0 ? missing() : found(at);
}

// Every occurrence of 'part' replaced with 'other'.
public static string Replace(string text, string part, string other) =>
    part.Length == 0
        ? throw new ProgramStoppedException("strings.replace: the part to replace is empty.")
        : text.Replace(part, other, StringComparison.Ordinal);

// Without white space at either end.
public static string Trim(string text) => text.Trim();

public static string TrimStart(string text) => text.TrimStart();

public static string TrimEnd(string text) => text.TrimEnd();

public static string ToUpper(string text) => text.ToUpperInvariant();

public static string ToLower(string text) => text.ToLowerInvariant();

// Filled with 'filler', a string of one character, on the left up to a width.
public static string PadStart(string text, long width, string filler) => text.PadLeft(Size(width), One(filler));

// Filled with 'filler', a string of one character, on the right up to a width.
public static string PadEnd(string text, long width, string filler) => text.PadRight(Size(width), One(filler));

public static string Repeat(string text, long number)
{
    var once = Size(number);
    return Size((long)once * text.Length) == 0 ? "" : string.Concat(Enumerable.Repeat(text, once));
}

public static string Reverse(string text) => string.Concat(text.EnumerateRunes().Reverse().Select(r => r.ToString()));

public static ValueTask<R> Integer<R>(string text, Func<long, ValueTask<R>> found, Func<ValueTask<R>> missing) =>
    long.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var value)
        ? found(value)
        : missing();

public static ValueTask<R> Number<R>(string text, Func<double, ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    const NumberStyles styles =
        NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint | NumberStyles.AllowExponent;
    // .NET reads 'NaN' and 'Infinity', and as infinity what is outside the range of Float.
    return double.TryParse(text, styles, CultureInfo.InvariantCulture, out var value) && double.IsFinite(value)
        ? found(value)
        : missing();
}

// The number with the given number of digits after the point.
public static string Format(double value, long digits) =>
    value.ToString("F" + Math.Clamp(digits, 0, 99), CultureInfo.InvariantCulture);

// Whether the string is one of the digits '0' to '9'.
public static bool IsDigit(string text) => text.Length == 1 && char.IsAsciiDigit(text[0]);

// Whether the string is one letter.
public static bool IsLetter(string text) => text.Length == 1 && char.IsLetter(text[0]);

// Whether the string is one white-space character.
public static bool IsWhitespace(string text) => text.Length == 1 && char.IsWhiteSpace(text[0]);

private static int Index(string text, long index) =>
    index >= 0 && index < text.Length ? (int)index : throw new ProgramStoppedException($"Index {index} is out of range.");

private static int Size(long number) =>
    number >= 0 && number <= int.MaxValue / 2
        ? (int)number
        : throw new ProgramStoppedException($"A string cannot have {number} characters.");

private static char One(string filler) =>
    filler.Length == 1 ? filler[0] : throw new ProgramStoppedException("The filler must be one character.");

--- i
is_empty = (text : String) -> Bool { text == "" }

// The character at an index, if the string has one.
get = (text : String, index : Int) -> Option[String] {
	index >= 0 && index < length(text) |> (#True()) { #Some(at(text, index)) } & (#False()) { #None() }
}

take = (text : String, number : Int) -> String { slice(text, 0, number) }

// Where a part first occurs.
index_of = (text : String, part : String) -> Option[Int] {
	search(text, part, (index : Int) -> Option[Int] { #Some(index) }, () -> Option[Int] { #None() })
}

// Where a part last occurs.
last_index_of = (text : String, part : String) -> Option[Int] {
	search_last(text, part, (index : Int) -> Option[Int] { #Some(index) }, () -> Option[Int] { #None() })
}

// The integer that the whole string writes, with an optional sign.
parse_int = (text : String) -> Option[Int] {
	integer(text, (value : Int) -> Option[Int] { #Some(value) }, () -> Option[Int] { #None() })
}

// The number that the whole string writes, with an optional sign, fraction, and exponent.
parse_float = (text : String) -> Option[Float] {
	number(text, (value : Float) -> Option[Float] { #Some(value) }, () -> Option[Float] { #None() })
}
