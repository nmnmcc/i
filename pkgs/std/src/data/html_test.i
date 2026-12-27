// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	(html) = std/data/html,
	std/testing,
)

(
	a_page_is_the_text_of_its_region,
	a_page_can_have_no_region,
)

--- html page
<p title="a">
	{{ "b" }}
</p>
--- i

a_page_is_the_text_of_its_region = () { testing.equal(page, "<p title=\"a\">\n\t{{ \"b\" }}\n</p>") }

@html("short", "<br>")

a_page_can_have_no_region = () { testing.equal(short, "<br>") }
