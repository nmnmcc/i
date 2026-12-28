# JOSE

Signed tokens as [JOSE](https://jose.readthedocs.io) defines them: JSON Web Tokens ([RFC 7519](https://www.rfc-editor.org/rfc/rfc7519))
signed with a secret or with a private key, on
[Microsoft.IdentityModel](https://github.com/AzureAD/azure-activedirectory-identitymodel-extensions-for-dotnet). It comes
with the toolchain, and a project asks for it in `i.toml`:

```toml
[dependencies]
jose = { toolchain = true }
```

A program signs claims that a schema describes, and whoever has the key reads them back:

```i
(
	jose/jose,
)

claims = @schemas.of((user = schemas.string))

sign_in = (name : String, key : jose.#Key) <- (_ : #Clock) -> String {
	jose.sign(key, claims, (user = name), time.hours(1), issuer = "https://example.com")
}

signed_in = (token : String, key : jose.#Key) <- (_ : #Clock, _ : #Fail[jose.#Refused]) -> String {
	jose.verify(key, claims, token, issuer = "https://example.com").user
}

main = () {
	key = jose.secret_key(random.bytes(32))
	print(signed_in(sign_in("ada", key), key))
}
```

| Key | Signs | Verifies | Algorithms |
|---|---|---|---|
| `jose.secret_key(bytes)` | yes | yes | `HS256` (at least 32 bytes), `HS384`, `HS512` |
| `jose.signing_key(pem)` | yes | yes | RSA: `RS256`, or `PS256` and others if asked for; elliptic curves: `ES256`, `ES384`, `ES512` |
| `jose.verifying_key(pem)` | no | yes | the same |
| `jose.key_set(jwks)` | no | yes | the public keys that a provider of identities publishes |

The key decides which algorithms count, so a token cannot choose another one. A token is refused without a signature or
an expiration time, after its time, before its `nbf`, with a `crit` header, and, as RFC 7519 asks, when it names an
audience that `verify` was not told to be. The time is that of `#Clock`, so a test decides it.

EdDSA, which .NET does not have, and encrypted tokens (JWE) are not supported.

## Tests

`i test pkgs/jose` runs the tests of the package. They need no services.
