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

// A #Key signs or verifies tokens with the algorithms that it allows. 'show' never includes key material.
#Key = (entries = Array[Entry], signs = Bool)

Entry = (handle = Any, allows = Array[String], id = String)
Object = #Map[String, Json]

to_source = (_ : #Key) -> String { "jose.#Key(..)" }

// #InvalidKey says why a key cannot be read, or that it is too weak.
#InvalidKey = (message = String)

// #Refused says why a token is not accepted.
#Refused = (message = String)

read_pem : (String, Bool) -> (Array[Any], String) = @extern("jose_read_pem", pure = #True())
read_public : (String, Bytes, Bytes) -> Array[Any] = @extern("jose_read_public", pure = #True())
signature : (Any, String, Bytes) -> Bytes = @extern("jose_signature", pure = #True())
accepts : (Any, String, Bytes, Bytes) -> Bool = @extern("jose_accepts", pure = #True())

invalid = (message : String) <- (_ : #Fail[#InvalidKey]) -> Never { raise(#InvalidKey(message = message)) }

one = (handle : Any, algorithm : String, signs : Bool) -> #Key {
	#Key(entries = arrays.of((handle = handle, allows = arrays.of(algorithm), id = "")), signs = signs)
}

// secret_key returns a key from a secret, which signs with HMAC and verifies what it has signed. It raises
// '#InvalidKey' where the secret has fewer bytes than the digest, such as 32 for "HS256".
secret_key = (value : String | Bytes, algorithm : "HS256" | "HS384" | "HS512" = "HS256") <- (_ : #Fail[#InvalidKey]) -> #Key {
	secret = value |> (text : String) { encoding.to_utf8(text) } & (encoded : Bytes) { encoded }
	needed = algorithm |> ("HS256") { 32 } & ("HS384") { 48 } & ("HS512") { 64 }
	@if(bytes.length(secret) < needed, invalid("A secret for " <> algorithm <> " needs at least " <> show(needed) <> " bytes."), ())
	one(secret, algorithm, #True())
}

algorithms = (family : String) -> Array[String] {
	@if(family == "RSA", arrays.of("RS256", "RS384", "RS512", "PS256", "PS384", "PS512"), arrays.of(family))
}

pem_key = (pem : String, algorithm : String, signs : Bool) <- (_ : #Fail[#InvalidKey]) -> #Key {
	(keys, family) = read_pem(pem, signs)
	handle = arrays.first(keys) |> (#Some(key)) { key } & (#None()) { invalid(family) }
	allowed = algorithms(family)
	chosen = @if(algorithm == "", arrays.at(allowed, 0), algorithm)
	@if(arrays.contains(allowed, chosen), one(handle, chosen, signs), {
		invalid("This key is not for '" <> chosen <> "', but for " <> strings.join(allowed, ", ") <> ".")
	})
}

// signing_key reads a private key in PEM. The default is RS256 for RSA and the algorithm of the curve for EC.
signing_key = (pem : String, algorithm : String = "") <- (_ : #Fail[#InvalidKey]) -> #Key {
	pem_key(pem, algorithm, #True())
}

// verifying_key reads the public key that verifies what its private key has signed.
verifying_key = (pem : String, algorithm : String = "") <- (_ : #Fail[#InvalidKey]) -> #Key {
	pem_key(pem, algorithm, #False())
}

// Accept only the unpadded URL alphabet, including its canonical last character.
decode = (part : String) -> Option[Bytes] {
	options.filter(encoding.from_base64_url(part), (value) { encoding.to_base64_url(value) == part })
}

text_of = (value : Json, name : String) -> String {
	json.get(value, name) |> (#Some(text : String)) { text } & (_) { "" }
}

field = (value : Json, name : String) -> Bytes {
	options.default_value(decode(text_of(value, name)), bytes.empty())
}

permits = (value : Json, name : String, wanted : String) -> Bool {
	json.get(value, name)
	|> (#None()) { #True() }
	 & (#Some(text : String)) { text == wanted }
	 & (_) { #False() }
}

entry_of = (value : Json) -> Option[Entry] {
	family = text_of(value, "kty")
		|> ("RSA") { "RSA" }
		 & ("EC") {
			text_of(value, "crv")
			|> ("P-256") { "ES256" }
			 & ("P-384") { "ES384" }
			 & ("P-521") { "ES512" }
			 & (_) { "" }
		 }
		 & (_) { "" }
	uses = json.get(value, "key_ops")
		|> (#None()) { #True() }
		 & (#Some(ops : Array[String])) { arrays.contains(ops, "verify") }
		 & (_) { #False() }
	allowed = arrays.filter(algorithms(family), (name) { permits(value, "alg", name) })
	@if(family == "" || not(uses) || not(permits(value, "use", "sig")) || arrays.is_empty(allowed), #None(), {
		left = field(value, @if(family == "RSA", "n", "x"))
		right = field(value, @if(family == "RSA", "e", "y"))
		options.map(arrays.first(read_public(family, left, right)), (handle) {
			(handle = handle, allows = allowed, id = text_of(value, "kid"))
		})
	})
}

// key_set returns a key that verifies with the public keys of a JSON Web Key Set (JWKS).
key_set = (document : String) <- (_ : #Fail[#InvalidKey]) -> #Key {
	bad = "This is not a set of JSON Web Keys."
	value = catch(() { json.parse(document) }) |> (#Ok(parsed)) { parsed } & (#Error(_)) { invalid(bad) }
	entries = json.get(value, "keys")
		|> (#Some(keys : Array[Json])) { arrays.choose(keys, entry_of) }
		 & (_) { invalid(bad) }
	@if(arrays.is_empty(entries), invalid("The set of keys has no public key that verifies signatures."), ())
	#Key(entries = entries, signs = #False())
}

// sign returns a token with these claims, which 'schema' writes as a record, signed with 'key' and valid for 'lifetime'
// from now. 'issuer' and 'audience' become 'iss' and 'aud' unless empty.
sign = [A](
	key      : #Key,
	schema   : schemas.#Schema[A],
	claims   : A,
	lifetime : time.#Duration,
	issuer   : String = "",
	audience : String = "",
) <- (clock : #Clock) -> String {
	@if(key.signs, (), panic("jose.sign: this key verifies only."))
	entry = arrays.at(key.entries, 0)
	algorithm = arrays.at(entry.allows, 0)
	header = json.object(alg = algorithm, typ = "JWT")
	members = schemas.encode(schema, claims)
		|> (record : Object) { record }
		 & (_) { panic("jose.sign: the claims of a token are a record.") }
	now = clock.now()
	timed = maps.insert(maps.insert(members, "iat", now / 1000), "exp", { now + lifetime.milliseconds } / 1000)
	issued = @if(issuer == "", timed, maps.insert(timed, "iss", issuer))
	payload = @if(audience == "", issued, maps.insert(issued, "aud", audience))
	input = encoding.to_base64_url(json.stringify(header)) <> "." <> encoding.to_base64_url(json.stringify(payload))
	input <> "." <> encoding.to_base64_url(signature(entry.handle, algorithm, encoding.to_utf8(input)))
}

refuse = (message : String) <- (_ : #Fail[#Refused]) -> Never { raise(#Refused(message = message)) }

unreadable = () <- (_ : #Fail[#Refused]) -> Never { refuse("This is not a token that can be read.") }

object_of = (part : String) <- (_ : #Fail[#Refused]) -> Object {
	text = options.flat_map(decode(part), encoding.from_utf8) |> (#Some(value)) { value } & (#None()) { unreadable() }
	catch(() { json.parse(text) })
	|> (#Ok(value : Object)) { value }
	 & (_) { unreadable() }
}

authenticated = (key : #Key, token : String) <- (_ : #Fail[#Refused]) -> Object {
	parts = strings.split(token, ".")
	@if(arrays.length(parts) == 3, (), unreadable())
	first = arrays.at(parts, 0)
	second = arrays.at(parts, 1)
	header = object_of(first)
	algorithm = text_of(header, "alg")
	@if(algorithm == "", unreadable(), ())
	@if(algorithm == "none", refuse("The token is not signed."), ())
	allowed = arrays.filter(key.entries, (entry) { arrays.contains(entry.allows, algorithm) })
	@if(arrays.is_empty(allowed), refuse("The token is signed with another algorithm."), ())
	input = encoding.to_utf8(first <> "." <> second)
	signed = decode(arrays.at(parts, 2)) |> (#Some(value)) { value } & (#None()) { unreadable() }
	id = text_of(header, "kid")
	valid = arrays.exists(allowed, (entry) {
		{ id == "" || entry.id == "" || id == entry.id } && accepts(entry.handle, algorithm, input, signed)
	})
	@if(valid, (), refuse("The signature is not that of the key."))
	@if(maps.contains_key(header, "crit"), refuse("The token needs what is not supported."), ())
	object_of(second)
}

date_of = (value : Json) <- (_ : #Fail[#Refused]) -> Int {
	value
	|> (seconds : Int) {
		@if(seconds < math.min_int / 1000 || seconds > math.max_int / 1000, unreadable(), seconds * 1000)
	}
	 & (_) { unreadable() }
}

// verify checks a signature and reads the authenticated claims with 'schema'. A clock within 'leeway' of the signer
// accepts the same time interval. A token that names an audience requires that audience.
verify = [A](
	key      : #Key,
	schema   : schemas.#Schema[A],
	token    : String,
	issuer   : String = "",
	audience : String = "",
	leeway   : time.#Duration = time.seconds(30),
) <- (clock : #Clock, _ : #Fail[#Refused]) -> A {
	payload = authenticated(key, token)
	@if(issuer != "" && issuer != text_of(payload, "iss"), refuse("The token is from another issuer."), ())
	intended = maps.get(payload, "aud")
		|> (#None()) { audience == "" }
		 & (#Some(name : String)) { audience != "" && audience == name }
		 & (#Some(names : Array[String])) { audience != "" && arrays.contains(names, audience) }
		 & (_) { #False() }
	@if(intended, (), refuse("The token is for another audience."))
	now = clock.now()
	expires = maps.get(payload, "exp")
		|> (#Some(value)) { date_of(value) }
		 & (#None()) { refuse("The token has no expiration time.") }
	@if(now - leeway.milliseconds >= expires, refuse("The token has expired."), ())
	maps.get(payload, "nbf")
	|> (#Some(value)) { @if(now + leeway.milliseconds < date_of(value), refuse("The token is not valid yet."), ()) }
	 & (#None()) { () }
	schemas.validate(schema, payload)
	|> (#Ok(claims)) { claims }
	 & (#Error(issues)) { refuse("The claims do not fit: " <> schemas.report(issues)) }
}
