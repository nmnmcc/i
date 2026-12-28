// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// A call of gRPC as the side sees it that makes one: it sends a message, gets others, and learns how the call has
// ended.
//
// Not for other packages: import 'std/rpc/grpc'.

(
	std/collections/arrays,
	std/concurrency/states,
	(bound, if, not, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/strings,
	(catch) = std/failures,
	(#Http, #Response) = std/http,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc/grpc/frames,
	std/rpc/grpc/statuses,
)

(
	ask,
)

// ask sends a message to the method at an address, passes every answer to 'action', and returns how the call has ended.
// A method that does not stream has one answer. 'compresses' says whether to compress the message with gzip, and
// 'message_size' is the most bytes of an answer.
ask = [N](
	url          : String,
	message      : Bytes,
	streams      : Bool,
	compresses   : Bool,
	message_size : Int,
	action       : (Bytes) <- (..N) -> (),
) <- (client : #Http, _ : #Fail[http.HttpError]) -> statuses.#Status {
	request = http.request(
		"POST",
		url,
		body = frames.from_message(message, is_compressed = compresses),
		headers = arrays.append(
			arrays.of(("Content-Type", "application/grpc+proto"), ("TE", "trailers"), ("grpc-accept-encoding", "gzip")),
			@if(compresses, arrays.of(("grpc-encoding", "gzip")), arrays.of()),
		),
	)
	// What 'action' raises is not a failure of the call.
	passed = bound(action)
	client.receive(request, (response : #Response) -> statuses.#Status {
		states.cell(0, (count : () -> Int, write : (Int) -> (), _ : ((Int) -> Int) -> Int) -> statuses.#Status {
			received = (answer : Bytes) <- (_ : #Fail[statuses.#Status]) -> () {
				write(count() + 1)
				@if(
					count() > 1 && not(streams),
					statuses.failure(statuses.unimplemented, "The call has several answers, and the method gives one."),
					passed(answer),
				)
			}
			status = catch(() { end_of(response, message_size, received, count) })
				|> (#Ok(status)) { status }
				 & (#Error(status : statuses.#Status)) { status }
			@if(
				status.code == 0 && count() == 0 && not(streams),
				statuses.#Status(
					code    = statuses.unimplemented,
					message = "The call has no answer, and the method gives one.",
					details = arrays.of(),
				),
				status,
			)
		})
	})
}

// end_of reads a response, and returns the status that it ends with. A status in the headers counts if nothing follows
// them.
end_of = (
	response     : #Response,
	message_size : Int,
	action       : (Bytes) <- (#Fail[statuses.#Status]) -> (),
	count        : () -> Int,
) <- (_ : #Fail[statuses.#Status]) -> statuses.#Status {
	code = statuses.code_of_gateway(response.status)
	@if(response.status == 200, (), statuses.failure(code, "The server answers with the status " <> show(response.status) <> " of HTTP."))
	media_type = options.default_value(http.media_type(response), "")
	@if(
		media_type == "application/grpc" || media_type == "application/grpc+proto",
		(),
		statuses.failure(
			@if(strings.starts_with(media_type, "application/grpc"), statuses.internal, statuses.unknown),
			"The answer is of the kind '" <> media_type <> "', and not one of gRPC.",
		),
	)
	coding = options.default_value(http.header(response, "grpc-encoding"), "identity")
	@if(coding == "identity" || coding == "gzip", (), statuses.failure(statuses.internal, "The answer is compressed with '" <> coding <> "'."))
	trailers = frames.each((feed : (Bytes) -> ()) -> Array[(String, String)] {
		response.body
		|> (stream : http.#Stream) { stream.chunks(feed) }
		 & (_ : String | Bytes | http.#Upgrade) {
			http.each_chunk(response, feed)
			arrays.of()
		 }
	}, @if(coding == "gzip", "gzip", "identity"), message_size, bound(action))
	ending_headers = @if(arrays.is_empty(trailers) && count() == 0, response.headers, trailers)
	statuses.status_of(ending_headers)
	|> (#Some(status)) { status }
	 & (#None()) {
		statuses.failure(
			@if(arrays.is_empty(trailers) && count() > 0, statuses.internal, statuses.unknown),
			"The answer ends without a status.",
		)
	 }
}
