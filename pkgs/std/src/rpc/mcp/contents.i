// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What tools, resources, and prompts of the Model Context Protocol answer with when a text or a record is not enough. A
// procedure whose output is 'content', 'message', or an array of them says that itself, and every protocol can carry
// it.
//
// Not for other packages: import 'std/rpc/mcp', which exports what is meant for others.

(
	(#Map) = std/collections/maps,
	(if) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	(Json) = std/data/json,
	std/data/schemas,
	(#None, #Some, Option) = std/options,
)

(
	#Text(..),
	#Image(..),
	#Audio(..),
	#Link(..),
	#File(..),
	#Blob(..),
	Content,
	#Message(..),
	content,
	message,
	write,
	written_resource,
	read,
)

// A #Text is a text, as a block of an answer.
#Text = (text = String)

// An #Image is an image. 'media_type' is one such as "image/png".
#Image = (data = Bytes, media_type = String)

// #Audio is a recording of sound.
#Audio = (data = Bytes, media_type = String)

// A #Link is a resource that the reader can fetch if it wants to, with what is known of it.
#Link = (uri = String, name = String, description = Option[String], media_type = Option[String])

// A #File is a resource itself that is a text.
#File = (uri = String, text = String, media_type = String)

// A #Blob is a resource itself that is bytes.
#Blob = (uri = String, data = Bytes, media_type = String)

// Content is a block of what an answer consists of.
Content = #Text | #Image | #Audio | #Link | #File | #Blob

// content is the schema of 'Content'.
content = schemas.named(
	@schemas.of(
		#Text(text = schemas.string),
		#Image(data = schemas.bytes, media_type = schemas.string),
		#Audio(data = schemas.bytes, media_type = schemas.string),
		#Link(
			uri         = schemas.string,
			name        = schemas.string,
			description = schemas.optional(schemas.string),
			media_type  = schemas.optional(schemas.string),
		),
		#File(uri = schemas.string, text = schemas.string, media_type = schemas.string),
		#Blob(uri = schemas.string, data = schemas.bytes, media_type = schemas.string),
	),
	"Content",
	identity = "std/rpc/mcp.Content",
)

// A #Message is what someone says in a conversation, of which a prompt is the beginning.
#Message = (role = "user" | "assistant", content = Content)

// message is the schema of a '#Message'.
message = schemas.named(
	@schemas.of(#Message(role = schemas.one_of("user", "assistant"), content = content)),
	"Message",
	identity = "std/rpc/mcp.Message",
)

// write returns a block as the protocol writes it.
write : (Content) -> Json =
	  (#Text(text)) { json.object(type = "text", text = text) }
	& (#Image(data, media_type)) {
		json.object(("type", "image"), ("data", encoding.to_base64(data)), ("mimeType", media_type))
	}
	& (#Audio(data, media_type)) {
		json.object(("type", "audio"), ("data", encoding.to_base64(data)), ("mimeType", media_type))
	}
	& (#Link(uri, name, description, media_type)) {
		json.object(type = "resource_link", uri = uri, name = name)
		|> with_known("description", description)
		|> with_known("mimeType", media_type)
	}
	& (resource : #File | #Blob) { json.object(type = "resource", resource = written_resource(resource)) }

// written_resource returns a resource itself as the protocol writes it.
written_resource : (#File | #Blob) -> Json =
	  (#File(uri, text, media_type)) { json.object(uri = uri, text = text) |> with_text("mimeType", media_type) }
	& (#Blob(uri, data, media_type)) {
		json.object(uri = uri, blob = encoding.to_base64(data)) |> with_text("mimeType", media_type)
	}

// with_text returns the members with one more, unless its text is empty.
with_text = (members : #Map[String, Json], name : String, text : String) -> #Map[String, Json] {
	@if(text == "", members, maps.insert(members, name, text))
}

// with_known returns the members with one more, if there is a text for it.
with_known = (members : #Map[String, Json], name : String, text : Option[String]) -> #Map[String, Json] {
	text |> (#Some(known)) { maps.insert(members, name, known) } & (#None()) { members }
}

// read returns the block that the protocol wrote, and '#None' for a kind that is not known here. A resource by itself,
// as in an answer to 'resources/read', is a '#File' or a '#Blob'.
read = (value : Json) -> Option[Content] {
	known = (name : String) -> Option[String] {
		json.get(value, name) |> (#Some(member : String)) { #Some(member) } & (_) { #None() }
	}
	text = (name : String) -> String { known(name) |> options.default_value("") }
	bytes_in = (name : String) -> Bytes { encoding.from_base64(text(name)) |> options.default_value(bytes.empty()) }
	text("type")
	|> ("text") { #Some(#Text(text = text("text"))) }
	 & ("image") { #Some(#Image(data = bytes_in("data"), media_type = text("mimeType"))) }
	 & ("audio") { #Some(#Audio(data = bytes_in("data"), media_type = text("mimeType"))) }
	 & ("resource_link") {
		description = known("description")
		#Some(#Link(uri = text("uri"), name = text("name"), description = description, media_type = known("mimeType")))
	 }
	 & ("resource") { options.flat_map(json.get(value, "resource"), read) }
	 & ("") {
		@if(
			options.is_some(json.get(value, "blob")),
			#Some(#Blob(uri = text("uri"), data = bytes_in("blob"), media_type = text("mimeType"))),
			#Some(#File(uri = text("uri"), text = text("text"), media_type = text("mimeType"))),
		)
	 }
	 & (_) { #None() }
}
