// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The messages of a body of gRPC. Before each come a byte, which says whether it is compressed, and its length.

(
	std/collections/arrays,
	std/concurrency/states,
	(bound, if, show) = std/core,
	binary = (Bytes) = std/data/bytes,
	std/data/encoding,
	std/data/regex,
	std/data/strings,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Status, failure) = std/rpc/grpc/statuses,
)

(
	framed,
	last,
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
framed = (message : Bytes, is_compressed : Bool) -> Bytes {
	@if(is_compressed, frame(1, encoding.to_gzip(message)), frame(0, message))
}

// The trailers as the last part of the body, which is how a browser gets them.
last = (trailers : Array[(String, String)]) -> Bytes {
	lines = arrays.map(trailers, (trailer : (String, String)) -> String { trailer.0 <> ": " <> trailer.1 <> "\r\n" })
	frame(128, encoding.to_utf8(strings.join(lines, "")))
}

// Calls 'action' with each message, as soon as it is complete, and returns the result of 'source', which passes the parts of
// the body to its argument. 'coding' is how messages are compressed, or empty. 'limit' is the most bytes of a message.
each = [A, N, M](
	source : ((Bytes) -> ()) <- (..N) -> A,
	coding : String,
	limit  : Int,
	action : (Bytes) <- (..M) -> (),
) <- (_ : #Fail[#Status]) -> A {
	too_long = () -> Never { failure(8, "A message has more than " <> show(limit) <> " bytes, which is the limit.") }
	content = (flag : Int, data : Bytes) -> Bytes {
		(flag, coding)
		|> ((0, _)) { data }
		 & ((1, "gzip")) {
			encoding.from_gzip(data, limit + 1)
			|> (#Some(found)) { @if(binary.length(found) > limit, too_long(), found) }
			 & (#None()) { failure(13, "A message is not compressed as it says.") }
		 }
		 & ((1, _)) { failure(13, "A message is compressed, but no header says how.") }
		 & (_) { failure(13, "A message begins with " <> show(flag) <> ", which has no meaning.") }
	}
	// What has arrived of the next message, and how much of it has to be there before it can be read further.
	Waiting = (parts = Array[Bytes], length = Int, needed = Int)
	states.cell((parts = arrays.of(), length = 0, needed = 5), (read : () -> Waiting, write : (Waiting) -> (), _ : ((Waiting) -> Waiting) -> Waiting) -> A {
		cut = (data : Bytes) -> () {
			length = binary.length(data)
			needed = @if(length < 5, 5, {
				announced = size(data)
				@if(announced > limit, too_long(), 5 + announced)
			})
			@if(length < needed, write((parts = arrays.of(data), length = length, needed = needed)), {
				write((parts = arrays.of(), length = 0, needed = 5))
				action(content(flag(data), binary.slice(data, 5, needed - 5)))
				cut(binary.skip(data, needed))
			})
		}
		result = source(bound((part : Bytes) -> () {
			before = read()
			parts = arrays.append(before.parts, arrays.of(part))
			length = before.length + binary.length(part)
			@if(length < before.needed, write((parts = parts, length = length, needed = before.needed)), cut(binary.concat(parts)))
		}))
		@if(read().length > 0, failure(13, "The body ends within a message."), result)
	})
}

// The bytes of a body that is Base64, of which each part can have its own end.
from_text = (text : String) -> Option[Bytes] {
	parts = arrays.map(regex.find_all(text, "[^=]+=*"), (found : regex.#Match) -> Option[Bytes] { encoding.from_base64(found.text) })
	arrays.exists(parts, options.is_none) |> (#True()) { #None() } & (#False()) { #Some(binary.concat(arrays.choose(parts, (part : Option[Bytes]) -> Option[Bytes] { part }))) }
}
