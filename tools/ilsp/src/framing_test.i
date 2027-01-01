// SPDX-License-Identifier: GPL-3.0-or-later

// Every boundary between bytes can also be a boundary between reads.

(
	(cell) = compiler/tables,
	ilsp/framing,
)

(
	every_split,
	invalid_length,
	incomplete,
	invalid_utf8,
	length_in_bytes,
)

read = (chunks : Array[Bytes]) -> Array[String] {
	current = cell[Int](0)
	coroutines.collect((emit : (String) -> ()) {
		framing.consume(() {
			i = current.get()
			current.put(i + 1)
			options.default_value(arrays.get(chunks, i), bytes.empty())
		}, emit)
	})
}

every_split = () {
	header = "Content-Type: application/vscode-jsonrpc; charset=utf-8\r\ncOnTent-LeNgTh: 8\r\n\r\n"
	data = encoding.to_utf8(header <> "i日🌱" <> "Content-Length: 2\r\n\r\n{}")
	expected = arrays.of("i日🌱", "{}")
	arrays.each(arrays.range(1, bytes.length(data)), (k) {
		testing.equal(read(arrays.of(bytes.take(data, k), bytes.skip(data, k))), expected)
	})
	testing.equal(read(arrays.init(bytes.length(data), (i) { bytes.slice(data, i, 1) })), expected)
	testing.equal(read(arrays.of(data)), expected)
}

invalid_length = () {
	arrays.each(arrays.of("", "-2", "+2", "0", "2x", "2147483648", "2\r\nContent-Length: 2"), (value) {
		data = encoding.to_utf8("Content-Length: " <> value <> "\r\n\r\n{}")
		testing.equal(read(arrays.of(data)), arrays.of[String]())
	})
}

incomplete = () {
	arrays.each(arrays.of("Content-Length: 2", "Content-Length: 3\r\n\r\n{}", "\r\n{}"), (s) {
		testing.equal(read(arrays.of(encoding.to_utf8(s))), arrays.of[String]())
	})
}

invalid_utf8 = () {
	first = encoding.to_utf8("Content-Length: 1\r\n\r\n")
	last = encoding.to_utf8("Content-Length: 2\r\n\r\n{}")
	testing.equal(read(arrays.of(first, bytes.from_array(arrays.of(255)), last)), arrays.of("", "{}"))
}

length_in_bytes = () {
	result = console.capture("", () { framing.write("🌱") })
	testing.equal(result.output, "Content-Length: 6\r\n\r\n\"🌱\"")
}
