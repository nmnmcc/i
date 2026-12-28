// SPDX-License-Identifier: GPL-3.0-or-later

// .NET through a C# region. 'pure' promises that the types of the functions say all that these do, so they can be used
// wherever a function of i can. The compiler believes it.

(
	sqrt,
	max,
	pi,
	to_upper,
	split,
	join,
	longest,
	sort,
	builder,
	append,
	contents,
	disposable,
	dispose,
)

--- csharp pure
using System;
using System.Collections.Immutable;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

// sqrt returns the square root of 'x'.
public static double Sqrt(double x) => Math.Sqrt(x);

// max returns the greater of two numbers.
public static long Max(long first, long second) => Math.Max(first, second);

// pi returns the ratio of the circumference of a circle to its diameter.
public static double Pi() => Math.PI;

// to_upper returns 'text' in capitals, without regard to a culture.
public static string ToUpper(string text) => text.ToUpperInvariant();

// split returns the parts of 'text' between the matches of the regular expression 'pattern'.
public static string[] Split(string text, string pattern) => Regex.Split(text, pattern);

// An array of i does not change. .NET shares it as an 'ImmutableArray', and gets a copy of its own as a 'T[]'.

// join returns the items with 'separator' between them.
public static string Join(ImmutableArray<string> items, string separator) => string.Join(separator, items);

// longest returns the first of the longest items, if there is one.
public static Option<string> Longest(ImmutableArray<string> items) =>
    items.IsEmpty ? new None() : new Some<string>(items.MaxBy(item => item.Length)!);

// sort returns the items in the order of their code units.
public static string[] Sort(string[] items)
{
    Array.Sort(items, StringComparer.Ordinal);
    return items;
}

// A .NET type passes through i as it is.

// builder returns a new builder of a text.
public static StringBuilder Builder() => new();

// append adds 'text' to the end of the builder, and returns the builder.
public static StringBuilder Append(StringBuilder builder, string text) => builder.Append(text);

// contents returns the text of the builder.
public static string Contents(StringBuilder builder) => builder.ToString();

// An implementation of a .NET interface calls an i function.

// disposable returns a resource of .NET that calls 'cleanup' when it is disposed of.
public static IDisposable Disposable(Action cleanup) => new Disposer(cleanup);

// dispose releases a resource.
public static void Dispose(IDisposable disposable) => disposable.Dispose();

private sealed class Disposer(Action cleanup) : IDisposable
{
    public void Dispose() => cleanup();
}
