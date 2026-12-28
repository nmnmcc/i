// SPDX-License-Identifier: GPL-3.0-or-later

// What answers the browser. Signing in keeps the name of the visitor in a session, and the pages that change something
// answer with a redirect, so that loading the page again does not send the form again.

(
	(#Message) = guestbook/pages,
	(#Session) = std/http/sessions,
)

(
	#Visitor(..),
	answer,
)

// #Visitor is what a session keeps.
#Visitor = (name = String)

// answer answers a request of a browser: the page, or a form that signs in, writes a message, or signs out.
answer = (request : #Request) <- (session : #Session[#Visitor], _ : #Sql) -> #Response {
	visitor_name = () { options.map(session.get(), (visitor : #Visitor) -> String { visitor.name }) }
	// The value of a field of a form, which has to have one.
	field = (name : String) -> String {
		http.form_value(request, name)
		|> options.map(strings.trim)
		|> (#Some(value) ? value != "") { value }
		 & (_) { raise(http.text("Fill in '" <> name <> "'.", status = 400)) }
	}
	home = http.redirect("/", status = 303)
	(request.method, http.path(request))
	|> (("GET", "/")) { http.html(pages.page(visitor_name(), messages())) }
	 & (("POST", "/sign-in")) {
		session.start(#Visitor(name = field("name")))
		home
	 }
	 & (("POST", "/messages")) {
		author = visitor_name()
			|> (#Some(name)) { name }
			 & (#None()) { raise(http.text("Sign in first.", status = 403)) }
		write(#Message(author = author, text = field("text")))
		home
	 }
	 & (("POST", "/sign-out")) {
		session.end()
		home
	 }
	 & (_) { http.text("Not Found", status = 404) }
}

messages = () <- (_ : #Sql) -> Array[#Message] {
	sql.or_panic(() { sql.all(@schemas.of[#Message](), "select author, text from message order by id") })
}

write = (message : #Message) <- (_ : #Sql) {
	_ = sql.or_panic(() {
		sql.execute("insert into message (author, text) values (?, ?)", message.author, message.text)
	})
	()
}
