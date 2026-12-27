// SPDX-License-Identifier: GPL-3.0-or-later

// Reads the records of a lending library, reports what is out and what is late, and says what is wrong with records
// that are not valid.

(
	catalog/input,
	catalog/model,
	catalog/report,
	std/system/time,
)

main = () {
	today = time.instant(2026, 12, 24) |> options.get
	clock.virtual(today.milliseconds, () {
		summarize(input.valid)
		summarize(input.broken)
		print(json.stringify(schema.json_schema(model.library), indent = "  "))
	})
}

// Prints the report of one set of records, or why there is none.
summarize = (records : String) {
	catch(() {
		entries = report.entries(schema.parse(model.library, records))
		print(schema.stringify(report.document, entries, indent = "  "))
		arrays.each(report.fines(entries), ((name, cents)) {
			print(name <> " owes " <> money(cents))
		})
	})
	|> (#Ok(_)) { () }
	 & (#Error(schema.#Invalid(issues))) { print(schema.report(issues)) }
	 & (#Error(report.#Unknown(what, key))) { print("There is no " <> what <> " " <> key <> ".") }
	 & (#Error(json.#BadJson(message, line, ..))) { print("Line " <> show(line) <> ": " <> message) }
}

money = (cents : Int) -> String { show(cents / 100) <> "." <> strings.pad_start(show(cents % 100), 2, "0") }
