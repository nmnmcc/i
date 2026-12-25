// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// How a call of gRPC ends: a code, a text for a person, and details for a program, which are messages of Protocol
// Buffers. They are headers, which come after the last message.

(
	std/arrays,
	(Bytes) = std/bytes,
	(if, show) = std/core,
	std/encoding,
	(catch, or_panic) = std/failures,
	std/http,
	(#None, #Some, Option) = std/options,
	std/protobuf,
	std/regex,
	(#Error, #Ok) = std/results,
	std/schema,
	std/strings,
	std/time,
)

(
	#Status(..),
	#Detail(..),
	ok,
	failure,
	name_of,
	code_of,
	code_of_gateway,
	http_status,
	headers_of,
	status_of,
	invalid,
	issues_of,
	time_limit,
)

// 'code' is 0 if the call succeeded.
#Status = (code = Int, message = String, details = Array[#Detail])

// A message of the type with this whole name.
#Detail = (type = String, value = Bytes)

ok = #Status(code = 0, message = "", details = arrays.of())

// Ends the call with a status that has no details.
failure = (code : Int, message : String) <- (fail : #Fail[#Status]) -> Never {
	fail.raise(#Status(code = code, message = message, details = arrays.of()))
}

// ---- Codes ----

names = arrays.of(
	"OK",
	"CANCELLED",
	"UNKNOWN",
	"INVALID_ARGUMENT",
	"DEADLINE_EXCEEDED",
	"NOT_FOUND",
	"ALREADY_EXISTS",
	"PERMISSION_DENIED",
	"RESOURCE_EXHAUSTED",
	"FAILED_PRECONDITION",
	"ABORTED",
	"OUT_OF_RANGE",
	"UNIMPLEMENTED",
	"INTERNAL",
	"UNAVAILABLE",
	"DATA_LOSS",
	"UNAUTHENTICATED",
)

name_of = (code : Int) -> String { options.default_value(arrays.get(names, code), show(code)) }

// The code for a status of HTTP, which is what the errors of a procedure have.
code_of =
	  (400) { 3 }
	& (401) { 16 }
	& (403) { 7 }
	& (_ : 404 | 410) { 5 }
	& (_ : 405 | 501) { 12 }
	& (_ : 408 | 504) { 4 }
	& (409) { 6 }
	& (_ : 413 | 429) { 8 }
	& (416) { 11 }
	& (499) { 1 }
	& (503) { 14 }
	& (status : Int) -> Int { @if(status >= 400 && status < 500, 9, 13) }

// The code for a response without one, which comes from something between the two sides.
code_of_gateway =
	  (400) { 13 }
	& (401) { 16 }
	& (403) { 7 }
	& (404) { 12 }
	& (_ : 429 | 502 | 503 | 504) { 14 }
	& (_ : Int) -> Int { 2 }

// The status of HTTP for a code. A server says of a procedure that it does not know that it is not implemented.
http_status =
	  (0) { 200 }
	& (1) { 499 }
	& (3) { 400 }
	& (4) { 504 }
	& (_ : 5 | 12) { 404 }
	& (_ : 6 | 10) { 409 }
	& (7) { 403 }
	& (8) { 429 }
	& (9) { 422 }
	& (11) { 416 }
	& (14) { 503 }
	& (16) { 401 }
	& (_ : Int) -> Int { 500 }

// ---- Headers ----

#Any = (type_url = String, value = Bytes)

#Whole = (code = Int, message = String, details = Array[#Any])

// 'google.rpc.Status'.
whole = protobuf.message(@schema.of(#Whole(
	code    = schema.int,
	message = schema.string,
	details = schema.array(@schema.of(#Any(type_url = schema.string, value = schema.bytes))),
)))

prefix = "type.googleapis.com/"

headers_of = (status : #Status) -> Array[(String, String)] {
	details = () -> String {
		all = arrays.map(status.details, (detail : #Detail) -> #Any { #Any(type_url = prefix <> detail.type, value = detail.value) })
		data = or_panic(() { protobuf.encode(whole, #Whole(code = status.code, message = status.message, details = all)) })
		strings.replace(encoding.to_base64(data), "=", "")
	}
	arrays.concat(arrays.of(
		arrays.of(("grpc-status", show(status.code))),
		@if(status.message == "", arrays.of(), arrays.of(("grpc-message", percent_encoded(status.message)))),
		@if(arrays.is_empty(status.details), arrays.of(), arrays.of(("grpc-status-details-bin", details()))),
	))
}

// The status that headers have, if there is one.
status_of = (headers : Array[(String, String)]) -> Option[#Status] {
	named = (name : String) -> Option[String] {
		arrays.find(headers, (header : (String, String)) -> Bool { strings.to_lower(header.0) == name })
		|> options.map((header : (String, String)) -> String { header.1 })
	}
	options.map(named("grpc-status"), (text : String) -> #Status {
		code = strings.parse_int(text) |> options.default_value(2)
		message = named("grpc-message")
			|> options.map((message : String) -> String { options.default_value(encoding.from_url(message), message) })
			|> options.default_value("")
		found = options.bind(named("grpc-status-details-bin"), (encoded : String) -> Option[#Whole] {
			options.bind(from_base64(encoded), (data : Bytes) -> Option[#Whole] {
				catch(() { protobuf.decode(whole, data) }) |> (#Ok(found)) { #Some(found) } & (#Error(_)) { #None() }
			})
		})
		// Details of another code are not those of this status.
		details = found
			|> (#Some(whole) ? whole.code == code) {
				arrays.map(whole.details, (any : #Any) -> #Detail {
					#Detail(type = options.default_value(arrays.last(strings.split(any.type_url, "/")), ""), value = any.value)
				})
			}
			 & (_) { arrays.of() }
		#Status(code = code, message = message, details = details)
	})
}

from_base64 = (encoded : String) -> Option[Bytes] {
	encoding.from_base64(encoded <> strings.repeat("=", { 4 - strings.length(encoded) % 4 } % 4))
}

// Only what no header can hold is written as '%' and two digits.
percent_encoded = (text : String) -> String {
	regex.replace_with(text, "[^ -$&-~]+", (found : regex.#Match) -> String { encoding.to_url(found.text) })
}

// ---- Input that does not fit ----

#Violation = (field = String, description = String)

// 'google.rpc.BadRequest'.
bad_request = protobuf.message(@schema.of((
	field_violations = schema.array(@schema.of(#Violation(field = schema.string, description = schema.string))),
)))

invalid = (issues : Array[schema.#Issue]) -> #Status {
	violations = arrays.map(issues, (issue : schema.#Issue) -> #Violation { #Violation(field = issue.path, description = issue.message) })
	#Status(code = 3, message = schema.report(issues), details = arrays.of(
		#Detail(type = "google.rpc.BadRequest", value = or_panic(() { protobuf.encode(bad_request, (field_violations = violations)) })),
	))
}

// What is wrong with an input, if this is what a status says.
issues_of = (status : #Status) -> Option[Array[schema.#Issue]] {
	arrays.find(status.details, (detail : #Detail) -> Bool { status.code == 3 && detail.type == "google.rpc.BadRequest" })
	|> options.bind((detail : #Detail) -> Option[Array[schema.#Issue]] {
		catch(() { protobuf.decode(bad_request, detail.value) })
		|> (#Ok(found)) {
			#Some(arrays.map(found.field_violations, (one : #Violation) -> schema.#Issue { schema.#Issue(path = one.field, message = one.description) }))
		}
		 & (#Error(_)) { #None() }
	})
}

// ---- Time ----

// How long the caller waits, as the header 'grpc-timeout' says: at most 8 digits and a letter.
time_limit = (request : http.#Request) <- (_ : #Fail[#Status]) -> Option[time.#Duration] {
	options.map(http.header(request, "grpc-timeout"), (text : String) -> time.#Duration {
		number = regex.is_match(text, "^[0-9]{1,8}[HMSmun]$")
			|> (#True()) { options.default_value(strings.parse_int(strings.take(text, strings.length(text) - 1)), 0) }
			 & (#False()) { failure(3, "'" <> text <> "' is not a time.") }
		strings.skip(text, strings.length(text) - 1)
		|> ("H") { time.hours(number) }
		 & ("M") { time.minutes(number) }
		 & ("S") { time.seconds(number) }
		 & ("m") { time.milliseconds(number) }
		 & ("u") { time.milliseconds(number / 1000) }
		 & (_) { time.milliseconds(number / 1000000) }
	})
}
