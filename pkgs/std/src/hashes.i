// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Digests, which tell whether data is what it was. They take bytes, or the bytes of a text as UTF-8:
//
//     hashes.sha256("Emma") |> encoding.to_hex
//
// 'hmac_sha256' also takes a key, so that only who knows it can make the digest, as the sender of a webhook does. Compare
// such a digest with 'same', which takes as long for a wrong one as for the right one, so that nobody can guess it byte
// by byte. None of these is for passwords, because they are fast to try.

(
	(Bytes) = std/bytes,
	(csharp) = std/languages,
)

(
	sha256,
	hmac_sha256,
	same,
)

--- csharp pure
using System.Security.Cryptography;
using System.Text;
using I.Runtime;

public static Bytes DigestOf(Bytes data) => Bytes.Own(SHA256.HashData(data.Memory.Span));

public static Bytes KeyedDigestOf(Bytes key, Bytes data) => Bytes.Own(HMACSHA256.HashData(key.Memory.Span, data.Memory.Span));

public static bool Same(Bytes left, Bytes right) => CryptographicOperations.FixedTimeEquals(left.Memory.Span, right.Memory.Span);

public static Bytes Utf8(string text) => Bytes.Own(Encoding.UTF8.GetBytes(text));

--- i
// The 32 bytes of the SHA-256 digest.
sha256 = (data : Bytes | String) -> Bytes { digest_of(bytes_of(data)) }

// The 32 bytes of the HMAC-SHA-256 digest with a key.
hmac_sha256 = (data : Bytes | String, key : Bytes | String) -> Bytes { keyed_digest_of(bytes_of(key), bytes_of(data)) }

bytes_of = (data : Bytes) -> Bytes { data } & (text : String) -> Bytes { utf8(text) }
