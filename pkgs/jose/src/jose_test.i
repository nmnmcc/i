// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The time of a test starts in the year 2000, at 946684800 seconds. The keys are made for each run.

(
	(#InvalidKey, #Key, #Refused) = jose/jose,
)

(
	a_token_says_what_was_signed,
	only_the_key_of_the_signer_is_accepted,
	a_token_that_cannot_be_read_is_refused,
	a_token_is_valid_for_a_time,
	a_token_is_for_its_issuer_and_audience,
	private_keys_sign_what_public_keys_verify,
	keys_that_cannot_be_used_are_refused,
	a_key_is_never_shown,
)

#ClaimSet = (name = String)

claims = @schemas.of[#ClaimSet]()

holder = #ClaimSet(name = "Ada")

secret = "a secret of thirty-two bytes ok!"

lifetime = time.minutes(1)

// Why a token that says it is signed with another algorithm than the key's is refused.
other_algorithm = #Refused(message = "The token is signed with another algorithm.")

// Made by another program from the same secret: '{"name":"Ada","exp":946688400}', valid for the first hour of a test.
external_token =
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

// Why 'key' refuses a token.
refusal = (key : #Key, token : String) <- (_ : #Clock) { testing.raises(() { jose.verify(key, claims, token) }) }

// The claims that 'verifier' reads from a token that 'signer' signs.
verified = (signer : #Key, verifier : #Key) <- (_ : #Clock, _ : #Fail[#Refused]) -> #ClaimSet {
	jose.verify(verifier, claims, jose.sign(signer, claims, holder, lifetime))
}

a_token_says_what_was_signed = () {
	key = jose.secret_key(secret)
	token = jose.sign(key, claims, holder, lifetime)
	testing.equal(jose.verify(key, claims, token), holder)
	testing.equal(jose.verify(key, claims, external_token), holder)
	testing.equal(arrays.length(strings.split(token, ".")), 3)
}

only_the_key_of_the_signer_is_accepted = () {
	key = jose.secret_key(secret)
	wrong_signature = #Refused(message = "The signature is not that of the key.")
	testing.equal(refusal(jose.secret_key(secret <> "?"), external_token), wrong_signature)
	testing.equal(refusal(key, unsigned), #Refused(message = "The token is not signed."))
	tampered = strings.replace(external_token, "eyJuYW1lIjoiQWRh", "eyJuYW1lIjoiRXZl")
	testing.equal(refusal(key, tampered), wrong_signature)
	// The public key is no secret, so it cannot be used to sign what it verifies.
	(_, public, _) = rsa_keys()
	confused = jose.sign(jose.secret_key(public), claims, #ClaimSet(name = "Eve"), lifetime)
	testing.equal(refusal(jose.verifying_key(public), confused), other_algorithm)
}

a_token_that_cannot_be_read_is_refused = () {
	key = jose.secret_key(secret)
	testing.equal(refusal(key, "a.b.c"), #Refused(message = "This is not a token that can be read."))
	critical = crafted("{\"alg\":\"HS256\",\"crit\":[\"x\"],\"x\":1}", "{\"exp\":946688400}")
	testing.equal(refusal(key, critical), #Refused(message = "The token needs what is not supported."))
	testing.equal(
		refusal(key, crafted("{\"alg\":\"HS256\"}", "{\"exp\":946688400}")),
		#Refused(message = "The claims do not fit: $.name: This member is required."),
	)
}

a_token_is_valid_for_a_time = () <- (clock : #Clock) {
	key = jose.secret_key(secret)
	testing.equal(
		refusal(key, crafted("{\"alg\":\"HS256\"}", "{\"name\":\"Ada\"}")),
		#Refused(message = "The token has no expiration time."),
	)
	later = crafted("{\"alg\":\"HS256\"}", "{\"name\":\"Ada\",\"exp\":946688400,\"nbf\":946686600}")
	testing.equal(refusal(key, later), #Refused(message = "The token is not valid yet."))
	short = jose.sign(key, claims, holder, lifetime)
	// A clock that is a little behind does not refuse it.
	clock.sleep(80000)
	testing.equal(jose.verify(key, claims, short), holder)
	clock.sleep(20000)
	testing.equal(refusal(key, short), #Refused(message = "The token has expired."))
	clock.sleep(1800000)
	testing.equal(jose.verify(key, claims, later), holder)
}

a_token_is_for_its_issuer_and_audience = () {
	key = jose.secret_key(secret)
	token = jose.sign(key, claims, holder, lifetime, issuer = "auth", audience = "shop")
	testing.equal(jose.verify(key, claims, token, issuer = "auth", audience = "shop"), holder)
	said = (issuer : String, audience : String) {
		testing.raises(() { jose.verify(key, claims, token, issuer = issuer, audience = audience) })
	}
	testing.equal(said("other", "shop"), #Refused(message = "The token is from another issuer."))
	wrong_audience = #Refused(message = "The token is for another audience.")
	testing.equal(said("auth", "bank"), wrong_audience)
	testing.equal(said("", ""), wrong_audience)
}

private_keys_sign_what_public_keys_verify = () {
	(rsa_private, rsa_public, set) = rsa_keys()
	(curve_private, curve_public) = curve_keys()
	rsa = jose.signing_key(rsa_private)
	testing.equal(verified(rsa, jose.verifying_key(rsa_public)), holder)
	testing.equal(verified(rsa, jose.key_set(set)), holder)
	pss = jose.signing_key(rsa_private, algorithm = "PS256")
	testing.equal(verified(pss, jose.verifying_key(rsa_public, algorithm = "PS256")), holder)
	testing.equal(verified(jose.signing_key(curve_private), jose.verifying_key(curve_public)), holder)
	testing.equal(refusal(jose.verifying_key(curve_public), external_token), other_algorithm)
}

keys_that_cannot_be_used_are_refused = () {
	(_, rsa_public, _) = rsa_keys()
	invalid = (make : () <- (#Fail[#InvalidKey]) -> #Key) { testing.raises(make) }
	testing.equal(
		invalid(() { jose.secret_key("too short") }),
		#InvalidKey(message = "A secret for HS256 needs at least 32 bytes."),
	)
	testing.equal(
		invalid(() { jose.signing_key(rsa_public) }),
		#InvalidKey(message = "This is not a private key of RSA or an elliptic curve in PEM."),
	)
	testing.equal(
		invalid(() { jose.verifying_key("nonsense") }),
		#InvalidKey(message = "This is not a key of RSA or an elliptic curve in PEM."),
	)
	testing.equal(
		invalid(() { jose.verifying_key(rsa_public, algorithm = "ES256") }),
		#InvalidKey(message = "This key is not for 'ES256', but for RS256, RS384, RS512, PS256, PS384, PS512."),
	)
	testing.equal(
		invalid(() { jose.key_set("{\"keys\":[]}") }),
		#InvalidKey(message = "The set of keys has no public key that verifies signatures."),
	)
}

a_key_is_never_shown = () { testing.equal(show(jose.secret_key(secret)), "jose.#Key(..)") }
