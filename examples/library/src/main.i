// SPDX-License-Identifier: GPL-3.0-or-later

// Runs the library on a database in memory, with a clock that the program moves, and visits it. With the argument
// 'serve', it serves the database of the file 'library.db' until it is interrupted.

(
	library/contract,
	library/lending,
	library/reminders,
	library/service,
	library/tables,
)

application = () { api.described("Library", "1.0", service.handlers(), contract.endpoints) }

// Prints what a call returns, or the error that it raises.
print_result = [A, E, N](what : String, attempt : () <- (..N, #Fail[E]) -> A, describe : (A) -> String) {
	catch(attempt)
	|> (#Ok(value)) { print(what <> ": " <> describe(value)) }
	 & (#Error(error)) { print(what <> ": " <> show(error)) }
}

visit = () <- (clock : #Clock) {
	describe_id = (created : (id = Int)) -> String { show(created.id) }
	print_result("add", () { rpc.call(contract.add_book, (title = "Emma", author = "Jane Austen")) }, describe_id)
	print_result("add", () { rpc.call(contract.add_book, (title = "Ulysses", author = "James Joyce")) }, describe_id)
	print_result("enroll", () { rpc.call(contract.enroll, (name = "Ada")) }, describe_id)
	print_result("enroll", () { rpc.call(contract.enroll, (name = "Grace")) }, describe_id)

	// Many ask for the same book at once, and one of them gets it.
	successes = tasks.map(arrays.range(0, 20), (request : Int) -> Int {
		catch(() { rpc.call(contract.lend_book, (id = 2, member = 1 + request % 2, days = 7)) })
		|> (#Ok(_)) { 1 }
		 & (#Error(lending.#Lent(..))) { 0 }
		 & (#Error(other)) { raise(other) }
	}, concurrency = 20)
	print("of 20 who asked for the second book, " <> show(arrays.sum(successes)) <> " got it")

	describe_due = (loan : (due = String)) -> String { "due " <> loan.due }
	describe_done = (_ : ()) -> String { "done" }
	lend = (book : Int, member : Int) { rpc.call(contract.lend_book, (id = book, member = member, days = 14)) }
	print_result("lend 1 to 1", () { lend(1, 1) }, describe_due)
	print_result("lend 1 to 2", () { lend(1, 2) }, describe_due)
	print_result("lend 9 to 1", () { lend(9, 1) }, describe_due)
	print_result("lend 1 to 9", () { lend(1, 9) }, describe_due)

	describe_books = (books : Array[lending.#Book]) -> String {
		titles = arrays.map(books, (book) -> String {
			borrower = book.borrower |> (#Some(who)) { "with " <> who } & (#None()) { "on the shelf" }
			book.title <> " (" <> borrower <> ")"
		})
		strings.join(titles, ", ")
	}
	// Who got the second book depends on the order of the requests, so it is given back before the list is printed.
	print_result("give 2 back", () { rpc.call(contract.return_book, (id = 2)) }, describe_done)
	print_result("books", () { rpc.call(contract.list_books, ()) }, describe_books)

	// Twenty days later.
	clock.sleep(time.days(20).milliseconds)
	describe_overdue = (loans : Array[lending.#Overdue]) -> String {
		entries = arrays.map(loans, (loan) -> String { loan.title <> " with " <> loan.member })
		@if(arrays.is_empty(entries), "none", strings.join(entries, ", "))
	}
	print_result("overdue", () { rpc.call(contract.list_overdue, ()) }, describe_overdue)
	print_result("give 1 back", () { rpc.call(contract.return_book, (id = 1)) }, describe_done)
	print_result("give 1 back again", () { rpc.call(contract.return_book, (id = 1)) }, describe_done)
	print_result("overdue", () { rpc.call(contract.list_overdue, ()) }, describe_overdue)
}

demonstrate = () {
	start = time.instant(2026, 3, 1) |> options.or_panic
	clock.virtual(start.milliseconds, () {
		sqlite.memory(() {
			tables.prepare()
			reminders.prepare()
			scopes.run(() {
				// The clock moves over whole days, so the worker looks for jobs once an hour.
				_ = tasks.start(() { reminders.run(poll = time.hours(1)) })
				server.serve(application(), (address : String) {
					http.live(() { visit() <- (api.client(address, contract.endpoints)) })
				})
			})
		})
	})
}

serve = (port : Int) {
	sqlite.open("library.db", () {
		tables.prepare()
		reminders.prepare()
		_ = tasks.both(() { reminders.run() }, () { server.listen(application(), port) })
		()
	})
}

main = () <- (process : #Process) {
	arguments = process.arguments()
	arrays.get(arguments, 0)
	|> (#Some("serve")) {
		port = arrays.get(arguments, 1) |> options.flat_map(strings.parse_int)
		serve(options.default_value(port, 8080))
	}
	 & (_) { demonstrate() }
}
