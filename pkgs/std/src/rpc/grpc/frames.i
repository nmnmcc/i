// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The messages of a body of gRPC. Before each come a byte, which says whether it is compressed, and its length.
//
// Not for other packages: import 'std/rpc/grpc'.

(
	std/collections/arrays,
	(#Cons, #Nil, List) = std/collections/lists,
	std/concurrency/states,
	(bound, if, show) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/regex,
	std/data/strings,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	std/rpc/grpc/statuses,
)

(
	Coding,
	from_message,
	from_trailers,
	each,
	from_text,
)

--- csharp pure
using System;
using System.Buffers.Binary;
using I.Runtime;

public static Bytes Frame(long flag, Bytes content)
{
    var target = new byte[5 + content.Length];
    target[0] = (byte)flag;
    BinaryPrimitives.WriteUInt32BigEndian(target.AsSpan(1), (uint)content.Length);
    content.Memory.CopyTo(target.AsMemory(5));
    return Bytes.Own(target);
}

public static long Flag(Bytes frame) => frame.Memory.Span[0];

public static long Size(Bytes frame) => BinaryPrimitives.ReadUInt32BigEndian(frame.Memory.Span[1..]);

--- i
// Coding is how the messages of a body are compressed, as the header 'grpc-encoding' says.
Coding = "identity" | "gzip"

// from_message returns a message as a body has it, compressed with gzip if 'is_compressed'.
from_message = (message : Bytes, is_compressed : Bool) -> Bytes {
	@if(is_compressed, frame(1, encoding.to_gzip(message)), frame(0, message))
}

// trailers_flag is the flag of the last part of a body that has the trailers.
trailers_flag = 128

// from_trailers returns the trailers as the last part of the body, which is how a browser gets them.
from_trailers = (trailers : Array[(String, String)]) -> Bytes {
	lines = arrays.map(trailers, (trailer : (String, String)) -> String { trailer.0 <> ": " <> trailer.1 <> "\r\n" })
	frame(trailers_flag, encoding.to_utf8(strings.join(lines, "")))
}

// each calls 'action' with each message, as soon as it is complete, and returns the result of 'source', which passes
// the parts of the body to its argument. 'message_size' is the most bytes of a message.
each = [A, N, M](
	source       : ((Bytes) -> ()) <- (..N) -> A,
	coding       : Coding,
	message_size : Int,
	action       : (Bytes) <- (..M) -> (),
) <- (_ : #Fail[statuses.#Status]) -> A {
	too_long = () -> Never {
		statuses.failure(statuses.resource_exhausted, "A message has more than " <> show(message_size) <> " bytes, which is the limit.")
	}
	content = (flag : Int, data : Bytes) -> Bytes {
		(flag, coding)
		|> ((0, _)) { data }
		 & ((1, "gzip")) {
			encoding.from_gzip(data, message_size + 1)
			|> (#Some(decompressed)) { @if(bytes.length(decompressed) > message_size, too_long(), decompressed) }
			 & (#None()) { statuses.failure(statuses.internal, "A message is not compressed as it says.") }
		 }
		 & ((1, "identity")) { statuses.failure(statuses.internal, "A message is compressed, but no header says how.") }
		 & (_) { statuses.failure(statuses.internal, "A message begins with " <> show(flag) <> ", which has no meaning.") }
	}
	// What has arrived of the next message, from the last part to the first, and how much of it has to be there before
	// it can be read further.
	Waiting = (parts = List[Bytes], length = Int, needed = Int)
	states.cell((parts = #Nil(), length = 0, needed = 5), (read : () -> Waiting, write : (Waiting) -> (), _ : ((Waiting) -> Waiting) -> Waiting) -> A {
		cut = (data : Bytes) -> () {
			length = bytes.length(data)
			needed = @if(length < 5, 5, {
				announced = size(data)
				@if(announced > message_size, too_long(), 5 + announced)
			})
			@if(length < needed, write((parts = #Cons(data, #Nil()), length = length, needed = needed)), {
				write((parts = #Nil(), length = 0, needed = 5))
				action(content(flag(data), bytes.slice(data, 5, needed - 5)))
				cut(bytes.skip(data, needed))
			})
		}
		result = source(bound((part : Bytes) -> () {
			before = read()
			parts = #Cons(part, before.parts)
			length = before.length + bytes.length(part)
			@if(
				length < before.needed,
				write((parts = parts, length = length, needed = before.needed)),
				cut(bytes.concat(lists.to_array(lists.reverse(parts)))),
			)
		}))
		@if(read().length > 0, statuses.failure(statuses.internal, "The body ends within a message."), result)
	})
}

// from_text returns the bytes of a body that is Base64, of which each part can have its own end, and '#None' for a body
// that is not Base64.
from_text = (text : String) -> Option[Bytes] {
	parts = arrays.map(regex.find_all(text, "[^=]+=*"), (match : regex.#Match) -> Option[Bytes] { encoding.from_base64(match.text) })
	@if(
		arrays.exists(parts, options.is_none),
		#None(),
		#Some(bytes.concat(arrays.choose(parts, (part : Option[Bytes]) -> Option[Bytes] { part }))),
	)
}
