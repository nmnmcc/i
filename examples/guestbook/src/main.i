// SPDX-License-Identifier: GPL-3.0-or-later

// A guestbook on the web. With the argument 'serve', it serves http://localhost:8080 and keeps everything in
// 'guestbook.db'; without it, it visits itself and shows what a browser would see.

(
	guestbook/browser,
	(#Visitor) = guestbook/site,
	std/http/sessions,
	std/http/sessions/database,
)

main = () <- (process : #Process) {
	arrays.get(process.arguments(), 0)
	|> (#Some("serve")) {
		sqlite.open("guestbook.db", () {
			// Without HTTPS, as here, the cookie cannot be one that a browser sends only over HTTPS.
			prepared(() {
				server.listen(sessions.handler(site.answer, @schemas.of[#Visitor](), secure = #False()), 8080)
			})
		})
	}
	 & (_) {
		sqlite.memory(() {
			prepared(() { http.fixed(sessions.handler(site.answer, @schemas.of[#Visitor]()), browser.visit) })
		})
	 }
}

// Runs 'body' with the database of the guestbook ready: the table of the messages, and the store of the sessions.
prepared = [A, N](body : () <- (..N, sessions.#SessionStore) -> A) <- (_ : #Sql) -> A {
	store = sql.or_panic(() {
		_ = sql.execute(
			"create table if not exists message (id integer primary key, author text not null, text text not null)",
		)
		database.store()
	})
	body() <- (store)
}
