// SPDX-License-Identifier: GPL-3.0-or-later

// The page of the guestbook. What visitors write is escaped, so that it is text on the page and never a part of it.

(
	#Message(..),
	page,
)

// A #Message is what a visitor has written, under their name.
#Message = (author = String, text = String)

@html(
	"message_forms",
	"<form method=post action=/messages><input name=text required><button>Write</button></form>",
	"<form method=post action=/sign-out><button>Sign out</button></form>",
)

@html("sign_in_form", "<form method=post action=/sign-in><input name=name required><button>Sign in</button></form>")

// page returns the page with the messages. A visitor who is signed in gets the forms that write a message and sign out,
// and anyone else the form that signs in.
page = (visitor : Option[String], messages : Array[#Message]) -> String {
	items = arrays.map(messages, (message : #Message) -> String {
		"<li><b>" <> encoding.to_html(message.author) <> "</b>: " <> encoding.to_html(message.text) <> "</li>"
	})
	forms = visitor
		|> (#Some(name)) { "<p>You are " <> encoding.to_html(name) <> ".</p>\n" <> message_forms }
		 & (#None()) { sign_in_form }
	"<!DOCTYPE html>\n<title>Guestbook</title>\n<ul>\n" <> strings.join(items, "\n") <> "\n</ul>\n" <> forms <> "\n"
}
