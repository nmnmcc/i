// SPDX-License-Identifier: GPL-3.0-or-later

// .NET through a C# region. 'pure' promises that the types of the functions say all that these do, so they can be used
// wherever a function of i can. The compiler believes it.

(
	sqrt,
	max,
	pi,
	upper,
	split,
	join,
	longest,
	sorted,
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

public static double Sqrt(double x) => Math.Sqrt(x);
public static long Max(long first, long second) => Math.Max(first, second);
public static double Pi() => Math.PI;
public static string Upper(string s) => s.ToUpperInvariant();
public static string[] Split(string s, string pattern) => Regex.Split(s, pattern);
public static string Join(string separator, string[] items) => string.Join(separator, items);

// An array of i does not change. .NET shares it as an 'ImmutableArray', and gets a copy of its own as a 'T[]'.
public static string Longest(ImmutableArray<string> items) => items.MaxBy(item => item.Length) ?? "";
public static string[] Sorted(string[] items)
{
    Array.Sort(items, StringComparer.Ordinal);
    return items;
}

// A .NET type passes through i as it is.
public static StringBuilder Builder() => new();
public static StringBuilder Append(StringBuilder b, string s) => b.Append(s);
public static string Contents(StringBuilder b) => b.ToString();

// An implementation of a .NET interface calls an i function.
public static IDisposable Disposable(Action dispose) => new Disposer(dispose);
public static void Dispose(IDisposable d) => d.Dispose();

private sealed class Disposer(Action dispose) : IDisposable
{
    public void Dispose() => dispose();
}
