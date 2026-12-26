// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Regular expressions of .NET. A pattern that needs no backtracking is matched in time that is proportional to the
// length of the text, so that a text from outside cannot make matching take forever. Backreferences and lookarounds
// need backtracking, and have no such limit. A pattern that is not valid stops the program.
//
// '$' matches at the end of the text, as in Go, JavaScript, and JSON Schema. In .NET it also matches before a line break
// at the end, so that '^[a-z]+$' accepts "name\n". With '(?m)', '^' and '$' match at the start and the end of each line.

(
	(#None, #Some, Option) = std/options,
)

(
	#Match(..),
	is_match,
	find,
	find_all,
	replace,
	replace_with,
	split,
	escape,
)

--- C# pure
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

private static readonly ConcurrentDictionary<string, Regex> Patterns = new(StringComparer.Ordinal);

private static Regex Of(string pattern) => Patterns.GetOrAdd(pattern, Compile);

private static Regex Compile(string pattern)
{
    var exact = Regex.IsMatch(pattern, @"\(\?[a-z]*m") ? pattern : Tokens.Replace(pattern, token => token.Value == "$" ? @"\z" : token.Value);
    try
    {
        return new Regex(exact, RegexOptions.CultureInvariant | RegexOptions.NonBacktracking);
    }
    catch (NotSupportedException)
    {
        return new Regex(exact, RegexOptions.CultureInvariant);
    }
    catch (RegexParseException) when (exact != pattern)
    {
        // The message has the pattern as it is written.
        return new Regex(pattern);
    }
}

// An escaped character, a class of characters, or an end, so that '$' is found where it is one.
private static readonly Regex Tokens = new(@"\\.|\[\^?\]?(?:\\.|[^\]\\])*\]|\$", RegexOptions.CultureInvariant | RegexOptions.Singleline);

private static ValueTask<T> Made<T>(Match match, Func<string, long, string[], ValueTask<T>> make)
{
    var groups = new string[match.Groups.Count - 1];
    for (var index = 0; index < groups.Length; index++) groups[index] = match.Groups[index + 1].Value;
    return make(match.Value, match.Index, groups);
}

// Whether the pattern matches somewhere in the text. Write '^' and '$' to match the whole text.
public static bool IsMatch(string text, string pattern) => Of(pattern).IsMatch(text);

public static ValueTask<R> First<R>(
    string text, string pattern, Func<string, long, string[], ValueTask<R>> found, Func<ValueTask<R>> missing)
{
    var match = Of(pattern).Match(text);
    return match.Success ? Made(match, found) : missing();
}

public static async ValueTask<ImmutableArray<T>> Every<T>(
    string text, string pattern, long limit, Func<string, long, string[], ValueTask<T>> make)
{
    var made = new List<T>();
    for (var match = Of(pattern).Match(text); match.Success && made.Count < limit; match = match.NextMatch())
        made.Add(await Made(match, make));
    return [.. made];
}

// The text with each match of the pattern replaced. In the replacement, '$1' is the first group.
public static string Replace(string text, string pattern, string replacement) =>
    Of(pattern).Replace(text, replacement);

public static async ValueTask<string> Rewrite(
    string text, string pattern, Func<string, long, string[], ValueTask<string>> change)
{
    var result = new StringBuilder();
    var kept = 0;
    foreach (Match match in Of(pattern).Matches(text))
    {
        result.Append(text, kept, match.Index - kept).Append(await Made(match, change));
        kept = match.Index + match.Length;
    }
    return result.Append(text, kept, text.Length - kept).ToString();
}

// The parts of the text between the matches of the pattern.
public static string[] Split(string text, string pattern)
{
    var parts = new List<string>();
    var kept = 0;
    foreach (Match match in Of(pattern).Matches(text))
    {
        parts.Add(text[kept..match.Index]);
        kept = match.Index + match.Length;
    }
    parts.Add(text[kept..]);
    return parts.ToArray();
}

// A pattern that matches the text itself, with no character having a special meaning.
public static string Escape(string text) => Regex.Escape(text);

--- i
// What a pattern matched: the text, the index at which it starts, and what each group in parentheses matched.
#Match = (text = String, index = Int, groups = Array[String])

// The first match of the pattern, if there is one.
find = (text : String, pattern : String) -> Option[#Match] {
	first(
		text,
		pattern,
		(found : String, index : Int, groups : Array[String]) -> Option[#Match] { #Some(#Match(text = found, index = index, groups = groups)) },
		() -> Option[#Match] { #None() },
	)
}

// The matches of the pattern that do not overlap, from left to right, and at most 'limit' of them.
find_all = (text : String, pattern : String, limit : Int = 9223372036854775807) -> Array[#Match] {
	every(text, pattern, limit, (found : String, index : Int, groups : Array[String]) -> #Match {
		#Match(text = found, index = index, groups = groups)
	})
}

// The text with each match replaced by what 'change' makes of it.
replace_with = [N](text : String, pattern : String, change : (#Match) <- (..N) -> String) -> String {
	rewrite(text, pattern, (found : String, index : Int, groups : Array[String]) -> String {
		change(#Match(text = found, index = index, groups = groups))
	})
}

// The region also defines:
// is_match(text, pattern) - whether the pattern matches somewhere in the text.
// replace(text, pattern, replacement) - the text with each match replaced; '$1' is the first group.
// split(text, pattern) - the parts of the text between the matches.
// escape(text) - the pattern that matches the text itself.
