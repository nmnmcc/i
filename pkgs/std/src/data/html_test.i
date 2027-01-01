// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	(html) = std/data/html,
	std/testing,
)

(
	a_page_preserves_its_lines,
	a_page_can_fit_on_one_line,
)

@html(
	"page",
	"<p title=\"a\">",
	"\t{{ \"b\" }}",
	"</p>",
)

a_page_preserves_its_lines = () { testing.equal(page, "<p title=\"a\">\n\t{{ \"b\" }}\n</p>") }

@html("short", "<br>")

a_page_can_fit_on_one_line = () { testing.equal(short, "<br>") }
