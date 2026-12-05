//// HTTP/1.1 messages, incremental framing, clients and scoped servers.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#ihttp.
(
	i/fail
	requests = i/request
	fetch = i/fetch
	i/net
	i/tls
	i/clock
	i/task
	i/resource
	i/key
	i/list
	i/string
	i/int
	i/bit_array
	i/uri
	i/json
	i/schema
	(Option, Some, None) = i/option
)

(
	Client(..)
	Transport(..)
	ResponseStream
	native_client
	fetch_client
	send_stream
	Method(..)
	Status(..)
	Headers(..)
	RawHeaders(..)
	AnyHeaders
	Request(..)
	Response(..)
	HttpError(..)
	Progress(..)
	request
	response
	feed_request
	feed_response
	feed_response_for
	feed_request_limit
	header
	header_bytes
	headers
	add_header
	serialize_request
	serialize_response
	reason
	parse_query
	build_query
	serve
	serve_stream
	get
	post
	send
	client
	body_text
	body_json
	body_decode
	BodyError(..)
	send_with
	send_timeout
	route
	content_length
	content_type
	transfer_encoding
	host
	connection
)

content_length = "Content-Length"

content_type = "Content-Type"

transfer_encoding = "Transfer-Encoding"

host = "Host"

connection = "Connection"

Method = (String)

Status = (Int)

Headers = (List((String, String)))
RawHeaders = (List((String, BitArray)))
/// Header values may be text or raw bytes, so callers can preserve their
/// original representation.
AnyHeaders = Headers | RawHeaders

Request = (
	method = Method,
	target = String,
	headers = AnyHeaders,
	body = BitArray,
	trailers = AnyHeaders,
)

Response = (
	status = Status,
	reason = String,
	headers = AnyHeaders,
	body = BitArray,
	trailers = AnyHeaders,
)

NeedMore = ()
BadMessage = (String)
Dns = (String)
Connect = (String)
Tls = (String)
Protocol = (String)
Timeout = ()
StatusError = (Int)
HttpError = NeedMore
	| BadMessage
	| Dns
	| Connect
	| Tls
	| Protocol
	| Timeout
	| StatusError

More = (BitArray)
Complete(A) = (A, BitArray)
Invalid = (String)
Progress(A) = More | Complete(A) | Invalid

request = (method : Method, target : String) -> Request {
	Request(
		method = method,
		target = target,
		headers = Headers([]),
		body = <<>>,
		trailers = Headers([]),
	)
}

response = (status : Status) -> Response {
	Status(n) = status
	Response(
		status = status,
		reason = reason(n),
		headers = Headers([]),
		body = <<>>,
		trailers = Headers([]),
	)
}

header = (hs : AnyHeaders, name : String) -> Option(String) {
	hs |>
		(RawHeaders(_)) {
			header_bytes(hs, name) |>
				(Some(value)) {
					fail.catch(() { bit_array.to_string(value) }) |>
						(Ok(text)) { Some(text) }
						& (Error(_)) { None() }
				}
				& (None()) { None() }
		}
		& (Headers(xs)) {
			list.find_map(xs, (pair) {
				(k, v) = pair
				{ lowercase(k) == lowercase(name) } |>
					(True()) { Some(v) }
					& (False()) { None() }
			})
		}
}

header_bytes = (hs : AnyHeaders, name : String) -> Option(BitArray) {
	hs |>
		(Headers(xs)) {
			list.find_map(xs, (pair) {
				(k, v) = pair
				{ lowercase(k) == lowercase(name) } |>
					(True()) { Some(<<v:utf8>>) }
					& (False()) { None() }
			})
		}
		& (RawHeaders(xs)) {
			list.find_map(xs, (pair) {
				(k, v) = pair
				{ lowercase(k) == lowercase(name) } |>
					(True()) { Some(v) }
					& (False()) { None() }
			})
		}
}

headers = (hs : AnyHeaders, name : String) -> List(String) {
	hs |>
		(RawHeaders(xs)) {
			list.filter_map(xs, (pair) {
				(k, v) = pair
				{ lowercase(k) == lowercase(name) } |>
					(True()) {
						fail.catch(() { bit_array.to_string(v) }) |>
							(Ok(value)) { Some(value) }
							& (Error(_)) { None() }
					}
					& (False()) { None() }
			})
		}
		& (Headers(xs)) {
			list.map(list.filter(xs, (pair) {
				(k, _) = pair
				lowercase(k) == lowercase(name)
			}), (pair) {
				(_, v) = pair
				v
			})
		}
}

add_header = (hs : AnyHeaders, name : String, value : String) -> AnyHeaders {
	hs |>
		(Headers(xs)) { Headers(list.append(xs, [(name, value)])) }
		& (RawHeaders(xs)) {
			RawHeaders(list.append(xs, [(name, <<value:utf8>>)]))
		}
}

_parse_query_result = (query : String) -> Result(
	List((String, String)),
	uri.CodecError,
) { fail.catch(() { uri.parse_query(query) }) }

build_query = (pairs : List((String, String))) -> String {
	uri.build_query(pairs)
}

feed_request = (buffer : BitArray, bytes : BitArray) -> Progress(Request) {
	input = bit_array.concat([buffer, bytes])
	fail.catch(() { parse_request(octets(input)) }) |>
		(Ok((message, rest))) { Complete(message, bits(rest)) }
		& (Error(NeedMore())) { More(input) }
		& (Error(BadMessage(why))) { Invalid(why) }
}

feed_response = (buffer : BitArray, bytes : BitArray) -> Progress(Response) {
	input = bit_array.concat([buffer, bytes])
	fail.catch(() { parse_response(octets(input)) }) |>
		(Ok((message, rest))) { Complete(message, bits(rest)) }
		& (Error(NeedMore())) { More(input) }
		& (Error(BadMessage(why))) { Invalid(why) }
}

/// Parse a response with its request method and whether the connection ended.
feed_response_for = (
	buffer : BitArray,
	bytes : BitArray,
	method : Method,
	eof : Bool,
	head_limit : Int
) -> Progress(Response) {
	input = bit_array.concat([buffer, bytes])
	fail.catch(() {
		check_head(octets(input), head_limit)
		parse_response_for(octets(input), method, eof)
	}) |>
		(Ok((message, rest))) { Complete(message, bits(rest)) }
		& (Error(NeedMore())) { More(input) }
		& (Error(BadMessage(why))) { Invalid(why) }
}

feed_request_limit = (
	buffer : BitArray,
	bytes : BitArray,
	head_limit : Int
) -> Progress(Request) {
	input = bit_array.concat([buffer, bytes])
	fail.catch(() {
		check_head(octets(input), head_limit)
		parse_request(octets(input))
	}) |>
		(Ok((message, rest))) { Complete(message, bits(rest)) }
		& (Error(NeedMore())) { More(input) }
		& (Error(BadMessage(why))) { Invalid(why) }
}

check_head = (xs : List(Int), limit : Int) -> () {
	go = (rest : List(Int), count : Int) -> () {
		{ count > limit } |>
			(True()) { fail.raise(BadMessage("head too large")) }
			& (False()) {
				rest |>
					([13, 10, 13, 10, .._]) {
						require(count + 4 <= limit, "head too large")
					}
					& ([_, ..tail]) { go(tail, count + 1) }
					& ([]) { () }
			}
	}
	go(xs, 0)
}

parse_request = (xs : List(Int)) -> (Request, List(Int)) {
	(req, after) = parse_request_head(xs)
	(body, trailers, tail) = read_body(req.headers, after)
	(Request(..req, body = body, trailers = trailers), tail)
}

parse_request_head = (xs : List(Int)) -> (Request, List(Int)) {
	(line, rest) = line(xs)
	parts = string.split(text(line), " ")
	parts |>
		([method, target, "HTTP/1.1"]) {
			require(
				method != "" && list.all(octets(<<method:utf8>>), token),
				"invalid method",
			)
			require(
				target != "" &&
					list.all(octets(<<target:utf8>>), (x) {
						x > 32 && x != 127
					}),
				"invalid target",
			)
			(hs, after) = read_headers(rest, [])
			validate_framing(hs)
			(
				Request(
					method = Method(method),
					target = target,
					headers = hs,
					body = <<>>,
					trailers = Headers([]),
				),
				after,
			)
		}
		& (_) { fail.raise(BadMessage("invalid request line")) }
}

parse_response = (xs : List(Int)) -> (Response, List(Int)) {
	parse_response_for(xs, Method("GET"), True())
}

parse_response_for = (xs : List(Int), method : Method, eof : Bool) -> (
	Response,
	List(Int),
) {
	(first, rest) = line(xs)
	raw = first |>
		(
			[72, 84, 84, 80, 47, 49, 46, 49, 32, a, b, c, 32, ..phrase]
			? digit(a) && digit(b) && digit(c)
		) { (a, b, c, phrase) }
		& (_) { fail.raise(BadMessage("invalid status line")) }
	(a, b, c, phrase) = raw
	require(list.all(phrase, field_value), "invalid reason phrase")
	(hs, after) = read_headers(rest, [])
	validate_framing(hs)
	code = { a - 48 } * 100 + { b - 48 } * 10 + c - 48
	Method(verb) = method
	(body, trailers, tail) = {
		verb == "HEAD" ||
			code < 200 ||
			code == 204 ||
			code == 304 ||
			verb == "CONNECT" && code >= 200 && code < 300
	} |>
		(True()) { (<<>>, Headers([]), after) }
		& (False()) {
			{
				headers(hs, "content-length") == [] &&
					list.last(transfer_codings(hs)) != Some("chunked")
			} |>
				(True()) {
					eof |>
						(True()) { (bits(after), Headers([]), []) }
						& (False()) { fail.raise(NeedMore()) }
				}
				& (False()) { read_body(hs, after) }
		}
	(
		Response(
			status = Status(code),
			reason = text(phrase),
			headers = hs,
			body = body,
			trailers = trailers,
		),
		tail,
	)
}

read_headers = (xs : List(Int), acc : List((String, BitArray))) -> (
	AnyHeaders,
	List(Int),
) {
	(head, rest) = line(xs)
	head |>
		([]) { (make_headers(list.reverse(acc)), rest) }
		& (_) {
			(name, value, found) = cut(head, 58)
			require(
				found && name != [] && list.all(name, token),
				"invalid header name",
			)
			require(list.all(value, field_value), "invalid header value")
			read_headers(
				rest,
				[(text(name), bits(trim(value))), ..acc],
			)
		}
}

make_headers = (xs : List((String, BitArray))) -> AnyHeaders {
	values = list.map(xs, (pair) {
		(name, value) = pair
		fail.catch(() { bit_array.to_string(value) }) |>
			(Ok(text)) { Some((name, text)) }
			& (Error(_)) { None() }
	})
	{ list.all(values, (x) { x != None() }) } |>
		(True()) { Headers(list.filter_map(values, (x) { x })) }
		& (False()) { RawHeaders(xs) }
}

text_unchecked = (xs : List(Int)) -> String {
	{
		e4_call_arg_0 = bits(xs)
		fail.catch(() { bit_array.to_string(e4_call_arg_0) })
	} |>
		(Ok(value)) { value }
		& (Error(_)) { panic("http: invalid internal text") }
}

validate_framing = (hs : AnyHeaders) -> () {
	length = header_bytes(hs, "content-length")
	transfer = header_bytes(hs, "transfer-encoding")
	require(
		length == None() || transfer == None(),
		"both content-length and transfer-encoding",
	)
	require(
		length == None() || header(hs, "content-length") != None(),
		"invalid content-length",
	)
	require(
		transfer == None() || header(hs, "transfer-encoding") != None(),
		"invalid transfer-encoding",
	)
	list.each(raw_pairs(hs), (pair) {
		(name, value) = pair
		{
			lowercase(name) == "content-length" ||
				lowercase(name) == "transfer-encoding"
		} |>
			(True()) {
				require(
					fail.catch(() { bit_array.to_string(value) }) |>
						(Ok(_)) { True() }
						& (Error(_)) { False() },
					"invalid framing field",
				)
			}
			& (False()) { () }
	})
	lengths = list.concat(
		list.map(headers(hs, "content-length"), (value) {
			list.map(string.split(value, ","), (part) {
				parse_length(
					text_unchecked(
						trim(octets(<<part:utf8>>)),
					),
				)
			})
		}),
	)
	lengths |>
		([]) { () }
		& ([first, ..others]) {
			require(
				list.all(others, (x) { x == first }),
				"differing content-length",
			)
		}
	transfer_codings(hs)
	()
}

read_body = (hs : AnyHeaders, xs : List(Int)) -> (
	BitArray,
	AnyHeaders,
	List(Int),
) {
	validate_framing(hs)
	lengths = list.concat(
		list.map(headers(hs, "content-length"), (value) {
			list.map(string.split(value, ","), (part) {
				text_unchecked(
					trim(octets(<<part:utf8>>)),
				)
			})
		}),
	)
	transfers = headers(hs, "transfer-encoding")
	transfers |>
		([]) {
			lengths |>
				([]) { (<<>>, Headers([]), xs) }
				& ([n, ..others]) {
					size = parse_length(n)
					list.each(others, (value) {
						require(
							parse_length(value) == size,
							"differing content-length",
						)
					})
					(part, rest) = take(xs, size, [])
					(bits(part), Headers([]), rest)
				}
		}
		& (_) {
			codings = transfer_codings(hs)
			require(
				list.last(codings) == Some("chunked"),
				"invalid transfer-encoding",
			)
			chunks(xs, [])
		}
}

transfer_codings = (hs : AnyHeaders) -> List(String) {
	codings = list.concat(
		list.map(headers(hs, "transfer-encoding"), (value) {
			list.map(string.split(value, ","), (part) {
				lowercase(
					text_unchecked(
						trim(octets(<<part:utf8>>)),
					),
				)
			})
		}),
	)
	list.each(codings, (coding) {
		raw = octets(<<coding:utf8>>)
		require(raw != [] && list.all(raw, token), "invalid transfer-encoding")
	})
	require(
		list.count(codings, (coding) { coding == "chunked" }) <= 1,
		"repeated chunked encoding",
	)
	require(
		list.contains(codings, "chunked") == False() ||
			list.last(codings) == Some("chunked"),
		"chunked encoding is not final",
	)
	codings
}

parse_length = (value : String) -> Int {
	raw = octets(<<value:utf8>>)
	require(raw != [] && list.all(raw, digit), "invalid content-length")
	fail.catch(() { int.parse(value) }) |>
		(Ok(size)) { size }
		& (Error(_)) { fail.raise(BadMessage("invalid content-length")) }
}

chunks = (xs : List(Int), acc : List(BitArray)) -> (
	BitArray,
	AnyHeaders,
	List(Int),
) {
	(size_line, rest) = line(xs)
	size = chunk_size(size_line)
	{ size == 0 } |>
		(True()) {
			(trailers, tail) = read_headers(rest, [])
			valid_trailers(trailers)
			(bit_array.concat(list.reverse(acc)), trailers, tail)
		}
		& (False()) {
			(part, tail) = take(rest, size, [])
			tail |>
				([13, 10, ..after]) { chunks(after, [bits(part), ..acc]) }
				& ([]) { fail.raise(NeedMore()) }
				& ([13]) { fail.raise(NeedMore()) }
				& (_) { fail.raise(BadMessage("invalid chunk terminator")) }
		}
}

chunk_size = (size_line : List(Int)) -> Int {
	(size_raw, extension, has_extension) = cut(size_line, 59)
	size_bytes = list.reverse(
		list.drop_while(list.reverse(size_raw), space),
	)
	require(has_extension || size_bytes == size_raw, "invalid chunk size")
	{ has_extension } |>
		(True()) { validate_extensions(extension) }
		& (False()) { () }
	require(
		size_bytes != [] && list.all(size_bytes, (x) { hex(x) >= 0 }),
		"invalid chunk size",
	)
	size = list.fold(size_bytes, 0, (n, x) { n * 16 + hex(x) })
	require(size >= 0, "invalid chunk size")
	size
}

valid_trailers = (trailers : AnyHeaders) -> () {
	require(
		header_bytes(trailers, "content-length") == None() &&
			header_bytes(trailers, "transfer-encoding") == None() &&
			header_bytes(trailers, "host") == None(),
		"invalid trailer field",
	)
}

token_prefix = (xs : List(Int), acc : List(Int)) -> (List(Int), List(Int)) {
	xs |>
		([x, ..tail] ? token(x)) { token_prefix(tail, [x, ..acc]) }
		& (_) { (list.reverse(acc), xs) }
}

validate_extensions = (xs : List(Int)) -> () {
	(name, after_name) = token_prefix(list.drop_while(xs, space), [])
	rest = list.drop_while(after_name, space)
	require(name != [], "invalid chunk extension")
	rest |>
		([]) { require(rest == after_name, "invalid chunk extension") }
		& ([59, ..tail]) { validate_extensions(tail) }
		& ([61, ..raw]) {
			tail = list.drop_while(raw, space)
			after_value = tail |>
				([34, ..quoted]) { extension_quoted(quoted) }
				& (_) {
					(value, remaining) = token_prefix(tail, [])
					require(value != [], "invalid chunk extension")
					remaining
				}
			list.drop_while(after_value, space) |>
				([]) { require(after_value == [], "invalid chunk extension") }
				& ([59, ..next]) { validate_extensions(next) }
				& (_) { fail.raise(BadMessage("invalid chunk extension")) }
		}
		& (_) { fail.raise(BadMessage("invalid chunk extension")) }
}

extension_quoted = (xs : List(Int)) -> List(Int) {
	xs |>
		([34, ..tail]) { tail }
		& ([92, x, ..tail] ? field_value(x)) { extension_quoted(tail) }
		& ([x, ..tail] ? field_value(x) && x != 92) { extension_quoted(tail) }
		& (_) { fail.raise(BadMessage("invalid chunk extension")) }
}

line = (xs : List(Int)) -> (List(Int), List(Int)) {
	go = (rest : List(Int), acc : List(Int)) -> (List(Int), List(Int)) {
		rest |>
			([]) { fail.raise(NeedMore()) }
			& ([13]) { fail.raise(NeedMore()) }
			& ([13, 10, ..tail]) { (list.reverse(acc), tail) }
			& ([13, .._]) { fail.raise(BadMessage("invalid line ending")) }
			& ([10, .._]) { fail.raise(BadMessage("invalid line ending")) }
			& ([x, ..tail]) { go(tail, [x, ..acc]) }
	}
	go(xs, [])
}

take = (xs : List(Int), n : Int, acc : List(Int)) -> (List(Int), List(Int)) {
	{ n == 0 } |>
		(True()) { (list.reverse(acc), xs) }
		& (False()) {
			xs |>
				([x, ..tail]) { take(tail, n - 1, [x, ..acc]) }
				& ([]) { fail.raise(NeedMore()) }
		}
}

cut = (xs : List(Int), separator : Int) -> (List(Int), List(Int), Bool) {
	go = (rest, acc) {
		rest |>
			([]) { (list.reverse(acc), [], False()) }
			& ([x, ..tail] ? x == separator) {
				(list.reverse(acc), tail, True())
			}
			& ([x, ..tail]) { go(tail, [x, ..acc]) }
	}
	go(xs, [])
}

trim = (xs : List(Int)) -> List(Int) {
	list.reverse(
		list.drop_while(
			list.reverse(list.drop_while(xs, space)),
			space,
		),
	)
}

space = (x : Int) -> Bool { x == 32 || x == 9 }

field_value = (x : Int) -> Bool { x == 9 || x >= 32 && x != 127 }

digit = (x : Int) -> Bool { x >= 48 && x <= 57 }

hex = (x : Int) -> Int {
	x |>
		(n ? n >= 48 && n <= 57) { n - 48 }
		& (n ? n >= 65 && n <= 70) { n - 55 }
		& (n ? n >= 97 && n <= 102) { n - 87 }
		& (_) { -1 }
}

token = (x : Int) -> Bool {
	digit(x) ||
		x >= 65 && x <= 90 ||
		x >= 97 && x <= 122 ||
		list.contains(
			[33, 35, 36, 37, 38, 39, 42, 43, 45, 46, 94, 95, 96, 124, 126],
			x,
		)
}

require = (ok : Bool, why : String) -> () {
	ok |> (True()) { () } & (False()) { fail.raise(BadMessage(why)) }
}

octets = (bits : BitArray) -> List(Int) {
	go = (rest, acc) {
		rest |>
			(<<x, tail:bytes>>) { go(tail, [x, ..acc]) }
			& (_) { list.reverse(acc) }
	}
	go(bits, [])
}

bits = (xs : List(Int)) -> BitArray {
	bit_array.concat(list.map(xs, (x) { <<x>> }))
}

text = (xs : List(Int)) -> String {
	{
		e4_call_arg_0 = bits(xs)
		fail.catch(() { bit_array.to_string(e4_call_arg_0) })
	} |>
		(Ok(s)) { s }
		& (Error(_)) { fail.raise(BadMessage("invalid UTF-8")) }
}

serialize_request = (req : Request) -> BitArray {
	Method(method) = req.method
	serialize(
		string.concat([method, " ", req.target, " HTTP/1.1\r\n"]),
		req.headers,
		req.body,
		req.trailers,
	)
}

serialize_response = (res : Response) -> BitArray {
	Status(status) = res.status
	serialize(
		string.concat(
			["HTTP/1.1 ", int.to_string(status), " ", res.reason, "\r\n"],
		),
		res.headers,
		res.body,
		res.trailers,
	)
}

serialize = (
	first : String,
	hs : AnyHeaders,
	body : BitArray,
	trailers : AnyHeaders
) -> BitArray {
	xs = raw_pairs(hs)
	chunked = header(hs, "transfer-encoding") |>
		(Some(v)) {
			list.last(
				list.map(string.split(v, ","), (part) {
					lowercase(
						text_unchecked(
							trim(octets(<<part:utf8>>)),
						),
					)
				}),
			) ==
				Some("chunked")
		}
		& (None()) { False() }
	with_length = {
		chunked == False() &&
			header(hs, "content-length") == None() &&
			bit_array.bit_size(body) > 0
	} |>
		(True()) {
			list.append(
				xs,
				[
					(
						"Content-Length",
						<<int.to_string(bit_array.bit_size(body) / 8):utf8>>,
					),
				],
			)
		}
		& (False()) { xs }
	lines = header_lines(with_length)
	data = chunked |>
		(False()) { body }
		& (True()) {
			end = header_lines(raw_pairs(trailers))
			prefix = { bit_array.bit_size(body) == 0 } |>
				(True()) { <<>> }
				& (False()) {
					bit_array.concat(
						[
							<<hex_string(bit_array.bit_size(body) / 8):utf8>>,
							<<"\r\n":utf8>>,
							body,
							<<"\r\n":utf8>>,
						],
					)
				}
			bit_array.concat([prefix, <<"0\r\n":utf8>>, end, <<"\r\n":utf8>>])
		}
	bit_array.concat([<<first:utf8>>, lines, <<"\r\n":utf8>>, data])
}

raw_pairs = (hs : AnyHeaders) -> List((String, BitArray)) {
	hs |>
		(Headers(xs)) {
			list.map(xs, (pair) {
				(k, v) = pair
				(k, <<v:utf8>>)
			})
		}
		& (RawHeaders(xs)) { xs }
}

header_lines = (xs : List((String, BitArray))) -> BitArray {
	bit_array.concat(
		list.map(xs, (pair) {
			(k, v) = pair
			bit_array.concat([<<k:utf8>>, <<": ":utf8>>, v, <<"\r\n":utf8>>])
		}),
	)
}

reason = (status : Int) -> String {
	status |>
		(100) { "Continue" }
		& (101) { "Switching Protocols" }
		& (102) { "Processing" }
		& (103) { "Early Hints" }
		& (200) { "OK" }
		& (201) { "Created" }
		& (202) { "Accepted" }
		& (203) { "Non-Authoritative Information" }
		& (204) { "No Content" }
		& (205) { "Reset Content" }
		& (206) { "Partial Content" }
		& (207) { "Multi-Status" }
		& (208) { "Already Reported" }
		& (226) { "IM Used" }
		& (300) { "Multiple Choices" }
		& (301) { "Moved Permanently" }
		& (302) { "Found" }
		& (303) { "See Other" }
		& (304) { "Not Modified" }
		& (307) { "Temporary Redirect" }
		& (308) { "Permanent Redirect" }
		& (400) { "Bad Request" }
		& (401) { "Unauthorized" }
		& (402) { "Payment Required" }
		& (403) { "Forbidden" }
		& (404) { "Not Found" }
		& (405) { "Method Not Allowed" }
		& (406) { "Not Acceptable" }
		& (407) { "Proxy Authentication Required" }
		& (408) { "Request Timeout" }
		& (409) { "Conflict" }
		& (410) { "Gone" }
		& (411) { "Length Required" }
		& (412) { "Precondition Failed" }
		& (413) { "Content Too Large" }
		& (414) { "URI Too Long" }
		& (415) { "Unsupported Media Type" }
		& (416) { "Range Not Satisfiable" }
		& (417) { "Expectation Failed" }
		& (421) { "Misdirected Request" }
		& (422) { "Unprocessable Content" }
		& (423) { "Locked" }
		& (424) { "Failed Dependency" }
		& (425) { "Too Early" }
		& (426) { "Upgrade Required" }
		& (428) { "Precondition Required" }
		& (429) { "Too Many Requests" }
		& (431) { "Request Header Fields Too Large" }
		& (451) { "Unavailable For Legal Reasons" }
		& (500) { "Internal Server Error" }
		& (501) { "Not Implemented" }
		& (502) { "Bad Gateway" }
		& (503) { "Service Unavailable" }
		& (504) { "Gateway Timeout" }
		& (505) { "HTTP Version Not Supported" }
		& (506) { "Variant Also Negotiates" }
		& (507) { "Insufficient Storage" }
		& (508) { "Loop Detected" }
		& (510) { "Not Extended" }
		& (511) { "Network Authentication Required" }
		& (_) { "" }
}

hex_string = (n : Int) -> String {
	chars = "0123456789abcdef"
	go = (x : Int, acc : String) -> String {
		c = string.at(chars, x % 16) |>
			(Some(v)) { v }
			& (None()) { panic("http: invalid hex digit") }
		{ x < 16 } |> (True()) { c <> acc } & (False()) { go(x / 16, c <> acc) }
	}
	go(n, "")
}

lowercase = (s : String) -> String {
	raw = list.map(octets(<<s:utf8>>), (x) {
		{ x >= 65 && x <= 90 } |> (True()) { x + 32 } & (False()) { x }
	})
	{
		e4_call_arg_0 = bits(raw)
		fail.catch(() { bit_array.to_string(e4_call_arg_0) })
	} |>
		(Ok(value)) { value }
		& (Error(_)) { panic("http: invalid internal text") }
}

/// Buffered request handler, built on the incremental body reader.
serve = (listener, handler) {
	serve_stream(listener, (req : Request, reader : (read = _, trailers = _)) {
		body = collect_body(reader.read, [])
		handler(Request(..req, body = body, trailers = reader.trailers()))
	})
}

/// Serve a head and a pull reader; the reader is valid until the handler returns.
serve_stream = (listener, handler) {
	task.scope((scope) { accept_loop(listener, handler, scope) })
}

accept_loop = (listener, handler, scope) {
	resource.scoped(() {
		stream = net.accept(listener)
		// Keep accepting on the listener in a child of the same task scope,
		// while this task handles the connection inside this resource scope.
		// The scope owns `stream`, so it closes when the connection ends.
		task.go(scope, () { accept_loop(listener, handler, scope) })
		fail.catch(() { connection_loop(stream, handler, <<>>) })
		()
	})
}

connection_loop = (stream, handler, buffer) {
	progress : Progress(Request) = fail.catch(() {
		check_head(octets(buffer), 32768)
		parse_request_head(octets(buffer))
	}) |>
		(Ok((req, rest))) { Complete(req, bits(rest)) }
		& (Error(NeedMore())) { More(buffer) }
		& (Error(BadMessage(why))) { Invalid(why) }
	progress |>
		(Invalid(_)) {
			write_server_reply(stream, response(Status(400)), True())
		}
		& (More(_)) {
			bytes = net.read(stream, 65536)
			{ bit_array.bit_size(bytes) == 0 } |>
				(True()) { () }
				& (False()) {
					connection_loop(
						stream,
						handler,
						bit_array.concat([buffer, bytes]),
					)
				}
		}
		& (Complete(req, rest)) {
			result = fail.catch(() {
				task.scope((_) {
					cursor = task.ref(
						BodyCursor(
							buffer = rest,
							framing = request_framing(req.headers),
							trailers = Headers([]),
						),
					)
					reader = (
						read = (max : Int) {
							read_request_piece(stream, cursor, max)
						},
						trailers = () {
							task.update(cursor, (state) {
								(state, state.trailers)
							})
						},
					)
					{ has_token(req.headers, "expect", "100-continue") } |>
						(True()) {
							net.write(
								stream,
								<<"HTTP/1.1 100 Continue\r\n\r\n":utf8>>,
							)
						}
						& (False()) { () }
					res : Response = fail.catch(() { handler(req, reader) }) |>
						(Ok(res)) { res }
						& (Error(BadMessage(why))) {
							fail.raise(BadMessage(why))
						}
						& (Error(_)) { response(Status(500)) }
					drain_body(reader.read)
					tail = task.update(cursor, (state) {
						(state, state.buffer)
					})
					(res, tail)
				})
			})
			result |>
				(Error(BadMessage(_))) {
					write_server_reply(stream, response(Status(400)), True())
				}
				& (Error(error)) { fail.raise(error) }
				& (Ok((res, tail))) {
					closing = has_token(req.headers, "connection", "close") ||
						has_token(res.headers, "connection", "close")
					write_server_reply(stream, res, closing)
					{ closing } |>
						(True()) { () }
						& (False()) { connection_loop(stream, handler, tail) }
				}
		}
}

write_server_reply = (stream, res : Response, closing : Bool) {
	hs = header(res.headers, "content-length") |>
		(Some(_)) { res.headers }
		& (None()) {
			header(res.headers, "transfer-encoding") |>
				(Some(_)) { res.headers }
				& (None()) {
					add_header(
						res.headers,
						"Content-Length",
						int.to_string(bit_array.byte_size(res.body)),
					)
				}
		}
	hs = { closing } |>
		(True()) { add_header(hs, "Connection", "close") }
		& (False()) { hs }
	net.write(
		stream,
		serialize_response(
			Response(
				status = res.status,
				reason = res.reason,
				headers = hs,
				body = res.body,
				trailers = res.trailers,
			),
		),
	)
}

Remaining = (Int)
ChunkSize = ()
ChunkData = (Int)
ChunkEnd = ()
ChunkTrailers = ()
BodyDone = ()
BodyFraming = Remaining
	| ChunkSize
	| ChunkData
	| ChunkEnd
	| ChunkTrailers
	| BodyDone

BodyCursor = (buffer = BitArray, framing = BodyFraming, trailers = AnyHeaders)

request_framing = (hs : AnyHeaders) -> BodyFraming {
	validate_framing(hs)
	transfer_codings(hs) |>
		([]) {
			header(hs, "content-length") |>
				(None()) { Remaining(0) }
				& (Some(value)) {
					string.split(value, ",") |>
						([first, .._]) {
							Remaining(
								parse_length(
									text_unchecked(
										trim(octets(<<first:utf8>>)),
									),
								),
							)
						}
						& (_) { panic("http: empty length split") }
				}
		}
		& (codings) {
			require(
				list.last(codings) == Some("chunked"),
				"invalid transfer-encoding",
			)
			ChunkSize()
		}
}

read_request_piece = (stream, cursor : task.Ref(BodyCursor), max : Int) {
	require(max > 0, "body read size must be positive")
	state = task.update(cursor, (state) { (state, state) })
	(piece, next) = body_piece(stream, state, max)
	task.update(cursor, (_) { (next, ()) })
	piece
}

body_more = (stream, state : BodyCursor) {
	bytes = net.read(stream, 65536)
	require(bit_array.bit_size(bytes) > 0, "unexpected end of request body")
	BodyCursor(..state, buffer = bit_array.concat([state.buffer, bytes]))
}

body_piece = (stream, state : BodyCursor, max : Int) {
	state.framing |>
		(BodyDone()) { (<<>>, state) }
		& (Remaining(0)) { (<<>>, BodyCursor(..state, framing = BodyDone())) }
		& (Remaining(n) | ChunkData(n)) {
			{ bit_array.bit_size(state.buffer) == 0 } |>
				(True()) { body_piece(stream, body_more(stream, state), max) }
				& (False()) {
					available = bit_array.byte_size(state.buffer)
					count = int.min(int.min(n, max), available)
					(part, rest) = split_bytes(state.buffer, count)
					framing = state.framing |>
						(Remaining(_)) { Remaining(n - count) }
						& (ChunkData(_)) {
							{ n == count } |>
								(True()) { ChunkEnd() }
								& (False()) { ChunkData(n - count) }
						}
						& (_) { panic("http: invalid body data state") }
					(
						part,
						BodyCursor(..state, buffer = rest, framing = framing),
					)
				}
		}
		& (ChunkSize()) {
			fail.catch(() { line(octets(state.buffer)) }) |>
				(Error(NeedMore())) {
					require(
						bit_array.byte_size(state.buffer) <= 32768,
						"chunk line too large",
					)
					body_piece(stream, body_more(stream, state), max)
				}
				& (Error(error)) { fail.raise(error) }
				& (Ok((line, rest))) {
					size = chunk_size(line)
					framing = { size == 0 } |>
						(True()) { ChunkTrailers() }
						& (False()) { ChunkData(size) }
					body_piece(
						stream,
						BodyCursor(
							..state,
							buffer = bits(rest),
							framing = framing,
						),
						max,
					)
				}
		}
		& (ChunkEnd()) {
			{ bit_array.byte_size(state.buffer) < 2 } |>
				(True()) { body_piece(stream, body_more(stream, state), max) }
				& (False()) {
					state.buffer |>
						(<<13, 10, rest:bits>>) {
							body_piece(
								stream,
								BodyCursor(
									..state,
									buffer = rest,
									framing = ChunkSize(),
								),
								max,
							)
						}
						& (_) {
							fail.raise(BadMessage("invalid chunk terminator"))
						}
				}
		}
		& (ChunkTrailers()) {
			fail.catch(() { read_headers(octets(state.buffer), []) }) |>
				(Error(NeedMore())) {
					check_head(octets(state.buffer), 32768)
					body_piece(stream, body_more(stream, state), max)
				}
				& (Error(error)) { fail.raise(error) }
				& (Ok((trailers, rest))) {
					valid_trailers(trailers)
					(
						<<>>,
						BodyCursor(
							buffer = bits(rest),
							framing = BodyDone(),
							trailers = trailers,
						),
					)
				}
		}
}

split_bytes = (buffer : BitArray, count : Int) -> (BitArray, BitArray) {
	buffer |>
		(<<part:bytes(count), rest:bits>>) { (part, rest) }
		& (_) { panic("http: invalid body slice") }
}

collect_body = (read, acc : List(BitArray)) {
	piece = read(65536)
	{ bit_array.bit_size(piece) == 0 } |>
		(True()) { bit_array.concat(list.reverse(acc)) }
		& (False()) { collect_body(read, [piece, ..acc]) }
}

drain_body = (read) {
	{ bit_array.bit_size(read(65536)) == 0 } |>
		(True()) { () }
		& (False()) { drain_body(read) }
}

// Target providers capture transport services; callers retain one principal type.
ResponseStream = { (
	head = Response,
	read = (Int) <- (
		Fail(HttpError),
		requests.Await,
		requests.Owner,
		task.Scheduler,
		task.Runner,
	) -> BitArray,
	close = () <- (
		requests.Await,
		requests.Owner,
		task.Scheduler,
		task.Runner,
	) -> (),
) }

ClientFunctions = { (
	stream = (Request) <- (
		Fail(HttpError),
		requests.Await,
		requests.Owner,
		resource.Scope,
		task.Scheduler,
		task.Runner,
	) -> ResponseStream,
	send = (Request) <- (
		Fail(HttpError),
		requests.Await,
		requests.Owner,
		resource.Scope,
		task.Scheduler,
		task.Runner,
	) -> Response,
	close = () <- (
		requests.Await,
		requests.Owner,
		task.Scheduler,
		task.Runner,
	) -> (),
) }

Transport = (
	stream = (Request) <- (
		Fail(HttpError),
		requests.Await,
		requests.Owner,
		resource.Scope,
		task.Scheduler,
		task.Runner,
	) -> ResponseStream,
	send = (Request) <- (
		Fail(HttpError),
		requests.Await,
		requests.Owner,
		resource.Scope,
		task.Scheduler,
		task.Runner,
	) -> Response,
	close = () <- (
		requests.Await,
		requests.Owner,
		task.Scheduler,
		task.Runner,
	) -> (),
)

Client = (
	make = () <- (
		requests.Await,
		requests.Owner,
		resource.Scope,
		task.Scheduler,
		task.Runner,
	) -> Transport,
)

/// Builds the native client from the platform's `net.Net` and `tls.Tls`.
/// Each connection it opens belongs to the `resource.Scope` current at the
/// send or stream call, so a caller never has to close it.
native_client = () <- (n : net.Net, t : tls.Tls) {
	Client(
		make = () {
			provider : (send = _, close = _) = network_client()
			Transport(
				stream = (req) {
					{
						res : Response = provider.send(req)
						cursor = task.ref(res.body)
						(
							head = res,
							read = (max) {
								{ max <= 0 } |>
									(True()) {
										fail.raise(
											Protocol("invalid read size"),
										)
									}
									& (False()) { () }
								task.update(cursor, (body) {
									size = bit_array.byte_size(body)
									count = { max < size } |>
										(True()) { max }
										& (False()) { size }
									body |>
										(<<part:bytes(count), rest:bits>>) {
											(rest, part)
										}
										& (_) {
											panic(
												"http: invalid buffered body extent",
											)
										}
								})
							},
							close = () { () },
						)
					} <- (n, t)
				},
				send = (req) {
					{
						// Keep the raw service bindings across suspension.
						res = provider.send(req)
						res
					} <- (n, t)
				},
				close = () {
					{
						closed = provider.close()
						closed
					} <- (n, t)
				},
			)
		},
	)
}

/// Makes a client's three functions. Its transport handles belong to the
/// `resource.Scope` current at each call, so a caller does not need to call
/// `close`; `close` remains for releasing a connection pool early.
client = () <- (c : Client) -> ClientFunctions {
	t = c.make()
	(stream = t.stream, send = t.send, close = t.close)
}

send = (req : Request) -> Response {
	// A request is a complete Response, so its transport handles live only
	// for this send. The scope closes them, also on an error or a cancel.
	resource.scoped(() {
		provider = client()
		provider.send(req)
	})
}

fetch_error = (code : String) {
	string.split(code, ":") |>
		(["dns", .._]) { fail.raise(Dns(code)) }
		& (["protocol", .._]) { fail.raise(Protocol(code)) }
		& (_) { fail.raise(Connect(code)) }
}

fetch_reply : <A, N>(() <- (Fail(String), ..N) -> A) <- (
	Fail(HttpError),
	..N,
) -> A = (body) {
	fail.catch(body) |>
		(Ok(value)) { value }
		& (Error(code)) { fetch_error(code) }
}

fetch_headers = (pairs : List(String)) -> List((String, String)) {
	pairs |>
		([name, value, ..rest]) { [(name, value), ..fetch_headers(rest)] }
		& (_) { [] }
}

fetch_open = (req : Request) {
	Method(method) = req.method
	hs = req.headers |>
		(Headers(pairs)) { pairs }
		& (RawHeaders(pairs)) {
			list.map(pairs, (pair) {
				(name, value) = pair
				(
					name,
					fail.catch(() { bit_array.to_string(value) }) |>
						(Ok(text)) { text }
						& (Error(_)) {
							fail.raise(Protocol("invalid header UTF-8"))
						},
				)
			})
		}
	encoded = list.fold(hs, "", (acc, pair) {
		(name, value) = pair
		acc <> name <> "\u{0}" <> value <> "\u{0}"
	})
	id = fetch_reply(() { fetch.open(method, req.target, encoded, req.body) })
	id
}

fetch_stream = (req : Request) <- (f : fetch.Fetch) {
	id = fetch_open(req)
	// The host context also owns the response if this task is cancelled.
	status = fetch_reply(() { fetch.status(id) })
	encoded = fetch_reply(() { fetch.headers(id) })
	hs = Headers(fetch_headers(string.split(encoded, "\u{0}")))
	(
		head = Response(
			status = Status(status),
			reason = reason(status),
			headers = hs,
			body = <<>>,
			trailers = Headers([]),
		),
		read = (max) { fetch_reply(() { fetch.read(id, max) }) <- (f) },
		close = () { fetch.close(id) <- (f) },
	)
}

/// Builds a client over the platform's `fetch.Fetch`. Each response it opens
/// belongs to the `resource.Scope` current at the send or stream call, so a
/// caller never has to close it.
fetch_client = () <- (f : fetch.Fetch) {
	Client(
		make = () {
			Transport(
				stream = (req) {
					{
						// Keep Fetch across suspension; task services still come from the caller.
						reader : (
							head = Response,
							read = _,
							close = _,
						) = fetch_stream(req)
						reader
					} <- (f)
				},
				send = (req) {
					{
						// Buffer the whole body inside a scope that owns the
						// fetch response, so it closes before this send returns.
						resource.scoped(() {
							reader : (
								head = Response,
								read = _,
								close = _,
							) = fetch_stream(req)
							h = reader.head
							Response(
								status = h.status,
								reason = h.reason,
								headers = h.headers,
								body = collect_body(reader.read, []),
								trailers = h.trailers,
							)
						})
					} <- (f)
				},
				close = () { () },
			)
		},
	)
}

/// Opens a response stream owned by the current `resource.Scope`: read it
/// before that scope ends, and the scope closes it. The caller does not
/// close it. A stream cannot outlive the scope that owns it.
send_stream = (req : Request) -> ResponseStream { client().stream(req) }

/// A provider is a record containing a send function, so callers can replace it.
network_client = () {
	pool = task.ref(Pool(idle = [], released = []))
	(send = (req) { follow(pool, req, 0) }, close = () { close_client(pool) })
}

Plain = (net.Stream)
Secure = (tls.Stream)
Connection = Plain | Secure

Idle = (
	secure = Bool,
	host = String,
	port = Int,
	connection = Connection,
	buffer = BitArray,
)

Pool = (idle = List(Idle), released = List(Key(())))

PeerClosed = ()

close_connection = (connection : Connection) {
	connection |>
		(Plain(stream)) { net.close_stream(stream) }
		& (Secure(stream)) { tls.close(stream) }
}

// Releases the idle pooled connections early. The scope that owns them closes
// them anyway; this only returns capacity sooner.
close_client = (pool : task.Ref(Pool)) {
	idle = task.update(pool, (state) {
		(Pool(idle = [], released = state.released), state.idle)
	})
	list.each(idle, (entry) { close_connection(entry.connection) })
}

pool_take = (idle : List(Idle), secure : Bool, host : String, port : Int) -> (
	List(Idle),
	Option(Idle),
) {
	idle |>
		([]) { ([], None()) }
		& ([entry, ..rest]) {
			{
				entry.secure == secure &&
					entry.host == host &&
					entry.port == port
			} |>
				(True()) { (rest, Some(entry)) }
				& (False()) {
					(next, found) = pool_take(rest, secure, host, port)
					([entry, ..next], found)
				}
		}
}

get = (url : String) -> Response { send(request(Method("GET"), url)) }

post = (url : String, body : BitArray) -> Response {
	send(
		Request(
			method = Method("POST"),
			target = url,
			headers = Headers([]),
			body = body,
			trailers = Headers([]),
		),
	)
}

_body_text_result = (res : Response) -> Result(String, ()) {
	fail.catch(() { bit_array.to_string(res.body) }) |>
		(Ok(text)) { Ok(text) }
		& (Error(_)) { Error(()) }
}

follow = (pool : task.Ref(Pool), req : Request, count : Int) {
	{ count > 10 } |>
		(True()) { fail.raise(Protocol("too many redirects")) }
		& (False()) {
			res = send_once(pool, req)
			Status(code) = res.status
			(header(res.headers, "location"), code) |>
				(
					(Some(location), c)
					? c == 301 || c == 302 || c == 303 || c == 307 || c == 308
				) {
					base = fail.catch(() { uri.parse(req.target) }) |>
						(Ok(value)) { value }
						& (Error(_)) { fail.raise(Protocol("invalid URL")) }
					next = fail.catch(() { uri.parse(location) }) |>
						(Ok(value)) { value }
						& (Error(_)) {
							fail.raise(Protocol("invalid redirect"))
						}
					url = fail.catch(() { uri.resolve(base, next) }) |>
						(Ok(value)) { uri.to_string(value) }
						& (Error(_)) {
							fail.raise(Protocol("invalid redirect"))
						}
					Method(method) = req.method
					drop_body = c == 301 || c == 302 || c == 303
					change = method != "HEAD" && method != "GET" && drop_body
					change |>
						(True()) {
							follow(
								pool,
								Request(
									method = Method("GET"),
									target = url,
									headers = redirect_headers(
										req.headers,
										base,
										next,
										True(),
									),
									body = <<>>,
									trailers = Headers([]),
								),
								count + 1,
							)
						}
						& (False()) {
							follow(
								pool,
								Request(
									method = req.method,
									target = url,
									headers = redirect_headers(
										req.headers,
										base,
										next,
										drop_body,
									),
									body = { drop_body } |>
										(True()) { <<>> }
										& (False()) { req.body },
									trailers = { drop_body } |>
										(True()) { Headers([]) }
										& (False()) { req.trailers },
								),
								count + 1,
							)
						}
				}
				& (_) { res }
		}
}

redirect_headers = (
	hs : AnyHeaders,
	base,
	next,
	drop_body : Bool
) -> AnyHeaders {
	resolved = fail.catch(() { uri.resolve(base, next) }) |>
		(Ok(value)) { value }
		& (Error(_)) { panic("http: invalid resolved redirect") }
	changed = uri.parts(base).authority != uri.parts(resolved).authority
	RawHeaders(
		list.filter(raw_pairs(hs), (pair) {
			(name, _) = pair
			name = lowercase(name)
			{
				changed &&
					{
						name == "authorization" ||
							name == "cookie" ||
							name == "proxy-authorization" ||
							name == "host"
					}
			} ==
				False() &&
				{
					drop_body &&
						{
							name == "content-length" ||
								name == "content-type" ||
								name == "transfer-encoding"
						}
				} ==
					False()
		}),
	)
}

send_once = (pool : task.Ref(Pool), req : Request) {
	u = fail.catch(() { uri.parse(req.target) }) |>
		(Ok(value)) { value }
		& (Error(_)) { fail.raise(Protocol("invalid URL")) }
	parts = uri.parts(u)
	secure = parts.scheme |>
		(Some("http")) { False() }
		& (Some("https")) { True() }
		& (_) { fail.raise(Protocol("invalid URL scheme")) }
	authority = parts.authority |>
		(Some(value)) { value }
		& (None()) { fail.raise(Protocol("missing host")) }
	hostname = authority.host |>
		(uri.RegName(value)) { value }
		& (uri.IpLiteral(value)) { value }
	port = authority.port |>
		(Some(value)) {
			fail.catch(() { int.parse(value) }) |>
				(Ok(number) ? number > 0 && number < 65536) { number }
				& (_) { fail.raise(Protocol("invalid port")) }
		}
		& (None()) { secure |> (True()) { 443 } & (False()) { 80 } }
	path = { parts.path == "" } |> (True()) { "/" } & (False()) { parts.path }
	target = parts.query |> (Some(q)) { "\(path)?\(q)" } & (None()) { path }
	host_header = authority.port |>
		(Some(p)) { "\(hostname):\(p)" }
		& (None()) { hostname }
	hs = header(req.headers, "host") |>
		(Some(_)) { req.headers }
		& (None()) { add_header(req.headers, "Host", host_header) }
	wire = serialize_request(
		Request(
			method = req.method,
			target = target,
			headers = hs,
			body = req.body,
			trailers = req.trailers,
		),
	)
	cached = task.update(pool, (state) {
		(rest, found) = pool_take(state.idle, secure, lowercase(hostname), port)
		(Pool(idle = rest, released = state.released), found)
	})
	result = cached |>
		(None()) {
			fail.catch(() {
				exchange(
					pool,
					Idle(
						secure = secure,
						host = lowercase(hostname),
						port = port,
						connection = dial(secure, hostname, port),
						buffer = <<>>,
					),
					req,
					wire,
				)
			})
		}
		& (Some(entry)) {
			fail.catch(() { exchange(pool, entry, req, wire) }) |>
				(Error(PeerClosed()) | Error(Connect(_)) | Error(Tls(_))) {
					fail.catch(() {
						exchange(
							pool,
							Idle(
								secure = secure,
								host = lowercase(hostname),
								port = port,
								connection = dial(secure, hostname, port),
								buffer = <<>>,
							),
							req,
							wire,
						)
					})
				}
				& (other) { other }
		}
	result |>
		(Ok(res)) { res }
		& (Error(PeerClosed())) {
			fail.raise(Protocol("unexpected end of response"))
		}
		& (Error(error)) { fail.raise(error) }
}

dial = (secure : Bool, hostname : String, port : Int) {
	fail.catch(() { net.resolve(hostname) }) |>
		(Ok(_)) { () }
		& (
			Error(
				net.NetError(
					operation = operation,
					endpoint = endpoint,
					code = code,
				),
			)
		) { fail.raise(Dns(code)) }
	stream = fail.catch(() { net.connect(hostname, port) }) |>
		(Ok(value)) { value }
		& (
			Error(
				net.NetError(
					operation = operation,
					endpoint = endpoint,
					code = code,
				),
			)
		) { fail.raise(Connect(code)) }
	secure |>
		(False()) { Plain(stream) }
		& (True()) {
			fail.catch(() {
				tls.connect(
					stream,
					hostname,
					(..tls.options(), alpn = ["http/1.1"]),
				)
			}) |>
				(Ok(value)) { Secure(value) }
				& (Error(tls.TlsError(stage = stage, reason = reason))) {
					net.close_stream(stream)
					fail.raise(Tls(reason))
				}
		}
}

exchange = (
	pool : task.Ref(Pool),
	entry : Idle,
	req : Request,
	wire : BitArray
) {
	lease : Key(()) = key.new()
	resource.ensure(
		() {
			transport : (read = _, write = _) = entry.connection |>
				(Plain(stream)) { net_transport(stream) }
				& (Secure(stream)) { tls_transport(stream) }
			transport.write(wire)
			(res, rest, eof) = read_reply(transport, req.method, entry.buffer)
			Status(code) = res.status
			Method(method) = req.method
			reusable = eof == False() &&
				code >= 200 &&
				method != "CONNECT" &&
				has_token(req.headers, "connection", "close") == False() &&
				has_token(res.headers, "connection", "close") == False()
			{ reusable } |>
				(True()) {
					task.update(pool, (state) {
						(
							Pool(
								idle = [
									Idle(..entry, buffer = rest),
									..state.idle,
								],
								released = [lease, ..state.released],
							),
							(),
						)
					})
				}
				& (False()) { () }
			res
		},
		() {
			released = task.update(pool, (state) {
				(
					Pool(
						idle = state.idle,
						released = list.filter(state.released, (key) {
							key != lease
						}),
					),
					list.contains(state.released, lease),
				)
			})
			{ released } |>
				(True()) { () }
				& (False()) { close_connection(entry.connection) }
		},
	)
}

read_reply = (transport : (read = _, write = _), method, buffer) {
	read_progress(transport, method, buffer, False())
}

read_progress = (transport : (read = _, write = _), method, buffer, eof) {
	feed_response_for(<<>>, buffer, method, eof, 32768) |>
		(Complete(res, rest)) {
			Status(code) = res.status
			{ code >= 100 && code < 200 && code != 101 } |>
				(True()) { read_progress(transport, method, rest, eof) }
				& (False()) { (res, rest, eof) }
		}
		& (Invalid(why)) { fail.raise(Protocol(why)) }
		& (More(next)) {
			eof |>
				(True()) {
					{ bit_array.bit_size(next) == 0 } |>
						(True()) { fail.raise(PeerClosed()) }
						& (False()) {
							fail.raise(Protocol("unexpected end of response"))
						}
				}
				& (False()) {
					bytes = transport.read(65536)
					read_progress(
						transport,
						method,
						bit_array.concat([next, bytes]),
						bit_array.bit_size(bytes) == 0,
					)
				}
		}
}

InvalidText = ()
InvalidJson = (json.JsonError)
InvalidSchema = (schema.SchemaError)
BodyError = InvalidText | InvalidJson | InvalidSchema

_body_json_result = (res : Response) -> Result(json.Json, BodyError) {
	_body_text_result(res) |>
		(Error(_)) { Error(InvalidText()) }
		& (Ok(text)) {
			fail.catch(() { json.parse(text) }) |>
				(Ok(value)) { Ok(value) }
				& (Error(error)) { Error(InvalidJson(error)) }
		}
}

_body_decode_result = <A>(
	res : Response,
	codec : schema.Schema(A, schema.SchemaError)
) -> Result(A, BodyError) {
	_body_json_result(res) |>
		(Error(error)) { Error(error) }
		& (Ok(value)) {
			fail.catch(() { schema.decode(codec, value) }) |>
				(Ok(decoded)) { Ok(decoded) }
				& (Error(error)) { Error(InvalidSchema(error)) }
		}
}

/// Send with a provider's send function, as `client().send`; a caller may
/// give any function of this type in its place.
send_with = <N>(send : (Request) <- N -> Response, req : Request) -> Response {
	send(req)
}

/// `send_with`, failing with `Timeout` when no response comes in time.
send_timeout = <N>(
	send : (Request) <- (Fail(HttpError), ..N) -> Response,
	req : Request,
	duration_ns : Int
) {
	task.race(
		() { send(req) },
		() {
			clock.sleep_ns(duration_ns)
			fail.raise(Timeout())
		},
	)
}

/// Match a method and slash-separated path; segments prefixed with ':' bind parameters.
route = (method : Method, pattern : String, req : Request) -> Option(
	List((String, String)),
) {
	{ method == req.method } |>
		(False()) { None() }
		& (True()) {
			path = string.split(req.target, "?") |>
				([first, .._]) { first }
				& ([]) { panic("http: split returned no segments") }
			match_segments(string.split(pattern, "/"), string.split(path, "/"))
		}
}

match_segments = (pattern : List(String), path : List(String)) -> Option(
	List((String, String)),
) {
	(pattern, path) |>
		(([], [])) { Some([]) }
		& (([p, ..ps], [v, ..vs])) {
			string.starts_with(p, ":") |>
				(True()) {
					match_segments(ps, vs) |>
						(Some(rest)) {
							Some([(string.drop_start(p, 1), v), ..rest])
						}
						& (None()) { None() }
				}
				& (False()) {
					{ p == v } |>
						(True()) { match_segments(ps, vs) }
						& (False()) { None() }
				}
		}
		& (_) { None() }
}

net_transport = (stream) {
	(
		read = (max) {
			fail.catch(() { net.read(stream, max) }) |>
				(Ok(value)) { value }
				& (
					Error(
						net.NetError(
							operation = operation,
							endpoint = endpoint,
							code = code,
						),
					)
				) { fail.raise(Connect(code)) }
		},
		write = (bytes) {
			fail.catch(() { net.write(stream, bytes) }) |>
				(Ok(value)) { value }
				& (
					Error(
						net.NetError(
							operation = operation,
							endpoint = endpoint,
							code = code,
						),
					)
				) { fail.raise(Connect(code)) }
		},
	)
}

tls_transport = (stream) {
	(
		read = (max) {
			fail.catch(() { tls.read(stream, max) }) |>
				(Ok(value)) { value }
				& (Error(tls.TlsError(stage = stage, reason = reason))) {
					fail.raise(Tls(reason))
				}
		},
		write = (bytes) {
			fail.catch(() { tls.write(stream, bytes) }) |>
				(Ok(value)) { value }
				& (Error(tls.TlsError(stage = stage, reason = reason))) {
					fail.raise(Tls(reason))
				}
		},
	)
}

has_token = (hs : AnyHeaders, name : String, value : String) -> Bool {
	list.any(headers(hs, name), (line) {
		list.any(string.split(line, ","), (part) {
			lowercase(
				text_unchecked(
					trim(octets(<<part:utf8>>)),
				),
			) ==
				value
		})
	})
}

/// Reports failure through `Fail(uri.CodecError)`.
parse_query = (query : String) -> List((String, String)) {
	fail.from_result(_parse_query_result(query))
}

/// Reports failure through `Fail(())`.
body_text = (res : Response) -> String {
	fail.from_result(_body_text_result(res))
}

/// Reports failure through `Fail(BodyError)`.
body_json = (res : Response) -> json.Json {
	fail.from_result(_body_json_result(res))
}

/// Reports failure through `Fail(BodyError)`.
body_decode = <A>(
	res : Response,
	codec : schema.Schema(A, schema.SchemaError)
) -> A { fail.from_result(_body_decode_result(res, codec)) }
