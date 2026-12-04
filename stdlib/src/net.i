//// TCP streams, UDP datagrams and name resolution.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#native-capability-contracts.
(
	i/request
	i/resource
	i/fail
	i/core
)

(
	Net(..)
	Listener(..)
	Stream(..)
	Datagram(..)
	bind
	send_to
	receive_from
	local_address
	close_datagram
	NetError(..)
	listen
	local_port
	accept
	connect
	resolve
	read
	write
	shutdown_write
	close_stream
	close_listener
	stream_number
	byte_stream
)

Listener = (Int)

Stream = (Int)

Datagram = (Int)

NetError = (operation = String, endpoint = String, code = String)

@host("i:net/v1", "request")
Net = (
	bind = (String, Int) -> Request(Result(Int, String)),
	send_to = (Int, String, Int, BitArray) -> Request(Result((), String)),
	receive_from = (Int, Int) -> Request(Result(BitArray, String)),
	local_address = (Int) -> Request(Result(String, String)),
	datagram_port = (Int) -> Request(Result(Int, String)),
	close_datagram = (Int) -> Request(()),
	listen = (String, Int) -> Request(Result(Int, String)),
	local_port = (Int) -> Request(Result(Int, String)),
	accept = (Int) -> Request(Result(Int, String)),
	connect = (String, Int) -> Request(Result(Int, String)),
	resolve = (String) -> Request(Result(String, String)),
	read = (Int, Int) -> Request(Result(BitArray, String)),
	write = (Int, BitArray) -> Request(Result((), String)),
	shutdown_write = (Int) -> Request(Result((), String)),
	close_stream = (Int) -> Request(()),
	close_listener = (Int) -> Request(()),
)

// Opens a listener. A cancel while the open is in flight cancels the request
// and closes a handle that has arrived already.
listen_handle = (address, port) <- (raw : Net) {
	r = raw.listen(address, port)
	number = resource.ensure(
		() {
			request.await(r) |>
				(Ok(value)) { value }
				& (Error(code)) {
					fail.raise(
						NetError(
							operation = "listen",
							endpoint = address,
							code = code,
						),
					)
				}
		},
		() {
			request.state(r) |>
				(request.Ready(Ok(value))) {
					request.await_owned(raw.close_listener(value))
				}
				& (_) { () }
			request.cancel(request.ticket(r))
		},
	)
	Listener(number)
}

/// Listens on `address` and `port` and gives a `Listener` owned by the
/// current `resource.Scope`: its close is attached to the scope before
/// `listen` gives the listener, and runs when the scope ends. Port zero asks
/// the OS to allocate a port.
///
/// Needs `resource.Scope`, `Net`, `Await` and `Fail(NetError)`.
listen = (address, port) {
	resource.acquire(
		() { listen_handle(address, port) },
		(listener) { close_listener(listener) },
	)
}

// Opens a stream. A cancel while the open is in flight cancels the request
// and closes a handle that has arrived already.
connect_handle = (address, port) <- (raw : Net) {
	r = raw.connect(address, port)
	number = resource.ensure(
		() {
			request.await(r) |>
				(Ok(value)) { value }
				& (Error(code)) {
					fail.raise(
						NetError(
							operation = "connect",
							endpoint = address,
							code = code,
						),
					)
				}
		},
		() {
			request.state(r) |>
				(request.Ready(Ok(value))) {
					request.await_owned(raw.close_stream(value))
				}
				& (_) { () }
			request.cancel(request.ticket(r))
		},
	)
	Stream(number)
}

/// Connects to `address` and `port` and gives a `Stream` owned by the
/// current `resource.Scope`: its close is attached to the scope before
/// `connect` gives the stream, and runs when the scope ends.
///
/// Needs `resource.Scope`, `Net`, `Await` and `Fail(NetError)`.
connect = (address, port) {
	resource.acquire(
		() { connect_handle(address, port) },
		(stream) { close_stream(stream) },
	)
}

// Opens a stream. A cancel while the open is in flight cancels the request
// and closes a handle that has arrived already.
accept_handle = (Listener(number)) <- (raw : Net) {
	r = raw.accept(number)
	number = resource.ensure(
		() {
			request.await(r) |>
				(Ok(value)) { value }
				& (Error(code)) {
					fail.raise(
						NetError(
							operation = "accept",
							endpoint = "",
							code = code,
						),
					)
				}
		},
		() {
			request.state(r) |>
				(request.Ready(Ok(value))) {
					request.await_owned(raw.close_stream(value))
				}
				& (_) { () }
			request.cancel(request.ticket(r))
		},
	)
	Stream(number)
}

/// Accepts a connection from `listener` and gives a `Stream` owned by the
/// current `resource.Scope`: its close is attached to the scope before
/// `accept` gives the stream, and runs when the scope ends.
///
/// Needs `resource.Scope`, `Net`, `Await` and `Fail(NetError)`.
accept = (listener) {
	resource.acquire(
		() { accept_handle(listener) },
		(stream) { close_stream(stream) },
	)
}

local_port = (socket) <- (raw : Net) {
	r = socket |>
		(Listener(number)) { raw.local_port(number) }
		& (Datagram(number)) { raw.datagram_port(number) }
	request.await_owned(r) |>
		(Ok(value)) { value }
		& (Error(code)) {
			fail.raise(
				NetError(operation = "local_port", endpoint = "", code = code),
			)
		}
}

read = (Stream(number), max_bytes) <- (raw : Net) {
	request.await_owned(raw.read(number, max_bytes)) |>
		(Ok(value)) { value }
		& (Error(code)) {
			fail.raise(NetError(operation = "read", endpoint = "", code = code))
		}
}

write = (Stream(number), bytes) <- (raw : Net) {
	request.await_owned(raw.write(number, bytes)) |>
		(Ok(value)) { value }
		& (Error(code)) {
			fail.raise(
				NetError(operation = "write", endpoint = "", code = code),
			)
		}
}

shutdown_write = (Stream(number)) <- (raw : Net) {
	request.await_owned(raw.shutdown_write(number)) |>
		(Ok(value)) { value }
		& (Error(code)) {
			fail.raise(
				NetError(
					operation = "shutdown_write",
					endpoint = "",
					code = code,
				),
			)
		}
}

/// Closes `stream`. Closing a stream that is closed already does nothing.
/// The scope that owns the stream calls this; a program does not need to.
///
/// Needs `Net` and `Await`.
close_stream = (Stream(number)) <- (raw : Net) {
	request.await_owned(raw.close_stream(number))
}

/// Closes `listener`. Closing a listener that is closed already does nothing.
/// The scope that owns the listener calls this; a program does not need to.
///
/// Needs `Net` and `Await`.
close_listener = (Listener(number)) <- (raw : Net) {
	request.await_owned(raw.close_listener(number))
}

slice = (text, start, length) {
	core.byte_slice(text, start, length) |>
		(Ok(value)) { value }
		& (Error(_)) { panic("net: invalid string slice") }
}

parts = (text : String, start : Int) -> List(String) {
	core.index_of(text, "\u{0}", start) |>
		(Ok(end)) { [slice(text, start, end - start), ..parts(text, end + 1)] }
		& (Error(_)) { [] }
}

resolve = (name) <- (raw : Net) {
	request.await_owned(raw.resolve(name)) |>
		(Ok(value)) { parts(value, 0) }
		& (Error(code)) {
			fail.raise(
				NetError(operation = "resolve", endpoint = name, code = code),
			)
		}
}

/// The host handle used when upgrading a TCP stream.
stream_number = (Stream(number)) { number }

/// A transport-independent set of byte stream operations.
byte_stream = (stream) {
	(
		read = (max) { read(stream, max) },
		write = (bytes) { write(stream, bytes) },
		shutdown_write = () { shutdown_write(stream) },
		close = () { close_stream(stream) },
	)
}

// Opens a datagram socket. A cancel while the open is in flight cancels the
// request and closes a handle that has arrived already.
bind_handle = (address, port) <- (raw : Net) {
	r = raw.bind(address, port)
	number = resource.ensure(
		() {
			request.await(r) |>
				(Ok(value)) { value }
				& (Error(code)) {
					fail.raise(
						NetError(
							operation = "bind",
							endpoint = address,
							code = code,
						),
					)
				}
		},
		() {
			request.state(r) |>
				(request.Ready(Ok(value))) {
					request.await_owned(raw.close_datagram(value))
				}
				& (_) { () }
			request.cancel(request.ticket(r))
		},
	)
	Datagram(number)
}

/// Bind a UDP socket and give a `Datagram` owned by the current
/// `resource.Scope`: its close is attached to the scope before `bind` gives
/// the socket, and runs when the scope ends. Port zero asks the OS to
/// allocate a port.
///
/// Needs `resource.Scope`, `Net`, `Await` and `Fail(NetError)`.
bind = (address, port) {
	resource.acquire(
		() { bind_handle(address, port) },
		(socket) { close_datagram(socket) },
	)
}

send_to = (Datagram(number), address, port, bytes) <- (raw : Net) {
	request.await_owned(raw.send_to(number, address, port, bytes)) |>
		(Ok(value)) { value }
		& (Error(code)) {
			fail.raise(
				NetError(
					operation = "send_to",
					endpoint = address,
					code = code,
				),
			)
		}
}

/// Receive one datagram, discarding bytes beyond max_bytes.
receive_from = (Datagram(number), max_bytes) <- (raw : Net) {
	request.await_owned(raw.receive_from(number, max_bytes)) |>
		(Ok(value)) { decode_datagram(value) }
		& (Error(code)) {
			fail.raise(
				NetError(
					operation = "receive_from",
					endpoint = "",
					code = code,
				),
			)
		}
}

decode_datagram =
	(<<lo, hi, size, rest:bytes>>) {
		rest |>
			(<<address:bytes(size), data:bytes>>) {
				text = core.bit_array_to_string(address) |>
					(Ok(value)) { value }
					& (Error(_)) { panic("net: invalid datagram address") }
				(data = data, address = text, port = lo + hi * 256)
			}
			& (_) { panic("net: invalid datagram reply") }
	}
	& (_) { panic("net: invalid datagram reply") }

local_address = (Datagram(number)) <- (raw : Net) {
	request.await_owned(raw.local_address(number)) |>
		(Ok(value)) { value }
		& (Error(code)) {
			fail.raise(
				NetError(
					operation = "local_address",
					endpoint = "",
					code = code,
				),
			)
		}
}

/// Closes `socket`. Closing a datagram socket that is closed already does
/// nothing. The scope that owns the socket calls this; a program does not
/// need to.
///
/// Needs `Net` and `Await`.
close_datagram = (Datagram(number)) <- (raw : Net) {
	request.await_owned(raw.close_datagram(number))
}
