// SPDX-License-Identifier: GPL-3.0-or-later

(
	(print_error) = std/system/console,
)

main = () <- (console : #Console) {
	print(show(tasks.timeout(time.milliseconds(50), console.read_line)))
	print(show(tasks.timeout(time.milliseconds(50), console.read_all)))
	print_error("asking")
	print(show(console.read_line()))
	print(show(console.read_line()))
	print(show(console.read_all()))
	print(show(console.read_line()))
	print(show(console.read_all()))
}
