// SPDX-License-Identifier: GPL-3.0-or-later

// Edits of 'i.toml' that leave all that they do not change as it is: its comments, its order, and its spacing.

(
	(csharp) = std/languages,
)

(
	set,
	remove,
	is_inline,
)

--- csharp pure
using System;
using System.Collections.Generic;
using System.Linq;
using Tomlyn.Parsing;
using Tomlyn.Syntax;

// The manifest 'text' with the dependency 'name' of [dependencies] as 'value', which is written in TOML.
public static string Set(string text, string name, string value)
{
    var document = SyntaxParser.Parse(text, "i.toml", true);
    var newline = text.Contains("\r\n") ? "\r\n" : "\n";
    var items = Items(Dependencies(document), name);
    var tables = TablesOf(document, name);
    // Where the dependency is one line of the table, only its value changes.
    if (items.Count == 1 && tables.Count == 0 && !items[0].Key.DotKeys.Any())
    {
        var old = items[0].Value.Span;
        return text.Substring(0, old.Start.Offset) + value + text.Substring(old.End.Offset + 1);
    }
    var without = Without(text, items.Cast<SyntaxNode>().Concat(tables).ToList());
    var line = Key(name) + " = " + value + newline;
    var table = Dependencies(SyntaxParser.Parse(without, "i.toml", true));
    if (table == null)
    {
        var separator = without.Length == 0 || EndsWithBlankLine(without) ? "" : without.EndsWith('\n') ? newline : newline + newline;
        return without + separator + "[dependencies]" + newline + line;
    }
    // After the last line of the table.
    var at = table.Span.End.Offset + 1;
    var before = without.Substring(0, at);
    if (!before.EndsWith('\n')) line = newline + line;
    return before + line + without.Substring(at);
}

// The manifest 'text' without the dependency 'name' of [dependencies].
public static string Remove(string text, string name)
{
    var document = SyntaxParser.Parse(text, "i.toml", true);
    return Without(text, Items(Dependencies(document), name).Cast<SyntaxNode>().Concat(TablesOf(document, name)).ToList());
}

// Whether 'dependencies' is written as a value of the manifest, which this module does not edit.
public static bool IsInline(string text) =>
    SyntaxParser.Parse(text, "i.toml", true).KeyValues.Any(pair => Parts(pair.Key)[0] == "dependencies");

static TableSyntaxBase Dependencies(DocumentSyntax document) =>
    document.Tables.FirstOrDefault(table => table is TableSyntax && Parts(table.Name).SequenceEqual(new[] { "dependencies" }));

// The lines of [dependencies] that say something of 'name', as 'name = ...' or 'name.git = ...'.
static List<KeyValueSyntax> Items(TableSyntaxBase table, string name) =>
    table == null ? new() : table.Items.Where(pair => Parts(pair.Key)[0] == name).ToList();

// The tables such as [dependencies.name].
static List<SyntaxNode> TablesOf(DocumentSyntax document, string name) =>
    document.Tables.Where(table =>
    {
        var parts = Parts(table.Name);
        return parts.Count >= 2 && parts[0] == "dependencies" && parts[1] == name;
    }).Cast<SyntaxNode>().ToList();

static List<string> Parts(KeySyntax key) =>
    new[] { Part(key.Key) }.Concat(key.DotKeys.Select(dot => Part(dot.Key))).ToList();

static string Part(BareKeyOrStringValueSyntax part) =>
    part is StringValueSyntax quoted ? quoted.Value : ((BareKeySyntax)part).Key.Text;

static bool EndsWithBlankLine(string text) => text.EndsWith("\n\n") || text.EndsWith("\n\r\n");

// The text without the nodes, and without a blank line that only a removed table stood after.
static string Without(string text, List<SyntaxNode> nodes)
{
    foreach (var node in nodes.OrderByDescending(node => node.Span.Start.Offset))
    {
        var before = text.Substring(0, node.Span.Start.Offset);
        var after = text.Substring(node.Span.End.Offset + 1);
        if (node is TableSyntaxBase && EndsWithBlankLine(before) && (after.Length == 0 || after[0] == '\n' || after[0] == '\r'))
            before = before.Substring(0, before.Length - (before.EndsWith("\r\n") ? 2 : 1));
        text = before + after;
    }
    return text;
}

// A bare key, or a quoted one where the name has characters that a bare key does not take.
static string Key(string name) =>
    name.All(c => char.IsAsciiLetterOrDigit(c) || c == '_' || c == '-') ? name : "\"" + name + "\"";

--- i
// The region defines:
// set(text, name, value) - the manifest with the dependency 'name' as 'value', which is TOML.
// remove(text, name) - the manifest without the dependency 'name'.
// is_inline(text) - whether 'dependencies' is a value, which cannot be edited here.
