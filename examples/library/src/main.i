// SPDX-License-Identifier: GPL-3.0-or-later

// Runs the library on a database in memory, with a clock that the program moves, and visits it. With the argument
// 'serve', it serves the database of the file 'library.db' until it is interrupted.

(
	(add, enroll, give_back, late, lend, list) = library/contract,
	(#Book) = library/lending,
	(routes) = library/service,
	(prepare) = library/tables,
)

application = () <- (clock : #Clock, db : #Sql) {
	api.router(..routes(), api.described("Library", "1.0", ..routes()))
}

// Prints what a call returns, or the error that it raises.
shown = [A, E, N](what : String, attempt : () <- (..N, #Fail[E]) -> A, result : (A) -> String) {
	catch(attempt)
	|> (#Ok(value)) { print(what <> ": " <> result(value)) }
	 & (#Error(error)) { print(what <> ": " <> show(error)) }
}

visit = (base : String) <- (client : #Http, clock : #Clock) {
	number = (made : (id = Int)) -> String { show(made.id) }
	shown("add", () { api.call(add, base, (), (title = "Emma", author = "Jane Austen")) }, number)
	shown("add", () { api.call(add, base, (), (title = "Ulysses", author = "James Joyce")) }, number)
	shown("enroll", () { api.call(enroll, base, (), (name = "Ada")) }, number)
	shown("enroll", () { api.call(enroll, base, (), (name = "Grace")) }, number)

	// Many ask for the same book at once, and one of them gets it.
	got = tasks.map(arrays.range(0, 20), (request : Int) -> Int {
		catch(() { api.call(lend, base, (id = 2), (member = 1 + request % 2, days = 7)) })
		|> (#Ok(_)) { 1 }
		 & (#Error(_)) { 0 }
	}, 20)
	print("of 20 who asked for the second book, " <> show(arrays.sum(got)) <> " got it")

	due = (made : (due = String)) -> String { "due " <> made.due }
	done = (_ : ()) -> String { "done" }
	shown("lend 1 to 1", () { api.call(lend, base, (id = 1), (member = 1, days = 14)) }, due)
	shown("lend 1 to 2", () { api.call(lend, base, (id = 1), (member = 2, days = 14)) }, due)
	shown("lend 9 to 1", () { api.call(lend, base, (id = 9), (member = 1, days = 14)) }, due)
	shown("lend 1 to 9", () { api.call(lend, base, (id = 1), (member = 9, days = 14)) }, due)

	listed = (found : Array[#Book]) -> String {
		each = arrays.map(found, (book : #Book) -> String {
			borrower = book.borrower |> (#Some(who)) { "with " <> who } & (#None()) { "on the shelf" }
			book.title <> " (" <> borrower <> ")"
		})
		strings.join(each, ", ")
	}
	// Who got the second book depends on the order of the requests, so it is given back before the list is printed.
	shown("give 2 back", () { api.call(give_back, base, (id = 2), ()) }, done)
	shown("books", () { api.call(list, base, (), ()) }, listed)

	// Twenty days later.
	clock.sleep(time.days(20).milliseconds)
	names = (found : Array[(String, String)]) -> String {
		each = arrays.map(found, (entry : (String, String)) -> String { entry.0 <> " with " <> entry.1 })
		@if(arrays.is_empty(each), "none", strings.join(each, ", "))
	}
	shown("overdue", () { api.call(late, base, (), ()) }, names)
	shown("give 1 back", () { api.call(give_back, base, (id = 1), ()) }, done)
	shown("give 1 back again", () { api.call(give_back, base, (id = 1), ()) }, done)
	shown("overdue", () { api.call(late, base, (), ()) }, names)
}

demonstrate = () {
	// The first of March 2026.
	clock.fixed(1772323200000, () {
		sql.memory(() {
			prepare()
			server.serve(application(), (address : String) { http.online(() { visit(address) }) })
		})
	})
}

serve = (port : Int) {
	sql.open("library.db", () {
		prepare()
		server.listen(application(), port)
	})
}

main = () {
	arguments = process.arguments()
	arrays.get(arguments, 0)
	|> (#Some("serve")) {
		serve(arrays.get(arguments, 1) |> options.bind(strings.parse_int) |> options.default_value(8080))
	}
	 & (_) { demonstrate() }
}
