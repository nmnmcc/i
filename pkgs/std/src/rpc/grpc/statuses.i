// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// How a call of gRPC ends: a code, a text for a person, and details for a program, which are messages of Protocol
// Buffers. They are headers, which come after the last message.
//
// Not for other packages: import 'std/rpc/grpc'.

(
	std/collections/arrays,
	(if, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/protobuf,
	std/data/regex,
	std/data/schemas,
	std/data/strings,
	(catch, or_panic, raise) = std/failures,
	std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	std/system/time,
)

(
	#Status(..),
	#Detail(..),
	ok,
	failure,
	unknown,
	invalid_argument,
	deadline_exceeded,
	not_found,
	resource_exhausted,
	unimplemented,
	internal,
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

// A #Status is how a call ends. 'code' is 0 if it succeeded.
#Status = (code = Int, message = String, details = Array[#Detail])

// A #Detail is a message of the type with this whole name.
#Detail = (type = String, value = Bytes)

// ok is the status of a call that succeeded.
ok = #Status(code = 0, message = "", details = arrays.of())

// failure ends the call with a status that has no details.
failure = (code : Int, message : String) <- (_ : #Fail[#Status]) -> Never {
	raise(#Status(code = code, message = message, details = arrays.of()))
}

// ---- Codes ----

// unknown is the code of an error that no other code describes.
unknown = 2

// invalid_argument is the code of a call whose input does not fit.
invalid_argument = 3

// deadline_exceeded is the code of a call whose time is over.
deadline_exceeded = 4

// not_found is the code of a name that nothing has.
not_found = 5

// resource_exhausted is the code of what is over a limit.
resource_exhausted = 8

// unimplemented is the code of what a server does not do.
unimplemented = 12

// internal is the code of a defect of one of the two sides.
internal = 13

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

// name_of returns the name of a code, such as "NOT_FOUND", or its digits if it has none.
name_of = (code : Int) -> String { options.default_value(arrays.get(names, code), show(code)) }

// code_of returns the code for a status of HTTP, which is what the errors of a procedure have.
code_of : (Int) -> Int =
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
	& (status) { @if(status >= 400 && status < 500, 9, 13) }

// code_of_gateway returns the code for a response without one, which comes from something between the two sides.
code_of_gateway : (Int) -> Int =
	  (400) { 13 }
	& (401) { 16 }
	& (403) { 7 }
	& (404) { 12 }
	& (_ : 429 | 502 | 503 | 504) { 14 }
	& (_) { 2 }

// http_status returns the status of HTTP for a code. A server says of a procedure that it does not know that it is not
// implemented.
http_status : (Int) -> Int =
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
	& (_) { 500 }

// ---- Headers ----

#Any = (type_url = String, value = Bytes)

#Whole = (code = Int, message = String, details = Array[#Any])

// whole is the format of 'google.rpc.Status'.
whole = protobuf.message(@schemas.of[#Whole]())

prefix = "type.googleapis.com/"

// headers_of returns the headers that say how a call ended.
headers_of = (status : #Status) -> Array[(String, String)] {
	details = () -> String {
		entries = arrays.map(status.details, (detail : #Detail) -> #Any { #Any(type_url = prefix <> detail.type, value = detail.value) })
		data = or_panic(() { protobuf.encode(whole, #Whole(code = status.code, message = status.message, details = entries)) })
		strings.replace(encoding.to_base64(data), "=", "")
	}
	arrays.concat(arrays.of(
		arrays.of(("grpc-status", show(status.code))),
		@if(status.message == "", arrays.of(), arrays.of(("grpc-message", percent_encoded(status.message)))),
		@if(arrays.is_empty(status.details), arrays.of(), arrays.of(("grpc-status-details-bin", details()))),
	))
}

// status_of returns the status that headers have, if there is one.
status_of = (headers : Array[(String, String)]) -> Option[#Status] {
	value_of = (name : String) -> Option[String] {
		arrays.find(headers, (header : (String, String)) -> Bool { strings.to_lower(header.0) == name })
		|> options.map((header : (String, String)) -> String { header.1 })
	}
	options.map(value_of("grpc-status"), (text : String) -> #Status {
		code = strings.parse_int(text) |> options.default_value(unknown)
		message = value_of("grpc-message")
			|> options.map((encoded : String) -> String { options.default_value(encoding.from_url(encoded), encoded) })
			|> options.default_value("")
		decoded = options.flat_map(value_of("grpc-status-details-bin"), (encoded : String) -> Option[#Whole] {
			options.flat_map(from_base64(encoded), (data : Bytes) -> Option[#Whole] {
				catch(() { protobuf.decode(whole, data) })
				|> (#Ok(sent)) { #Some(sent) }
				 & (#Error(_ : protobuf.#InvalidEncoding | schemas.#Invalid)) { #None() }
			})
		})
		// Details of another code are not those of this status.
		details = decoded
			|> (#Some(sent) ? sent.code == code) {
				arrays.map(sent.details, (entry : #Any) -> #Detail {
					#Detail(type = options.default_value(arrays.last(strings.split(entry.type_url, "/")), ""), value = entry.value)
				})
			}
			 & (_) { arrays.of() }
		#Status(code = code, message = message, details = details)
	})
}

from_base64 = (encoded : String) -> Option[Bytes] {
	encoding.from_base64(encoded <> strings.repeat("=", { 4 - strings.length(encoded) % 4 } % 4))
}

// percent_encoded returns the text with what no header can hold written as '%' and two digits.
percent_encoded = (text : String) -> String {
	regex.replace_with(text, "[^ -$&-~]+", (match : regex.#Match) -> String { encoding.to_url(match.text) })
}

// ---- Input that does not fit ----

#Violation = (field = String, description = String)

// bad_request is the format of 'google.rpc.BadRequest'.
bad_request = protobuf.message(@schemas.of[(field_violations = Array[#Violation])]())

// invalid returns the status of a call whose input does not fit, with a 'google.rpc.BadRequest' that says what is
// wrong.
invalid = (issues : Array[schemas.#Issue]) -> #Status {
	violations = arrays.map(issues, (issue : schemas.#Issue) -> #Violation { #Violation(field = issue.path, description = issue.message) })
	#Status(code = invalid_argument, message = schemas.report(issues), details = arrays.of(
		#Detail(type = "google.rpc.BadRequest", value = or_panic(() { protobuf.encode(bad_request, (field_violations = violations)) })),
	))
}

// issues_of returns what is wrong with an input, if this is what a status says.
issues_of = (status : #Status) -> Option[Array[schemas.#Issue]] {
	arrays.find(status.details, (detail : #Detail) -> Bool { status.code == invalid_argument && detail.type == "google.rpc.BadRequest" })
	|> options.flat_map((detail : #Detail) -> Option[Array[schemas.#Issue]] {
		catch(() { protobuf.decode(bad_request, detail.value) })
		|> (#Ok(decoded)) {
			#Some(arrays.map(decoded.field_violations, (violation : #Violation) -> schemas.#Issue {
				schemas.#Issue(path = violation.field, message = violation.description)
			}))
		}
		 & (#Error(_ : protobuf.#InvalidEncoding | schemas.#Invalid)) { #None() }
	})
}

// ---- Time ----

// time_limit returns how long the caller waits, as the header 'grpc-timeout' says: at most 8 digits and a letter. It
// fails the call for any other value.
time_limit = (request : http.#Request) <- (_ : #Fail[#Status]) -> Option[time.#Duration] {
	options.map(http.header(request, "grpc-timeout"), (text : String) -> time.#Duration {
		number = @if(
			regex.is_match(text, "^[0-9]{1,8}[HMSmun]$"),
			options.default_value(strings.parse_int(strings.take(text, strings.length(text) - 1)), 0),
			failure(invalid_argument, "'" <> text <> "' is not a time."),
		)
		strings.skip(text, strings.length(text) - 1)
		|> ("H") { time.hours(number) }
		 & ("M") { time.minutes(number) }
		 & ("S") { time.seconds(number) }
		 & ("m") { time.milliseconds(number) }
		 & ("u") { time.milliseconds(number / 1000) }
		 & (_) { time.milliseconds(number / 1000000) }
	})
}
