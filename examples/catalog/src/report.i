// SPDX-License-Identifier: GPL-3.0-or-later

// What the loans of a library come to: what is out, what is late, and what the late returns cost.

(
	(#Book, #Library, #Loan, #Member) = catalog/model,
	std/time,
)

(
	#Unknown(..),
	#Entry(..),
	#Returned(..),
	#Out(..),
	#Overdue(..),
	entries,
	fines,
	document,
)

// A loan that names a book or a member that the library does not have.
#Unknown = (what = String, key = String)

#Returned = (late = Int)
#Out = (due = time.#Instant)
#Overdue = (due = time.#Instant, days = Int)

Status = #Returned | #Out | #Overdue

#Entry = (member = String, title = String, status = Status)

status_schema = @schema.of(
	#Returned(late = schema.int),
	#Out(due = time.schema),
	#Overdue(due = time.schema, days = schema.int),
)

document = schema.array(@schema.of(#Entry(member = schema.string, title = schema.string, status = status_schema)))

// The loans with the names of their members and books, as they stand today.
entries = (library : #Library) <- (clock : #Clock, fail : #Fail[#Unknown]) -> Array[#Entry] {
	books = maps.of_array(arrays.map(library.books, (book : #Book) { (book.isbn, book.title) }))
	members = maps.of_array(arrays.map(library.members, (member : #Member) { (member.id, member.name) }))
	today = time.now()
	arrays.map(library.loans, (loan : #Loan) -> #Entry {
		#Entry(
			member = maps.get(members, loan.member) |> required("member", show(loan.member)),
			title  = maps.get(books, loan.isbn) |> required("book", loan.isbn),
			status = status(loan, today),
		)
	})
}

// What each member owes, in cents, for the days that their loans are late.
fines = (entries : Array[#Entry], per_day : Int = 25) -> Array[(String, Int)] {
	late = arrays.map(entries, (entry : #Entry) -> (String, Int) { (entry.member, days_late(entry.status) * per_day) })
	totals = arrays.fold(
		late,
		maps.empty(),
		(totals : #Map[String, Int], fine : (String, Int)) -> #Map[String, Int] {
			maps.insert(totals, fine.0, maps.get_or(totals, fine.0, 0) + fine.1)
		},
	)
	maps.to_array(totals) |> arrays.filter((fine : (String, Int)) { fine.1 > 0 })
}

required = (found : Option[String], what : String, key : String) -> String {
	found |> (#Some(value)) { value } & (#None()) { raise(#Unknown(what = what, key = key)) }
}

status = (loan : #Loan, today : time.#Instant) -> Status {
	due = time.add(loan.lent, time.days(loan.days))
	loan.returned
	|> (#Some(returned)) { #Returned(late = days_after(due, returned)) }
	 & (#None()) {
		late = days_after(due, today)
		@if(late == 0, #Out(due = due), #Overdue(due = due, days = late))
	 }
}

// The days that have begun since the due instant.
days_after = (due : time.#Instant, moment : time.#Instant) -> Int {
	passed = time.between(due, moment).milliseconds
	day = time.days(1).milliseconds
	@if(passed <= 0, 0, { passed + day - 1 } / day)
}

days_late : (Status) -> Int =
	  (#Returned(late)) { late }
	& (#Out(..)) { 0 }
	& (#Overdue(days, ..)) { days }
