// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Regular expressions of .NET. A pattern that needs no backtracking is matched in time that is proportional to the
// length of the text, so that a text from outside cannot make matching take forever. Backreferences and lookarounds
// need backtracking, and have no such limit. A pattern that the program has written is valid or is a mistake, so one that
// is not stops the program. One that comes from a user, a file, or the network goes through 'checked' first.
//
// '$' matches at the end of the text, as in Go, JavaScript, and JSON Schema. In .NET it also matches before a line break
// at the end, so that '^[a-z]+$' accepts "name\n". With '(?m)', '^' and '$' match at the start and the end of each line.

(
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	#Match(..),
	#InvalidPattern(..),
	checked,
	is_match,
	find,
	find_all,
	replace,
	replace_with,
	split,
	escape,
)

// What a pattern matched: the text, the index at which it starts, and what each group in parentheses matched.
#Match = (text = String, index = Int, groups = Array[String])

--- csharp pure
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using I.Runtime;

private static readonly ConcurrentDictionary<string, Regex> Patterns = new(StringComparer.Ordinal);

// A pattern can come from a user, so the cache does not grow without a bound.
private static Regex Of(string pattern)
{
    if (Patterns.TryGetValue(pattern, out var known)) return known;
    var made = Compile(pattern);
    if (Patterns.Count >= 1000) Patterns.Clear();
    Patterns.TryAdd(pattern, made);
    return made;
}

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

private static global::Match Made(Match match)
{
    var groups = ImmutableArray.CreateBuilder<string>(match.Groups.Count - 1);
    for (var index = 1; index < match.Groups.Count; index++) groups.Add(match.Groups[index].Value);
    return new(match.Value, match.Index, groups.MoveToImmutable());
}

// What is wrong with a pattern that someone else gives, if something is. One that needs backtracking is refused, because
// matching it can take forever.
public static Option<string> Problem(string pattern)
{
    try
    {
        return (Of(pattern).Options & RegexOptions.NonBacktracking) != 0
            ? new None()
            : new Some<string>($"Matching the pattern '{pattern}' needs backtracking, which can take forever.");
    }
    catch (RegexParseException e)
    {
        return new Some<string>(e.Message);
    }
}

// Whether the pattern matches somewhere in the text. Write '^' and '$' to match the whole text.
public static bool IsMatch(string text, string pattern) => Of(pattern).IsMatch(text);

// The first match of the pattern, if there is one.
public static Option<global::Match> Find(string text, string pattern)
{
    var match = Of(pattern).Match(text);
    return match.Success ? new Some<global::Match>(Made(match)) : new None();
}

public static global::Match[] Every(string text, string pattern, long limit)
{
    var made = new List<global::Match>();
    for (var match = Of(pattern).Match(text); match.Success && made.Count < limit; match = match.NextMatch())
        made.Add(Made(match));
    return made.ToArray();
}

// The text with each match of the pattern replaced. In the replacement, '$1' is the first group.
public static string Replace(string text, string pattern, string replacement) =>
    Of(pattern).Replace(text, replacement);

// The text with each match replaced by what 'change' makes of it.
public static async ValueTask<string> ReplaceWith(string text, string pattern, Func<global::Match, ValueTask<string>> change)
{
    var result = new StringBuilder();
    var kept = 0;
    foreach (Match match in Of(pattern).Matches(text))
    {
        if (Scheduler.Preempting && Scheduler.Preempt()) await Turn.Next;
        result.Append(text, kept, match.Index - kept).Append(await change(Made(match)));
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
// What is wrong with a pattern.
#InvalidPattern = (message = String)

// The pattern, after a check that it is one that is matched in time that is proportional to the length of the text, for
// a pattern that comes from outside the program, such as what a user searches for:
//
//     pattern = regex.checked(query)
//     arrays.filter(titles, (title) { regex.is_match(title, pattern) })
checked = (pattern : String) <- (fail : #Fail[#InvalidPattern]) -> String {
	problem(pattern)
	|> (#Some(message)) { fail.raise(#InvalidPattern(message = message)) }
	 & (#None()) { pattern }
}

// The matches of the pattern that do not overlap, from left to right, and at most 'limit' of them.
find_all = (text : String, pattern : String, limit : Int = 9223372036854775807) -> Array[#Match] {
	every(text, pattern, limit)
}

// The region also defines:
// find(text, pattern) - the first match of the pattern, if there is one.
// replace_with(text, pattern, change) - the text with each match replaced by what 'change' makes of it.
// is_match(text, pattern) - whether the pattern matches somewhere in the text.
// replace(text, pattern, replacement) - the text with each match replaced; '$1' is the first group.
// split(text, pattern) - the parts of the text between the matches.
// escape(text) - the pattern that matches the text itself.
