// SPDX-License-Identifier: GPL-3.0-or-later

// What the program reads. A real program would read it from a file or receive it in a request.

(
	valid,
	broken,
)

// valid are records that the schema accepts.
valid = strings.join(
	arrays.of(
		"{\"books\": [",
		"  {\"isbn\": \"978-0131103627\", \"title\": \"The C Programming Language\",",
		"   \"authors\": [\"Kernighan\", \"Ritchie\"], \"year\": 1988},",
		"  {\"isbn\": \"978-0201896831\", \"title\": \"The Art of Computer Programming\", \"authors\": [\"Knuth\"]}",
		"],",
		"\"members\": [",
		"  {\"id\": 1, \"name\": \"Ada\", \"email\": \"ada@example.org\"},",
		"  {\"id\": 2, \"name\": \"Grace\", \"email\": \"grace@example.org\"}",
		"],",
		"\"loans\": [",
		"  {\"member\": 1, \"isbn\": \"978-0131103627\", \"lent\": \"2026-11-02T10:00:00Z\",",
		"   \"returned\": \"2026-11-20T09:00:00Z\"},",
		"  {\"member\": 1, \"isbn\": \"978-0201896831\", \"lent\": \"2026-12-01\", \"days\": 7},",
		"  {\"member\": 2, \"isbn\": \"978-0201896831\", \"lent\": \"2026-12-20T16:30:00+01:00\"}",
		"]}",
	),
	"\n",
)

// broken are records with a mistake in almost every value.
broken = strings.join(
	arrays.of(
		"{\"books\": [{\"isbn\": \"0131103628\", \"title\": \"\", \"authors\": []}],",
		"\"members\": [{\"id\": 0, \"name\": \"Alan\", \"email\": \"alan\"}],",
		"\"loans\": [{\"member\": \"one\", \"isbn\": \"978-0131103627\", \"lent\": \"yesterday\", \"days\": 0}]}",
	),
	"\n",
)
