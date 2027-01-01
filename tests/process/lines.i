// SPDX-License-Identifier: GPL-3.0-or-later

(
	std/data/strings,
)

main = () <- (console : #Console) {
	print(show(console.read_line() |> (#Some(line)) { strings.length(line) } & (#None()) { -1 }))
	print(show(console.read_line()))
}
