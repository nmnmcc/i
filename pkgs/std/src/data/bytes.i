// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Bytes: an immutable sequence of bytes, such as the content of a file or of a message. Unlike an array of integers,
// it takes one byte of memory for each byte, and a part of it shares its memory, so 'slice' takes constant time.
//
//     is_png = bytes.starts_with(files.read_bytes("photo"), bytes.from_array(arrays.of(137, 80, 78, 71)))
//
// Text in UTF-8, Base64, and hexadecimal are in 'std/data/encoding'. A region of .NET receives 'Bytes' as 'byte[]',
// which is a copy, or as 'I.Runtime.Bytes', which is the value itself.

(
	(if) = std/core,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	Bytes,
	empty,
	from_array,
	to_array,
	length,
	at,
	slice,
	skip,
	concat,
	index_of,
	starts_with,
	is_empty,
	get,
	take,
)

--- csharp pure
using System;
using System.Collections.Immutable;
using I.Runtime;

// empty returns a sequence without bytes.
public static Bytes Empty() => Bytes.Empty;

// from_array returns the bytes whose values are the integers, which are each from 0 to 255. It stops the program for
// another integer.
public static Bytes FromArray(ImmutableArray<long> values)
{
    var result = new byte[values.Length];
    for (var i = 0; i < values.Length; i++)
        result[i] = values[i] is >= 0 and <= 255
            ? (byte)values[i]
            : throw new ProgramStoppedException($"bytes.from_array: {values[i]} is not a byte.");
    return Bytes.Own(result);
}

// to_array returns the values of the bytes, each from 0 to 255.
public static long[] ToArray(Bytes value)
{
    var span = value.Memory.Span;
    var result = new long[span.Length];
    for (var i = 0; i < span.Length; i++) result[i] = span[i];
    return result;
}

// length returns the number of bytes.
public static long Length(Bytes value) => value.Length;

// at returns the byte at 'index'. It stops the program if there is none.
public static long At(Bytes value, long index) =>
    index >= 0 && index < value.Length
        ? value.Memory.Span[(int)index]
        : throw new ProgramStoppedException($"bytes.at: the index {index} is out of range.");

// slice returns up to 'count' bytes from the index 'start'. Parts outside the sequence are left out, as for arrays.
public static Bytes Slice(Bytes value, long start, long count)
{
    var from = (int)Math.Clamp(start, 0, value.Length);
    // What is before the first byte counts.
    var inside = Math.Max(count, 0) + Math.Min(start, 0);
    return value.Slice(from, (int)Math.Clamp(inside, 0, value.Length - from));
}

// skip returns what follows the first 'count' bytes.
public static Bytes Skip(Bytes value, long count)
{
    var from = (int)Math.Clamp(count, 0, value.Length);
    return value.Slice(from, value.Length - from);
}

// concat returns the bytes of the parts, one after the other. It stops the program if they are more than a sequence can
// hold.
public static Bytes Concat(ImmutableArray<Bytes> parts)
{
    var size = 0L;
    foreach (var part in parts) size += part.Length;
    if (size > Array.MaxLength) throw new ProgramStoppedException($"bytes.concat: a sequence cannot have {size} bytes.");
    var result = new byte[size];
    var at = 0;
    foreach (var part in parts)
    {
        part.Memory.Span.CopyTo(result.AsSpan(at));
        at += part.Length;
    }
    return Bytes.Own(result);
}

// index_of returns where 'part' first starts at or after the index 'from', or '#None' if it does not.
public static Option<long> IndexOf(Bytes value, Bytes part, long from)
{
    var start = (int)Math.Clamp(from, 0, value.Length);
    var found = value.Memory.Span[start..].IndexOf(part.Memory.Span);
    return found < 0 ? new None() : new Some<long>(start + found);
}

// starts_with reports whether the bytes begin with 'prefix'.
public static bool StartsWith(Bytes value, Bytes prefix) => value.Memory.Span.StartsWith(prefix.Memory.Span);

--- i
// Bytes is an immutable sequence of bytes. '==' compares the bytes, and 'compare' orders them as arrays are ordered.
Bytes = I.Runtime.Bytes

// is_empty reports whether there are no bytes.
is_empty = (value : Bytes) -> Bool { length(value) == 0 }

// get returns the byte at 'index', or '#None' if there is none.
get = (value : Bytes, index : Int) -> Option[Int] {
	@if(index >= 0 && index < length(value), #Some(at(value, index)), #None())
}

// take returns the first 'count' bytes, or all of them if there are fewer.
take = (value : Bytes, count : Int) -> Bytes { slice(value, 0, count) }
