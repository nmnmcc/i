// SPDX-License-Identifier: GPL-3.0-or-later

// Uses two languages that other modules of the project define, each as a function.

(
	(machine) = languages/machines,
	(template) = languages/text,
)

--- machine Door
Closed open   Open
Open   close  Closed
Closed lock   Locked
Locked unlock Closed

--- template letter(name : String, door : Door)
Dear {{ name }},

the door is {{ state(door) }}. It has {{ show(strings.length(state(door))) }} letters.

--- i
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
