# Guestbook

A web application that a browser uses: pages of HTML, forms, signing in with a session, and a database. Visitors sign
in with a name, write messages, and sign out. It trusts the names; [`bookmarks`](../bookmarks) shows passwords and
tokens.

## What it demonstrates

- **Sessions.** `sessions.handler` gives each browser a session with the name of its visitor, in a cookie that scripts
  cannot read and that other sites cannot use. Signing in begins a new session, and signing out ends it in the store, so
  that a copy of the cookie is worth nothing.
- **A database for everything.** The messages and the sessions are in SQLite, so both survive a restart of the server.
- **Text stays text.** [`pages`](src/pages.i) escapes what visitors write, so `<world>` appears as it was written.
- **A browser without a browser.** [`browser`](src/browser.i) calls the handler with `http.fixed`, keeps the cookie of
  the session, and sends the forms, so the whole flow runs without a network.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | serves the guestbook, or visits it |
| [`site`](src/site.i) | what answers the browser |
| [`pages`](src/pages.i) | the page, with what visitors wrote escaped |
| [`browser`](src/browser.i) | the visit that the program shows |

```console
$ i run examples/guestbook
$ i run examples/guestbook -- serve          # then open http://localhost:8080
```

Serving without HTTPS, as here, needs `secure = #False()` in `sessions.handler`. A site on the internet has a certificate
and leaves it out.
