// SPDX-License-Identifier: GPL-3.0-or-later

// Two macros define a state machine and a function that writes a letter.

(
	(machine) = languages/machines,
	(template) = languages/text,
)

@machine(
	"Door",
	"Closed open   Open",
	"Open   close  Closed",
	"Closed lock   Locked",
	"Locked unlock Closed",
)

@template(
	"letter(name : String, door : Door)",
	"Dear {{ name }},",
	"",
	"the door is {{ state(door) }}. It has {{ show(strings.length(state(door))) }} letters.",
	"",
)

// state returns the word for the state of a door.
state : (Door) -> String =
	  (#Open()) { "open" }
	& (#Closed()) { "closed" }
	& (#Locked()) { "locked" }

main = () {
	door = #Closed()
		|> lock
		|> unlock
		|> open
	print(letter("Ada", door))
	// 'open(#Locked())' does not compile: a door that is locked cannot be opened.
	print(show(lock(close(door))))
}
