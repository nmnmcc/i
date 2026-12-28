// SPDX-License-Identifier: GPL-3.0-or-later

// Reads the records of a lending library, reports what is out and what is late, and says what is wrong with records
// that are not valid.

(
	catalog/input,
	catalog/model,
	catalog/report,
)

main = () {
	today = time.instant(2026, 12, 24) |> options.or_panic
	clock.virtual(today.milliseconds, () {
		summarize(input.valid)
		summarize(input.broken)
		print(json.stringify(schemas.json_schema(model.library), indent = "  "))
	})
}

// summarize prints the report of one set of records, or why there is none.
summarize = (records : String) {
	catch(() {
		entries = report.entries(schemas.parse(model.library, records))
		print(schemas.stringify(report.document, entries, indent = "  "))
		arrays.each(report.fines(entries), ((name, cents)) {
			print(name <> " owes " <> money(cents))
		})
	})
	|> (#Ok(_)) { () }
	 & (#Error(schemas.#Invalid(issues))) { print(schemas.report(issues)) }
	 & (#Error(report.#Unknown(what, key))) { print("There is no " <> what <> " " <> key <> ".") }
	 & (#Error(json.#InvalidJson(message, line, ..))) { print("Line " <> show(line) <> ": " <> message) }
}

// money returns an amount of cents as it is written, such as "5.00".
money = (cents : Int) -> String { show(cents / 100) <> "." <> strings.pad_start(show(cents % 100), 2, "0") }
