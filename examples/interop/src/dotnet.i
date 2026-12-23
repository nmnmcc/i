// SPDX-License-Identifier: GPL-3.0-or-later

// .NET through a C# region.

(
	sqrt,
	max,
	pi,
	upper,
	split,
	join,
	builder,
	append,
	contents,
	disposable,
	dispose,
)

--- C#
using System;
using System.Text;
using System.Text.RegularExpressions;

public static double Sqrt(double x) => Math.Sqrt(x);
public static long Max(long a, long b) => Math.Max(a, b);
public static double Pi() => Math.PI;
public static string Upper(string s) => s.ToUpperInvariant();
public static string[] Split(string s, string pattern) => Regex.Split(s, pattern);
public static string Join(string separator, string[] items) => string.Join(separator, items);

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
