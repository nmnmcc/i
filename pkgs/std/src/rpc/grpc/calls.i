// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// A call of gRPC as the side sees it that makes one: it sends a message, gets others, and learns how the call has ended.

(
	std/collections/arrays,
	std/concurrency/states,
	(bound, if, not, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/strings,
	(catch) = std/failures,
	(#Http, #Response, HttpError) = std/http,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	std/rpc/grpc/frames,
	statuses = (#Status) = std/rpc/grpc/statuses,
)

(
	ask,
)

// Sends a message to the method at an address, passes every answer to 'action', and returns how the call has ended. A method
// that does not stream has one answer. 'compresses' says whether to compress the message with gzip, and 'limit' is the
// most bytes of an answer.
ask = [N](
	url        : String,
	message    : Bytes,
	streams    : Bool,
	compresses : Bool,
	limit      : Int,
	action     : (Bytes) <- (..N) -> (),
) <- (network : #Http, _ : #Fail[HttpError]) -> #Status {
	request = http.request(
		"POST",
		url,
		body = frames.framed(message, compresses),
		headers = arrays.append(
			arrays.of(("Content-Type", "application/grpc+proto"), ("TE", "trailers"), ("grpc-accept-encoding", "gzip")),
			@if(compresses, arrays.of(("grpc-encoding", "gzip")), arrays.of()),
		),
	)
	// What 'action' raises is not a failure of the call.
	passed = bound(action)
	network.receive(request, (response : #Response) -> #Status {
		states.cell(0, (count : () -> Int, write : (Int) -> (), _ : ((Int) -> Int) -> Int) -> #Status {
			one = (answer : Bytes) <- (_ : #Fail[#Status]) -> () {
				write(count() + 1)
				@if(
					count() > 1 && not(streams),
					statuses.failure(12, "The call has several answers, and the method gives one."),
					passed(answer),
				)
			}
			status = catch(() { end_of(response, limit, one, count) }) |> (#Ok(status)) { status } & (#Error(status : #Status)) { status }
			@if(
				status.code == 0 && count() == 0 && not(streams),
				#Status(code = 12, message = "The call has no answer, and the method gives one.", details = arrays.of()),
				status,
			)
		})
	})
}

// Reads a response, and returns the status that it ends with. A status in the headers counts if nothing follows them.
end_of = (
	response : #Response,
	limit    : Int,
	action   : (Bytes) <- (#Fail[#Status]) -> (),
	count    : () -> Int,
) <- (_ : #Fail[#Status]) -> #Status {
	code = statuses.code_of_gateway(response.status)
	@if(response.status == 200, (), statuses.failure(code, "The server answers with the status " <> show(response.status) <> " of HTTP."))
	media_type = http.media_type(response)
	@if(
		media_type == "application/grpc" || media_type == "application/grpc+proto",
		(),
		statuses.failure(@if(strings.starts_with(media_type, "application/grpc"), 13, 2), "The answer is of the kind '" <> media_type <> "', and not one of gRPC."),
	)
	coding = options.default_value(http.header(response, "grpc-encoding"), "identity")
	@if(coding == "identity" || coding == "gzip", (), statuses.failure(13, "The answer is compressed with '" <> coding <> "'."))
	trailers = frames.each((feed : (Bytes) -> ()) -> Array[(String, String)] {
		response.body
		|> (stream : http.#Stream) { stream.chunks(feed) }
		 & (_) {
			http.each_chunk(response, feed)
			arrays.of()
		 }
	}, @if(coding == "gzip", "gzip", ""), limit, bound(action))
	last = @if(arrays.is_empty(trailers) && count() == 0, response.headers, trailers)
	statuses.status_of(last)
	|> (#Some(status)) { status }
	 & (#None()) { statuses.failure(@if(arrays.is_empty(trailers) && count() > 0, 13, 2), "The answer ends without a status.") }
}
