// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// An HTTP server. A handler is a function from a request to a response. Raising a
// response answers with it at once.
//
//     hello = (request : #Request) -> #Response { http.text("Hello, " <> http.path(request)) }
//     server.listen(hello, 8080)
//
// Requests are answered at the same time, each as a task, and they share the services of the server.
// 'concurrency' bounds how many, so that a burst of requests waits instead of exhausting the computer.
// A handler that stops the program, such as with 'panic' or an overflow, fails only its own request: the server
// answers 500, reports the error, and goes on. A handler that is waiting is cancelled when its client goes away. A
// function that talks over a WebSocket learns from the socket that its client has gone, and can finish its work.
//
// A server stops when its 'body' ends, or when the program is to end, as with Ctrl+C or a signal to terminate. It then
// accepts nothing more, and answers what it has received, as Go's 'Shutdown' does: a handler that has not ended after
// 'grace' is cancelled. A stream of events and a WebSocket never end by themselves, and are cancelled at once; a client
// takes them up again. A second Ctrl+C ends the program at once.
//
// The body of a request arrives in parts, when the handler asks for it. 'http.body_text' and 'http.body_bytes' take all
// of it, and a body longer than 'body_size' bytes is answered with 413; 'http.each_chunk' takes it as it comes, however
// long it is. 'http.stream' and 'http.events' answer in parts, and 'http.websocket' talks over a WebSocket, whose
// messages are no longer than 'body_size'.
//
// With a certificate and its key, both in PEM, the server speaks HTTPS:
//
//     certificate = files.read("fullchain.pem")
//     server.listen(hello, 443, host = "0.0.0.0", certificate = certificate, key = files.read("privkey.pem"))
//
// On one port it speaks HTTP/1.1 and HTTP/2, also without HTTPS to a client that begins with HTTP/2. A server that
// cannot listen raises '#ListenFailed'.
//
// Serving needs '#Network', which 'main' has. The listening socket belongs to this call.

(
	std/collections/arrays,
	(bound) = std/core,
	(Bytes) = std/data/bytes,
	(catch, raise) = std/failures,
	(#Network) = std/host,
	(#Request) = std/http,
	std/http/tracing,
	(#None, #Some) = std/options,
	(#Error, #Ok) = std/results,
	(#Log) = std/system/log,
	std/system/time,
)

(
	#ListenFailed(..),
	serve,
	listen,
)

// #ListenFailed says why a server cannot listen: the port is taken, the address is not one of this computer or may not
// be listened on, 'host' is no address, or the certificate or its key cannot be used.
#ListenFailed = (message = String)

Headers = Array[(String, String)]
Source = ((Bytes) -> ()) -> String
Payload = String | Bytes | { ((Bytes) -> ()) -> Headers }
Answer = [N](String, String, Headers, Array[Source]) <- (..N) -> (Int, Headers, Payload, Array[(Any) -> ()])

serve_requests : [A, N](String, Int, String, String, Int, Int, Int, Int, Answer[(..N)], (String) -> A, (String) -> Never) <- (..N, #Network) -> A =
	@extern("i_p_http_serve", pure = #True())

wait_until_cancelled : () -> Never = @extern("i_p_http_wait", pure = #True())

// serve answers requests with 'handler' while 'body' runs, which receives the address, such as
// "http://127.0.0.1:51234". A port of 0 is any port that is free. 'host' is an IP address or "localhost"; "0.0.0.0" is
// every address of the computer. A 'certificate' and its 'key' make the server speak HTTPS. 'body_size' is the most
// bytes of a request body that a handler can take whole, and of a message over a WebSocket. 'concurrency' is the most
// requests whose answers are computed at the same time; further ones wait. An answer that stays open, in parts or over
// a WebSocket, holds no thread and does not count. 'connections' is the most connections that are open at the same
// time; the server closes further ones as they arrive, so that they cannot use up what the system lets a program hold
// open. A proxy, or a client, closes a connection on which nothing arrives for a while, so a stream of events gets a
// comment, and a WebSocket a ping, whenever nothing was sent for as long as 'quiet'. 'grace' is how long the requests
// that are being answered have to end when the server stops.
//
// It raises '#ListenFailed' if it cannot listen, if the certificate or its key cannot be used, or if 'host' is no
// address. It panics if 'concurrency' or 'connections' is less than 1, 'quiet' is not positive, or 'grace' is negative.
serve = [A, N, M](
	handler     : http.Handler[(..N)],
	body        : (String) <- (..M) -> A,
	port        : Int = 0,
	host        : String = "127.0.0.1",
	certificate : String = "",
	key         : String = "",
	body_size   : Int = 30000000,
	concurrency : Int = 1024,
	connections : Int = 8192,
	quiet       : time.#Duration = time.seconds(15),
	grace       : time.#Duration = time.seconds(20),
) <- (_ : #Network) -> A {
	answer = (method : String, url : String, headers : Headers, source : Array[Source]) {
		no_trailers = () -> Headers { arrays.of() }
		response = catch(() <- (fail : #Fail[http.#Response]) {
			lost = (message : String) { fail.raise(http.text(message, status = 400)) }
			oversized = () { fail.raise(http.text("Payload Too Large", status = 413)) }
			content = arrays.first(source)
				|> (#Some(read)) { http.arriving(read, body_size, lost, oversized, no_trailers) }
				 & (#None()) { "" }
			request = #Request(method = method, url = url, headers = headers, body = content)
			context = options.default_value(http.header(request, "traceparent"), "")
			tracing.request(method, #Some(context), (_ : String) { handler(request) <- (fail) })
		})
		|> (#Ok(answered)) { http.verified(answered) }
		 & (#Error(raised)) { http.verified(raised) }

		(payload, talk) = response.body
			|> (upgrade : http.#Upgrade) {
				talk = (raw : Any) {
					socket = http.from_websocket(raw, body_size)
					upgrade.serve(socket)
					socket.close()
				}
				("", arrays.of(talk))
			}
			 & (stream : http.#Stream) { (stream.chunks, arrays.of()) }
			 & (whole : String | Bytes) { (whole, arrays.of()) }
		(response.status, response.headers, payload, talk)
	}
	serve_requests(
		host,
		port,
		certificate,
		key,
		concurrency,
		connections,
		quiet.milliseconds,
		grace.milliseconds,
		answer,
		bound(body),
		bound((message : String) { raise(#ListenFailed(message = message)) }),
	)
}

// listen serves requests with 'handler' on 'port' until its task is cancelled, as Ctrl+C or a signal to terminate does
// with the whole program. It logs the address. The requests that are being answered then have 'grace' to end. The other
// parameters are those of 'serve', and it raises '#ListenFailed' where 'serve' does.
listen = [N](
	handler     : http.Handler[(..N)],
	port        : Int,
	host        : String = "127.0.0.1",
	certificate : String = "",
	key         : String = "",
	body_size   : Int = 30000000,
	concurrency : Int = 1024,
	connections : Int = 8192,
	quiet       : time.#Duration = time.seconds(15),
	grace       : time.#Duration = time.seconds(20),
) <- (_ : #Network, log : #Log) -> () {
	serve(
		handler,
		(address : String) {
			log.info("Listening on " <> address)
			wait_until_cancelled()
		},
		port        = port,
		host        = host,
		certificate = certificate,
		key         = key,
		body_size   = body_size,
		concurrency = concurrency,
		connections = connections,
		quiet       = quiet,
		grace       = grace,
	)
}
