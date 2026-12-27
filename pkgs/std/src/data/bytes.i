// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Bytes: an immutable sequence of bytes, such as the content of a file or of a message. Unlike an array of integers,
// it takes one byte of memory for each byte, and a part of it shares its memory, so 'slice' takes constant time.
//
//     is_png = bytes.starts_with(files.read_bytes("photo"), bytes.of_array(arrays.of(137, 80, 78, 71)))
//
// Text in UTF-8, Base64, and hexadecimal are in 'std/data/encoding'. A region of .NET receives 'Bytes' as 'byte[]', which is
// a copy, or as 'I.Runtime.Bytes', which is the value itself.

(
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	Bytes,
	empty,
	of_array,
	to_array,
	length,
	is_empty,
	at,
	get,
	slice,
	take,
	skip,
	concat,
	index_of,
	starts_with,
)

--- csharp pure
using System;
using I.Runtime;

public static Bytes Empty() => Bytes.Empty;

// The integers, which are each from 0 to 255.
public static Bytes OfArray(long[] values)
{
    var result = new byte[values.Length];
    for (var i = 0; i < values.Length; i++)
        result[i] = values[i] is >= 0 and <= 255
            ? (byte)values[i]
            : throw new ProgramStoppedException($"bytes: {values[i]} is not a byte.");
    return Bytes.Own(result);
}

public static long[] ToArray(Bytes value)
{
    var span = value.Memory.Span;
    var result = new long[span.Length];
    for (var i = 0; i < span.Length; i++) result[i] = span[i];
    return result;
}

public static long Length(Bytes value) => value.Length;

public static long At(Bytes value, long index) =>
    index >= 0 && index < value.Length
        ? value.Memory.Span[(int)index]
        : throw new ProgramStoppedException($"Index {index} is out of range.");

// Up to 'number' bytes from the index 'start'. Parts outside the sequence are left out, as for arrays.
public static Bytes Slice(Bytes value, long start, long number)
{
    var from = (int)Math.Clamp(start, 0, value.Length);
    // What is before the first byte counts.
    var inside = Math.Max(number, 0) + Math.Min(start, 0);
    return value.Slice(from, (int)Math.Clamp(inside, 0, value.Length - from));
}

// What follows the first 'number' bytes.
public static Bytes Skip(Bytes value, long number)
{
    var from = (int)Math.Clamp(number, 0, value.Length);
    return value.Slice(from, value.Length - from);
}

public static Bytes Concat(Bytes[] parts)
{
    var size = 0L;
    foreach (var part in parts) size += part.Length;
    if (size > Array.MaxLength) throw new ProgramStoppedException($"bytes: a sequence cannot have {size} bytes.");
    var result = new byte[size];
    var at = 0;
    foreach (var part in parts)
    {
        part.Memory.Span.CopyTo(result.AsSpan(at));
        at += part.Length;
    }
    return Bytes.Own(result);
}

// Where 'part' starts first, at or after 'from', if it does.
public static Option<long> IndexOf(Bytes value, Bytes part, long from)
{
    var start = (int)Math.Clamp(from, 0, value.Length);
    var found = value.Memory.Span[start..].IndexOf(part.Memory.Span);
    return found < 0 ? new None() : new Some<long>(start + found);
}

public static bool StartsWith(Bytes value, Bytes prefix) => value.Memory.Span.StartsWith(prefix.Memory.Span);

--- i
// An immutable sequence of bytes. '==' compares the bytes, and 'compare' orders them as arrays are ordered.
Bytes = I.Runtime.Bytes

is_empty = (value : Bytes) -> Bool { length(value) == 0 }

// The byte at an index, if there is one.
get = (value : Bytes, index : Int) -> Option[Int] {
	index >= 0 && index < length(value)
	|> (#True()) { #Some(at(value, index)) }
	 & (#False()) { #None() }
}

// The first 'number' bytes, or all of them if there are fewer.
take = (value : Bytes, number : Int) -> Bytes { slice(value, 0, number) }
