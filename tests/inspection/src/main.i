// SPDX-License-Identifier: GPL-3.0-or-later

// Run repository checks that need the compiler or the editor as a library.

(
	inspection/assertions,
	inspection/index,
	inspection/style,
)

main = () <- (process : #Process) -> Int {
	args = process.arguments()
	arrays.first(args)
	|> (#Some("index")) { index.run(arrays.skip(args, 1)) }
	 & (#Some("style")) { style.run() }
	 & (#Some("types") ? arrays.length(args) >= 4 && arrays.length(args) % 2 == 0) {
		assertions.run(arrays.at(args, 1), arrays.skip(args, 2))
	 }
	 & (_) {
		console.print_error("Usage: inspection index PROJECT... | style | types FILE NAME TYPE ...")
		1
	 }
}
