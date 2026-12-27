// SPDX-License-Identifier: GPL-3.0-or-later

// The page of the guestbook. What visitors write is escaped, so that it is text on the page and never a part of it.

(
	std/data/encoding,
)

(
	#Message(..),
	page,
)

#Message = (author = String, text = String)

page = (visitor : Option[String], messages : Array[#Message]) -> String {
	list = arrays.map(messages, (message : #Message) -> String {
		"<li><b>" <> encoding.to_html(message.author) <> "</b>: " <> encoding.to_html(message.text) <> "</li>"
	})
	forms = visitor
		|> (#Some(name)) {
			"<p>You are " <> encoding.to_html(name) <> ".</p>\n"
				<> "<form method=post action=/messages><input name=text required><button>Write</button></form>\n"
				<> "<form method=post action=/sign-out><button>Sign out</button></form>"
		}
		 & (#None()) { "<form method=post action=/sign-in><input name=name required><button>Sign in</button></form>" }
	"<!DOCTYPE html>\n<title>Guestbook</title>\n<ul>\n" <> strings.join(list, "\n") <> "\n</ul>\n" <> forms <> "\n"
}
