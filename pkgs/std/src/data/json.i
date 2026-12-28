// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// JSON. A JSON value is an ordinary value of i: there are no wrappers around strings, numbers, or arrays, so a
// pattern such as '(name : String)' tells them apart. To turn JSON into the values of a program and back, and to check
// it on the way, describe the data once with 'std/data/schemas'.
//
//     name = json.get(json.parse("{\"name\": \"Ada\"}"), "name") // #Some("Ada")
//     text = json.stringify(json.object(born = 1815))            // "{\"born\":1815}"

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if, show) = std/core,
	std/data/strings,
	(raise) = std/failures,
	(csharp) = std/languages,
	(#None, Option) = std/options,
)

(
	Json,
	#Null(..),
	#InvalidJson(..),
	parse,
	stringify,
	object,
	get,
	kind,
)

--- csharp pure
using System;
using System.Collections.Immutable;
using System.Globalization;
using System.Linq;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

public static R Read<R>(
    string text,
    Func<R> nothing,
    Func<bool, R> boolean,
    Func<long, R> integer,
    Func<double, R> number,
    Func<string, R> word,
    Func<ImmutableArray<R>, R> array,
    Func<string[], ImmutableArray<R>, R> members,
    Func<string, long, long, R> failed)
{
    var data = Encoding.UTF8.GetBytes(text);
    try
    {
        using var document = JsonDocument.Parse(data, new JsonDocumentOptions { MaxDepth = 512 });
        return Value(document.RootElement);
    }
    catch (JsonException error)
    {
        // The message repeats the place, which is reported separately.
        var place = error.Message.IndexOf(" LineNumber: ", StringComparison.Ordinal);
        var message = place < 0 ? error.Message : error.Message.Substring(0, place);
        // .NET counts bytes.
        var line = error.LineNumber ?? 0;
        var start = 0;
        for (var before = 0L; before < line; before++) start += data.AsSpan(start).IndexOf((byte)'\n') + 1;
        return failed(message, line + 1, Encoding.UTF8.GetCharCount(data, start, (int)(error.BytePositionInLine ?? 0)) + 1);
    }

    JsonException Refused(string message, ReadOnlySpan<byte> part)
    {
        var before = data.AsSpan(0, (int)Unsafe.ByteOffset(ref data[0], ref MemoryMarshal.GetReference(part)));
        return new JsonException(message, null, before.Count((byte)'\n'), before.Length - (before.LastIndexOf((byte)'\n') + 1));
    }

    // A string can write half of a surrogate pair, which no text has. These take no lambda, which every string would
    // allocate.
    string Text(JsonElement element)
    {
        try
        {
            return element.GetString()!;
        }
        catch (InvalidOperationException)
        {
            throw Refused("The string is not valid text.", JsonMarshal.GetRawUtf8Value(element));
        }
    }

    string Name(JsonProperty property)
    {
        try
        {
            return property.Name;
        }
        catch (InvalidOperationException)
        {
            throw Refused("The string is not valid text.", JsonMarshal.GetRawUtf8PropertyName(property));
        }
    }

    R Value(JsonElement element)
    {
        switch (element.ValueKind)
        {
            case JsonValueKind.Null:
                return nothing();
            case JsonValueKind.True:
                return boolean(true);
            case JsonValueKind.False:
                return boolean(false);
            case JsonValueKind.String:
                return word(Text(element));
            case JsonValueKind.Number:
                // A number without a fraction or an exponent is an integer, if it fits in 64 bits.
                if (JsonMarshal.GetRawUtf8Value(element).IndexOfAny((byte)'.', (byte)'e', (byte)'E') < 0
                    && element.TryGetInt64(out var whole))
                    return integer(whole);
                var real = element.GetDouble();
                if (!double.IsFinite(real)) throw Refused("The number is outside the range of Float.", JsonMarshal.GetRawUtf8Value(element));
                return number(real);
            case JsonValueKind.Array:
            {
                var items = new R[element.GetArrayLength()];
                var at = 0;
                foreach (var item in element.EnumerateArray()) items[at++] = Value(item);
                return array(ImmutableCollectionsMarshal.AsImmutableArray(items));
            }
            default:
            {
                var names = new string[element.GetPropertyCount()];
                var values = new R[names.Length];
                var at = 0;
                foreach (var property in element.EnumerateObject())
                {
                    names[at] = Name(property);
                    values[at++] = Value(property.Value);
                }
                return members(names, ImmutableCollectionsMarshal.AsImmutableArray(values));
            }
        }
    }
}

public static string Quote(string text)
{
    var encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping;
    if (!text.AsSpan().ContainsAnyInRange('\uD800', '\uDFFF')) return "\"" + encoder.Encode(text) + "\"";
    // The encoder would write a character that takes a surrogate pair as two escapes.
    var result = new StringBuilder("\"");
    foreach (var rune in text.EnumerateRunes()) result.Append(rune.IsBmp ? encoder.Encode(rune.ToString()) : rune.ToString());
    return result.Append('"').ToString();
}

public static string FloatText(double value)
{
    if (!double.IsFinite(value))
        throw new InvalidOperationException($"json.stringify: JSON has no {value.ToString(CultureInfo.InvariantCulture)}.");
    var text = value.ToString("R", CultureInfo.InvariantCulture);
    // The fraction keeps the number a Float when it is read back.
    return text.Contains('.') || text.Contains('E') ? text : text + ".0";
}

--- i
// Json is a value of JSON. The value of an object is a map, so '==' compares objects by their members, whatever their
// order.
Json = #Null | Bool | Int | Float | String | Array[Json] | #Map[String, Json]

#Null = ()

// An #InvalidJson says that a text is not JSON, and where it stops being JSON. 'line' and 'column' count from 1.
#InvalidJson = (message = String, line = Int, column = Int)

// parse returns the value that a text holds. A later member of an object replaces an earlier one with the same name. It
// raises '#InvalidJson' for a text that is not JSON, or that nests more than 512 arrays and objects.
parse = (text : String) <- (_ : #Fail[#InvalidJson]) -> Json {
	read(
		text,
		() -> Json { #Null() },
		(value : Bool) -> Json { value },
		(value : Int) -> Json { value },
		(value : Float) -> Json { value },
		(value : String) -> Json { value },
		(items : Array[Json]) -> Json { items },
		(names : Array[String], values : Array[Json]) -> Json { maps.from_array(arrays.zip(names, values)) },
		(message : String, line : Int, column : Int) -> Json {
			raise(#InvalidJson(message = message, line = line, column = column))
		},
	)
}

// stringify returns the text of a value. With an 'indent', such as two spaces, each member and element is on a line of
// its own. The members of an object are written in the order of their names. It stops the program for a 'Float' that is
// not a number or is infinite, which JSON does not have.
stringify = (value : Json, indent : String = "") -> String { render(value, indent, margin = "") }

// object returns an object with these members, such as 'json.object(name = "Ada", born = 1815)'. A member whose name is
// not a label of i, or is computed, is a pair, as in 'json.object(("Content-Type", "text/html"), size = 3)'.
object = (..members : (String, Json), .. = named : Json) -> #Map[String, Json] {
	maps.union(maps.from_array(arrays.of(..members)), maps.of(..named))
}

// get returns the member of an object, or '#None' if the value is not an object that has it.
get = (value : Json, name : String) -> Option[Json] {
	value
	|> (members : #Map[String, Json]) { maps.get(members, name) }
	 & (_) { #None() }
}

// kind returns what a value is, such as "a number" or "an object", for a message about it.
kind : (Json) -> String =
	  (#Null()) { "null" }
	& (_ : Bool) { "a boolean" }
	& (_ : Int) { "an integer" }
	& (_ : Float) { "a number" }
	& (_ : String) { "a string" }
	& (_ : Array[Json]) { "an array" }
	& (_ : #Map[String, Json]) { "an object" }

render = (value : Json, indent : String, margin : String) -> String {
	value
	|> (#Null()) { "null" }
	 & (#True()) { "true" }
	 & (#False()) { "false" }
	 & (number : Int) { show(number) }
	 & (number : Float) { float_text(number) }
	 & (text : String) { quote(text) }
	 & (items : Array[Json]) {
		deeper = margin <> indent
		written = arrays.map(items, (item : Json) -> String { render(item, indent, deeper) })
		enclose("[", "]", written, indent, margin)
	 }
	 & (members : #Map[String, Json]) {
		deeper = margin <> indent
		colon = @if(indent == "", ":", ": ")
		written = arrays.map(maps.to_array(members), (member : (String, Json)) -> String {
			quote(member.0) <> colon <> render(member.1, indent, deeper)
		})
		enclose("{", "}", written, indent, margin)
	 }
}

enclose = (open : String, close : String, items : Array[String], indent : String, margin : String) -> String {
	line = @if(indent == "", "", "\n" <> margin <> indent)
	last = @if(indent == "", "", "\n" <> margin)
	@if(arrays.is_empty(items), open <> close, open <> line <> strings.join(items, "," <> line) <> last <> close)
}
