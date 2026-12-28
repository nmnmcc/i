// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The time of a test starts in the year 2000, at 946684800 seconds. The keys are made for each run.

(
	jose = (#InvalidKey, #Key) = jose/jose,
	std/collections/arrays,
	std/data/encoding,
	std/data/hashes,
	std/data/schemas,
	std/data/strings,
	(csharp) = std/languages,
	(#Clock) = std/system/clock,
	time = std/system/time/time,
	std/testing,
)

(
	a_token_says_what_was_signed,
	only_the_key_of_the_signer_is_accepted,
	a_token_is_valid_for_a_time,
	a_token_is_for_its_issuer_and_audience,
	private_keys_sign_what_public_keys_verify,
	keys_that_cannot_be_used_are_refused,
)

#Claims = (name = String)

claims = @schemas.of[#Claims]()

secret = "a secret of thirty-two bytes ok!"

// Made by another program from the same secret: '{"name":"Ada","exp":946688400}', valid for the first hour of a test.
other =
	"eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJuYW1lIjoiQWRhIiwiZXhwIjo5NDY2ODg0MDB9.Qz-qp8F4Yak27gHx3kdtQbQI81fyt0g6wf6Ccq3OxCQ"

// The same claims in a token without a signature.
unsigned = "eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJuYW1lIjoiQWRhIiwiZXhwIjo5NDY2ODg0MDB9."

--- csharp
using System;
using System.Security.Cryptography;
using System.Text.Json.Nodes;

public static (string, string, string) RsaKeys()
{
    using var rsa = RSA.Create(2048);
    var parameters = rsa.ExportParameters(false);
    static string Url(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    var key = new JsonObject
    {
        ["kty"] = "RSA", ["use"] = "sig", ["alg"] = "RS256", ["kid"] = "1",
        ["n"] = Url(parameters.Modulus!), ["e"] = Url(parameters.Exponent!),
    };
    var set = new JsonObject { ["keys"] = new JsonArray(key) };
    return (rsa.ExportPkcs8PrivateKeyPem(), rsa.ExportSubjectPublicKeyInfoPem(), set.ToJsonString());
}

public static (string, string) CurveKeys()
{
    using var curve = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    return (curve.ExportECPrivateKeyPem(), curve.ExportSubjectPublicKeyInfoPem());
}

--- i
// A token with this header and these claims, signed with 'secret' as "HS256" is.
crafted = (header : String, payload : String) -> String {
	signing = encoding.to_base64_url(header) <> "." <> encoding.to_base64_url(payload)
	signing <> "." <> encoding.to_base64_url(hashes.hmac_sha256(signing, secret))
}

refused = (key : #Key, token : String) <- (_ : #Clock) -> String {
	testing.raises(() { jose.verify(key, claims, token) }).message
}

a_token_says_what_was_signed = () {
	key = jose.secret_key(secret)
	token = jose.sign(key, claims, #Claims(name = "Ada"), time.#Duration(milliseconds = 60000))
	testing.equal(jose.verify(key, claims, token), #Claims(name = "Ada"))
	testing.equal(jose.verify(key, claims, other), #Claims(name = "Ada"))
	testing.equal(arrays.length(strings.split(token, ".")), 3)
}

only_the_key_of_the_signer_is_accepted = () {
	key = jose.secret_key(secret)
	testing.equal(refused(jose.secret_key(secret <> "?"), other), "The signature is not that of the key.")
	testing.equal(refused(key, unsigned), "The token is not signed.")
	tampered = strings.replace(other, "eyJuYW1lIjoiQWRh", "eyJuYW1lIjoiRXZl")
	testing.equal(refused(key, tampered), "The signature is not that of the key.")
	testing.equal(refused(key, "a.b.c"), "This is not a token that can be read.")
	// The public key is no secret, so it cannot be used to sign what it verifies.
	(_, public, _) = rsa_keys()
	confused = jose.sign(jose.secret_key(public), claims, #Claims(name = "Eve"), time.#Duration(milliseconds = 60000))
	testing.equal(refused(jose.verifying_key(public), confused), "The token is signed with another algorithm.")
	testing.equal(refused(key, crafted("{\"alg\":\"HS256\",\"crit\":[\"x\"],\"x\":1}", "{\"exp\":946688400}")), "The token needs what is not supported.")
	testing.equal(
		refused(key, crafted("{\"alg\":\"HS256\"}", "{\"exp\":946688400}")),
		"The claims do not fit: $.name: This member is required.",
	)
}

a_token_is_valid_for_a_time = () <- (clock : #Clock) {
	key = jose.secret_key(secret)
	testing.equal(refused(key, crafted("{\"alg\":\"HS256\"}", "{\"name\":\"Ada\"}")), "The token has no expiration time.")
	later = crafted("{\"alg\":\"HS256\"}", "{\"name\":\"Ada\",\"exp\":946688400,\"nbf\":946686600}")
	testing.equal(refused(key, later), "The token is not valid yet.")
	short = jose.sign(key, claims, #Claims(name = "Ada"), time.#Duration(milliseconds = 60000))
	// A clock that is a little behind does not refuse it.
	clock.sleep(80000)
	testing.equal(jose.verify(key, claims, short), #Claims(name = "Ada"))
	clock.sleep(20000)
	testing.equal(refused(key, short), "The token has expired.")
	clock.sleep(1800000)
	testing.equal(jose.verify(key, claims, later), #Claims(name = "Ada"))
}

a_token_is_for_its_issuer_and_audience = () {
	key = jose.secret_key(secret)
	token = jose.sign(key, claims, #Claims(name = "Ada"), time.#Duration(milliseconds = 60000), issuer = "auth", audience = "shop")
	testing.equal(jose.verify(key, claims, token, issuer = "auth", audience = "shop"), #Claims(name = "Ada"))
	said = (issuer : String, audience : String) {
		testing.raises(() { jose.verify(key, claims, token, issuer = issuer, audience = audience) }).message
	}
	testing.equal(said("other", "shop"), "The token is from another issuer.")
	testing.equal(said("auth", "bank"), "The token is for another audience.")
	testing.equal(said("", ""), "The token is for another audience.")
}

private_keys_sign_what_public_keys_verify = () {
	(rsa_private, rsa_public, set) = rsa_keys()
	(curve_private, curve_public) = curve_keys()
	signers = arrays.of(
		(jose.signing_key(rsa_private), arrays.of(jose.verifying_key(rsa_public), jose.key_set(set))),
		(jose.signing_key(rsa_private, algorithm = "PS256"), arrays.of(jose.verifying_key(rsa_public, algorithm = "PS256"))),
		(jose.signing_key(curve_private), arrays.of(jose.verifying_key(curve_public))),
	)
	testing.each(signers, ((signer, verifiers)) {
		token = jose.sign(signer, claims, #Claims(name = "Ada"), time.#Duration(milliseconds = 60000))
		arrays.each(verifiers, (verifier) { testing.equal(jose.verify(verifier, claims, token), #Claims(name = "Ada")) })
	})
	testing.equal(refused(jose.verifying_key(curve_public), other), "The token is signed with another algorithm.")
}

keys_that_cannot_be_used_are_refused = () {
	(_, rsa_public, _) = rsa_keys()
	bad = (make : () <- (#Fail[#InvalidKey]) -> #Key) { testing.raises(make).message }
	testing.equal(bad(() { jose.secret_key("too short") }), "A secret for HS256 needs at least 32 bytes.")
	testing.equal(bad(() { jose.signing_key(rsa_public) }), "This is not a private key of RSA or an elliptic curve in PEM.")
	testing.equal(bad(() { jose.verifying_key("nonsense") }), "This is not a key of RSA or an elliptic curve in PEM.")
	testing.equal(
		bad(() { jose.verifying_key(rsa_public, algorithm = "ES256") }),
		"This key is not for 'ES256', but for RS256, RS384, RS512, PS256, PS384, PS512.",
	)
	testing.equal(bad(() { jose.key_set("{\"keys\":[]}") }), "The set of keys has no public key that verifies signatures.")
}
