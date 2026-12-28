// SPDX-License-Identifier: GPL-3.0-or-later

// The tokens with which the owner shows that they have signed in: they are signed with the key of the server, say what
// the owner is, and are valid for an hour.

(
	(#Key) = jose/jose,
)

(
	issue,
	is_owner,
)

claims = @schemas.of((role = schemas.string))

// issue returns a token that says that its holder is the owner, signed with 'key'.
issue = (key : #Key) <- (_ : #Clock) -> String { jose.sign(key, claims, (role = "owner"), time.hours(1)) }

// is_owner reports whether 'token' is one that 'issue' has signed with 'key', and that is still valid.
is_owner = (key : #Key, token : String) <- (_ : #Clock) -> Bool {
	catch(() { jose.verify(key, claims, token) })
	|> (#Ok(verified)) { verified.role == "owner" }
	 & (#Error(_)) { #False() }
}
