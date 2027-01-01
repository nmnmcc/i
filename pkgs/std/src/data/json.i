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

read : (String, Json, (Array[String], Array[Json]) -> Json, (String, Int, Int) <- (#Fail[#InvalidJson]) -> Never) <- (#Fail[#InvalidJson]) -> Json =
	@extern("i_p_json_read", pure = #True())

quote : (String) -> String = @extern("i_p_json_quote", pure = #True())
float_text : (Float) -> String = @extern("i_p_json_float", pure = #True())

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
		#Null(),
		(names : Array[String], values : Array[Json]) -> Json { maps.from_array(arrays.zip(names, values)) },
		(message : String, line : Int, column : Int) -> Never {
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
