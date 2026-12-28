// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Digests, which tell whether data is what it was. They take bytes, or the bytes of a text as UTF-8:
//
//     hashes.sha256("Emma") |> encoding.to_hex
//
// 'hmac_sha256' also takes a key, so that only who knows it can make the digest, as the sender of a webhook does.
// Compare such a digest with 'is_same', which takes as long for a wrong one as for the right one, so that nobody can
// guess it byte by byte.
//
// A password needs a hash that is slow to make, so that guessing passwords from a stolen hash is too. 'hash_password'
// makes one with a salt of its own, and 'verify_password' checks a password against it:
//
//     stored = hashes.hash_password("correct horse")  // $pbkdf2-sha256$i=600000$...
//     hashes.verify_password("correct horse", stored) // #True()

(
	(Bytes) = std/data/bytes,
	(csharp) = std/languages,
	(#Random) = std/system/random,
)

(
	is_same,
	sha256,
	hmac_sha256,
	hash_password,
	verify_password,
)

--- csharp pure
using System;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using I.Runtime;

public static Bytes DigestOf(Bytes data) => Bytes.Own(SHA256.HashData(data.Memory.Span));

public static Bytes KeyedDigestOf(Bytes key, Bytes data) => Bytes.Own(HMACSHA256.HashData(key.Memory.Span, data.Memory.Span));

// is_same reports whether two digests are the same. It takes as long for a wrong one as for the right one.
public static bool IsSame(Bytes first, Bytes second) => CryptographicOperations.FixedTimeEquals(first.Memory.Span, second.Memory.Span);

public static Bytes Utf8(string text) => Bytes.Own(Encoding.UTF8.GetBytes(text));

// The hash in the format of the Password Hashing Competition: the name of the method, its iterations, the salt, and the
// hash, in Base64 without padding.
public static string PasswordHash(string password, Bytes salt, long iterations)
{
    if (iterations < 1 || iterations > int.MaxValue)
        throw new ProgramStoppedException($"hashes.hash_password: {iterations} is not a number of iterations.");
    var hash = Rfc2898DeriveBytes.Pbkdf2(password, salt.Memory.Span, (int)iterations, HashAlgorithmName.SHA256, 32);
    return $"$pbkdf2-sha256$i={iterations}${Encoded(salt.Memory.Span)}${Encoded(hash)}";
}

public static bool PasswordMatches(string password, string stored)
{
    var parts = stored.Split('$');
    if (parts is not ["", "pbkdf2-sha256", ['i', '=', ..], _, _]
        || !int.TryParse(parts[2].AsSpan(2), NumberStyles.None, CultureInfo.InvariantCulture, out var iterations)
        || iterations < 1
        || Decoded(parts[3]) is not { } salt
        || Decoded(parts[4]) is not { Length: > 0 and <= 64 } expected)
        return false;
    var hash = Rfc2898DeriveBytes.Pbkdf2(password, salt, iterations, HashAlgorithmName.SHA256, expected.Length);
    return CryptographicOperations.FixedTimeEquals(hash, expected);
}

private static string Encoded(ReadOnlySpan<byte> data) => Convert.ToBase64String(data).TrimEnd('=');

private static byte[] Decoded(string text)
{
    var padded = text.PadRight((text.Length + 3) / 4 * 4, '=');
    var buffer = new byte[padded.Length];
    return Convert.TryFromBase64String(padded, buffer, out var written) ? buffer[..written] : null;
}

--- i
// sha256 returns the 32 bytes of the SHA-256 digest.
sha256 = (data : Bytes | String) -> Bytes { digest_of(bytes_of(data)) }

// hmac_sha256 returns the 32 bytes of the HMAC-SHA-256 digest of 'data' with 'key'.
hmac_sha256 = (data : Bytes | String, key : Bytes | String) -> Bytes { keyed_digest_of(bytes_of(key), bytes_of(data)) }

// hash_password returns a hash of a password to keep: PBKDF2 with HMAC-SHA-256 and a new salt of 16 bytes, with as many
// iterations as OWASP asks for, which takes a few tenths of a second. It stops the program if 'iterations' is not
// positive.
hash_password = (password : String, iterations : Int = 600000) <- (_ : #Random) -> String {
	password_hash(password, random.bytes(16), iterations)
}

// verify_password reports whether 'password' is the one of a hash that 'hash_password' has made, and '#False()' for a
// text that is no such hash. The hash says how many iterations it was made with, so that hashes stay valid when the
// number is raised.
verify_password = (password : String, hash : String) -> Bool { password_matches(password, hash) }

bytes_of =
	  (data : Bytes) -> Bytes { data }
	& (data : String) -> Bytes { utf8(data) }
