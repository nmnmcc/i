// SPDX-License-Identifier: GPL-3.0-or-later

// Print the observations that the two front ends must agree on. Keep file paths out of the comparison.

(
	compiler/tokens,
)

row = (token : tokens.#Token) -> String {
	token.kind <> " " <> show(token.at.line) <> " " <> show(token.at.column) <> " " <> show(token.close) <> " " <> token.text
}

main = () <- (process : #Process, files : #Files) {
	args = process.arguments()
	mode = arrays.at(args, 0)
	arrays.each(arrays.skip(args, 1), (path) {
		text = files.read(path)
		result = catch(() {
			mode
			|> ("layout") { tokens.written(0, text) }
			 & ("partial") { tokens.partial(0, text) }
			 & (_) { tokens.scan(0, text) }
		})
		result
		|> (#Ok(items)) {
			@if(mode == "count", print(show(arrays.length(items))), print(strings.join(arrays.map(items, row), "\n")))
		}
		 & (#Error(fault)) {
			at = options.or_panic(fault.at)
			print(fault.rule <> " " <> show(at.line) <> " " <> show(at.column) <> " " <> fault.message)
		 }
	})
}
