// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Signed tokens as JOSE defines them: JSON Web Tokens (RFC 7519) with a signature (RFC 7515), made with a secret or
// with a private key. A program signs what it says about somebody, and whoever has the key knows that it came from it:
//
//     claims = @schemas.of((user = schemas.string))
//     key = jose.secret_key(random.bytes(32))
//     token = jose.sign(key, claims, (user = "ada"), time.hours(1))
//     holder = jose.verify(key, claims, token).user // "ada", or the failure '#Refused'
//
// The key decides the algorithm: a token cannot choose another one, and one without a signature is refused. A token
// needs an expiration time, and one that names an audience is refused unless 'verify' is told that it is that audience.

(
	#Key,
	#InvalidKey(..),
	#Refused(..),
	secret_key,
	signing_key,
	verifying_key,
	key_set,
	sign,
	verify,
)

// A #Key signs or verifies tokens with the algorithms that it allows. 'show' writes nothing of it, so that no log has
// it.
#Key = (handle = Any)

to_source = (_ : #Key) -> String { "jose.#Key(..)" }

// #InvalidKey says why a key cannot be read, or that it is too weak.
#InvalidKey = (message = String)

// #Refused says why a token is not accepted.
#Refused = (message = String)

--- csharp pure
using System;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Tasks;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;
using I.Runtime;

private sealed class Keys
{
    public required SecurityKey[] Verifying { get; init; }
    public required string[] Algorithms { get; init; }
    public SigningCredentials Signing { get; init; }
}

private static Result<object, string> Found(Keys keys) => new Ok<object>(keys);

private static Result<object, string> Bad(string message) => new Error<string>(message);

public static Result<object, string> HmacKey(Bytes value, string algorithm)
{
    var needed = int.Parse(algorithm.AsSpan(2), System.Globalization.CultureInfo.InvariantCulture) / 8;
    if (value.Length < needed) return Bad($"A secret for {algorithm} needs at least {needed} bytes.");
    var key = new SymmetricSecurityKey(value.Memory.ToArray());
    return Found(new Keys { Verifying = [key], Algorithms = [algorithm], Signing = new SigningCredentials(key, algorithm) });
}

public static Result<object, string> PemKey(string pem, string algorithm, bool signs)
{
    SecurityKey key;
    string[] allowed;
    try
    {
        var rsa = RSA.Create();
        try
        {
            rsa.ImportFromPem(pem);
            if (signs) rsa.ExportParameters(true);
            if (rsa.KeySize < 2048) return Bad("An RSA key needs at least 2048 bits.");
            key = new RsaSecurityKey(rsa);
            allowed = ["RS256", "RS384", "RS512", "PS256", "PS384", "PS512"];
        }
        catch (Exception e) when (e is CryptographicException or ArgumentException)
        {
            var curve = ECDsa.Create();
            curve.ImportFromPem(pem);
            if (signs) curve.ExportParameters(true);
            key = new ECDsaSecurityKey(curve);
            allowed = [curve.KeySize switch { 256 => "ES256", 384 => "ES384", 521 => "ES512", _ => "none" }];
            if (allowed[0] == "none") return Bad("An elliptic curve must be P-256, P-384, or P-521.");
        }
    }
    catch (Exception e) when (e is CryptographicException or ArgumentException)
    {
        return Bad(signs ? "This is not a private key of RSA or an elliptic curve in PEM." : "This is not a key of RSA or an elliptic curve in PEM.");
    }
    var chosen = algorithm == "" ? allowed[0] : algorithm;
    if (!allowed.Contains(chosen)) return Bad($"This key is not for '{chosen}', but for {string.Join(", ", allowed)}.");
    return Found(new Keys { Verifying = [key], Algorithms = [chosen], Signing = signs ? new SigningCredentials(key, chosen) : null });
}

// The public keys of a JSON Web Key Set, without secrets, which such a set does not hold for anybody to read.
public static Result<object, string> KeySetOf(string document)
{
    try
    {
        var keys = new JsonWebKeySet(document).GetSigningKeys().Where(k => k is not SymmetricSecurityKey).ToArray();
        if (keys.Length == 0) return Bad("The set of keys has no public key that verifies signatures.");
        return Found(new Keys
        {
            Verifying = keys,
            Algorithms = ["RS256", "RS384", "RS512", "PS256", "PS384", "PS512", "ES256", "ES384", "ES512"],
        });
    }
    catch (Exception e) when (e is ArgumentException or JsonException)
    {
        return Bad("This is not a set of JSON Web Keys.");
    }
}

public static string Signed(object handle, string claims, long now, long lifetime, string issuer, string audience)
{
    var signing = ((Keys)handle).Signing ?? throw new ProgramStoppedException("jose.sign: this key verifies only.");
    var payload = JsonNode.Parse(claims)!.AsObject();
    payload["iat"] = now / 1000;
    payload["exp"] = (now + lifetime) / 1000;
    if (issuer != "") payload["iss"] = issuer;
    if (audience != "") payload["aud"] = audience;
    var handler = new JsonWebTokenHandler { SetDefaultTimesOnTokenCreation = false };
    return handler.CreateToken(payload.ToJsonString(), signing);
}

// The claims of a token that the key accepts, as JSON, or why it does not.
public static async ValueTask<Result<string, string>> Verified(
    object handle, string token, long now, long leeway, string issuer, string audience)
{
    var keys = (Keys)handle;
    string algorithm;
    try
    {
        algorithm = new JsonWebToken(token).Alg;
    }
    catch (ArgumentException)
    {
        return new Error<string>("This is not a token that can be read.");
    }
    // Before anything else, so that no key is used with an algorithm that it is not for, and no token is without one.
    if (algorithm == "none") return new Error<string>("The token is not signed.");
    if (!keys.Algorithms.Contains(algorithm)) return new Error<string>("The token is signed with another algorithm.");
    var result = await new JsonWebTokenHandler().ValidateTokenAsync(token, new TokenValidationParameters
    {
        IssuerSigningKeys = keys.Verifying,
        ValidAlgorithms = keys.Algorithms,
        TryAllIssuerSigningKeys = true,
        ValidateIssuer = issuer != "",
        ValidIssuer = issuer,
        ValidateAudience = audience != "",
        ValidAudience = audience,
        // Checked below, with the time of the program.
        ValidateLifetime = false,
        RequireExpirationTime = false,
    });
    if (!result.IsValid) return new Error<string>(Reason(result.Exception));
    var accepted = (JsonWebToken)result.SecurityToken;
    // A header that says that it must be understood, and is not.
    if (accepted.TryGetHeaderValue<object>("crit", out _)) return new Error<string>("The token needs what is not supported.");
    if (accepted.ValidTo == DateTime.MinValue) return new Error<string>("The token has no expiration time.");
    if (now - leeway >= Milliseconds(accepted.ValidTo)) return new Error<string>("The token has expired.");
    if (accepted.ValidFrom != DateTime.MinValue && now + leeway < Milliseconds(accepted.ValidFrom))
        return new Error<string>("The token is not valid yet.");
    if (audience == "" && accepted.TryGetPayloadValue<object>("aud", out _))
        return new Error<string>("The token is for another audience.");
    return new Ok<string>(Base64UrlEncoder.Decode(accepted.EncodedPayload));
}

private static long Milliseconds(DateTime time) => new DateTimeOffset(time, TimeSpan.Zero).ToUnixTimeMilliseconds();

private static string Reason(Exception exception) => exception switch
{
    SecurityTokenInvalidAlgorithmException => "The token is signed with another algorithm.",
    SecurityTokenSignatureKeyNotFoundException or SecurityTokenInvalidSignatureException =>
        "The signature is not that of the key.",
    SecurityTokenInvalidIssuerException => "The token is from another issuer.",
    SecurityTokenInvalidAudienceException => "The token is for another audience.",
    _ => "This is not a token that can be read.",
};

--- i
// secret_key returns a key from a secret, which signs with HMAC and verifies what it has signed. It raises
// '#InvalidKey' where the secret has fewer bytes than the digest: 32 for "HS256".
secret_key = (value : String | Bytes, algorithm : "HS256" | "HS384" | "HS512" = "HS256") <- (_ : #Fail[#InvalidKey]) -> #Key {
	secret = value |> (text : String) { encoding.to_utf8(text) } & (encoded : Bytes) { encoded }
	key_of(hmac_key(secret, algorithm))
}

// signing_key returns a key from a private key in PEM, which signs and verifies: an RSA key with "RS256", or "PS256" if
// asked for, and a key of an elliptic curve with the algorithm of its curve, such as "ES256" for P-256. An 'algorithm'
// of "" takes the first that the key allows. It raises '#InvalidKey' where the key cannot be read, is too weak, or does
// not allow the algorithm.
signing_key = (pem : String, algorithm : String = "") <- (_ : #Fail[#InvalidKey]) -> #Key {
	key_of(pem_key(pem, algorithm, signs = #True()))
}

// verifying_key returns a key from a public key in PEM, which verifies what its private key has signed. 'algorithm' is
// as for 'signing_key', and so are the failures.
verifying_key = (pem : String, algorithm : String = "") <- (_ : #Fail[#InvalidKey]) -> #Key {
	key_of(pem_key(pem, algorithm, signs = #False()))
}

// key_set returns a key that verifies with the public keys of a document of JSON Web Keys (JWKS), such as the one that
// a provider of identities publishes. It raises '#InvalidKey' where the document has none.
key_set = (document : String) <- (_ : #Fail[#InvalidKey]) -> #Key { key_of(key_set_of(document)) }

key_of : (Result[Any, String]) <- (#Fail[#InvalidKey]) -> #Key =
	  (#Ok(handle)) { #Key(handle = handle) }
	& (#Error(message)) { raise(#InvalidKey(message = message)) }

// sign returns a token with these claims, which 'schema' writes as a record, signed with 'key' and valid for 'lifetime'
// from now. 'issuer' and 'audience' are written as the claims 'iss' and 'aud', unless they are empty. It stops the
// program where the claims are not a record, or the key only verifies.
sign = [A](
	key      : #Key,
	schema   : schemas.#Schema[A],
	claims   : A,
	lifetime : time.#Duration,
	issuer   : String = "",
	audience : String = "",
) <- (clock : #Clock) -> String {
	payload = schemas.encode(schema, claims)
		|> (members : #Map[String, Json]) { json.stringify(members) }
		 & (_) { panic("jose.sign: the claims of a token are a record.") }
	signed(key.handle, payload, clock.now(), lifetime.milliseconds, issuer, audience)
}

// verify returns the claims of a token that 'key' accepts, read with 'schema'. An 'issuer' is checked if it is given,
// and so is the 'audience'. A clock that is 'leeway' apart from the one of the signer does not refuse a token. It
// raises '#Refused' where the key does not accept the token, or its claims do not fit 'schema'.
verify = [A](
	key      : #Key,
	schema   : schemas.#Schema[A],
	token    : String,
	issuer   : String = "",
	audience : String = "",
	leeway   : time.#Duration = time.seconds(30),
) <- (clock : #Clock, _ : #Fail[#Refused]) -> A {
	payload = verified(key.handle, token, clock.now(), leeway.milliseconds, issuer, audience)
		|> (#Ok(written)) { written }
		 & (#Error(message)) { raise(#Refused(message = message)) }
	checked = catch(() { schemas.validate(schema, json.parse(payload)) })
		|> (#Ok(result)) { result }
		 & (#Error(json.#InvalidJson(..))) { raise(#Refused(message = "The claims are not JSON.")) }
	checked
	|> (#Ok(claims)) { claims }
	 & (#Error(issues)) { raise(#Refused(message = "The claims do not fit: " <> schemas.report(issues))) }
}
