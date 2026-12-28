// SPDX-License-Identifier: GPL-3.0-or-later

// Visits the guestbook as a browser would, and shows what comes back: it keeps the cookie of the session, sends the
// forms, and loads the page.

(
	(#Http) = std/http,
)

(
	visit,
)

visit = () <- (client : #Http) {
	_ = states.run("", () <- (cookie : #State[String]) {
		// Loads a page or sends a form, and keeps the cookie that comes back.
		send = (method : String, path : String, form : String = "") {
			headers = arrays.of(("Content-Type", "application/x-www-form-urlencoded"), ("Cookie", cookie.get()))
			response = client.send(http.request(method, "http://guestbook" <> path, form, headers))
			arrays.each(http.header_values(response, "Set-Cookie"), (line : String) {
				cookie.put(arrays.at(strings.split(line, ";"), 0))
			})
			said = @if(response.status >= 400, " " <> http.body_text(response), "")
			print(method <> " " <> path <> " " <> form <> " -> " <> show(response.status) <> said)
			response
		}
		_ = send("POST", "/messages", "text=Hello")
		_ = send("POST", "/sign-in", "name=Ada")
		_ = send("POST", "/messages", "text=Hello%2C+%3Cworld%3E%21")
		_ = send("POST", "/sign-out")
		page = send("GET", "/")
		arrays.each(strings.lines(http.body_text(page)), (line : String) {
			@if(strings.starts_with(line, "<li>") || strings.starts_with(line, "<form"), print("  " <> line), ())
		})
		_ = send("POST", "/messages", "text=Again")
		()
	})
	()
}
