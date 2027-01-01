// SPDX-License-Identifier: GPL-3.0-or-later

// LSP counts bytes on the wire. Do not decode a partial UTF-8 sequence
// or wait for the next header before delivering a message.

(
	read,
	consume,
	write,
)

// read returns the next chunk of standard input. An empty chunk ends the stream.
read : () -> Bytes = @extern("i_editor_read")

lf = encoding.to_utf8("\n")

content_length = (line : String, previous : Int) -> Int {
	@if(strings.starts_with(strings.to_lower(line), "content-length:"), {
		size = strings.trim(strings.skip(line, 15))
		@if(previous != 0 || not(regex.is_match(size, "^[0-9]+$")), -1, options.default_value(strings.parse_int(size), -1))
	}, previous)
}

// consume accepts a stream of chunks. Invalid lengths and incomplete
// bodies end the stream because the next boundary is no longer known.
consume = [N, M](next : () <- (..N) -> Bytes, receive : (String) <- (..M) -> ()) -> () {
	loop = (data : Bytes, header : Bool, count : Int, parts : List[Bytes]) -> () {
		@if(header, {
			bytes.index_of(data, lf, 0)
			|> (#Some(i) ? i <= 8192) {
				line = strings.trim_end(encoding.from_utf8_lossy(bytes.take(data, i)))
				rest = bytes.skip(data, i + 1)
				@if(line == "", {
					@if(count > 0 && count <= 2147483647, loop(rest, #False(), count, #Nil()), ())
				}, loop(rest, #True(), content_length(line, count), #Nil()))
			}
			 & (#None() ? bytes.length(data) <= 8192) {
				more = next()
				@if(bytes.is_empty(more), (), loop(bytes.concat(arrays.of(data, more)), #True(), count, #Nil()))
			 }
			 & (_) { () }
		}, {
			@if(bytes.length(data) < count, {
				more = next()
				@if(bytes.is_empty(more), (), loop(more, #False(), count - bytes.length(data), #Cons(data, parts)))
			}, {
				body = bytes.concat(lists.to_array(lists.reverse(#Cons(bytes.take(data, count), parts))))
				receive(options.default_value(encoding.from_utf8(body), ""))
				loop(bytes.skip(data, count), #True(), 0, #Nil())
			})
		})
	}
	loop(bytes.empty(), #True(), 0, #Nil())
}

// write sends one complete JSON-RPC message to the editor.
write = (message : Json) <- (out : #Console) -> () {
	data = json.stringify(message)
	out.write("Content-Length: " <> show(bytes.length(encoding.to_utf8(data))) <> "\r\n\r\n" <> data)
}
