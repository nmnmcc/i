# Bookmarks

A small web service that keeps bookmarks, and a client that visits it. The program starts the server on a free port of
this computer, calls every procedure, and prints what the server logged.

## What it demonstrates

- **One description.** [`contract`](src/contract.i) says what each procedure takes and returns, with schemas, and where
  it is in the HTTP interface. The server, the client, the checks of requests, and the OpenAPI document follow from it.
- **Typed errors.** A procedure lists what can go wrong and the status of each case. The server raises a value, and
  the client receives the same value.
- **A store behind a service.** [`service`](src/service.i) reaches the bookmarks through `#Bookmarks`, and
  [`store`](src/store.i) keeps them in memory. Requests are answered at the same time, so `add` decides and writes in one
  step with `states.modify`.
- **Signing in.** The owner signs in with a password, of which the server keeps only the hash of `hashes.hash_password`,
  and gets a token that [`jose`](../../pkgs/jose) signs and verifies.
- **A procedure that says it needs a caller.** `add_bookmark` and `remove_bookmark` are `authenticated`, so the server
  has to answer them with a function that finds out who calls, `require_owner` in [`service`](src/service.i), whatever the
  protocol. The [client](src/client.i) sends its token with `http.authorized`.
- **Middleware without features for it.** [`middleware`](src/middleware.i) is a function from a handler to a handler
  that logs each request.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | starts the service and visits it, or serves until interrupted |
| [`contract`](src/contract.i) | the data, the procedures with their errors, and the endpoints |
| [`service`](src/service.i) | what answers each procedure |
| [`store`](src/store.i) | where the bookmarks are: the service `#Bookmarks` |
| [`middleware`](src/middleware.i) | logging of each request |
| [`tokens`](src/tokens.i) | the tokens of those who have signed in |
| [`client`](src/client.i) | the calls and their results |

```console
$ i run examples/bookmarks
$ i run examples/bookmarks -- serve          # port 8080, or 'serve 9000' for another
$ curl -s http://127.0.0.1:8080/openapi.json
$ token=$(curl -s http://127.0.0.1:8080/session --json '{"password": "open sesame"}' | jq -r .token)
$ curl -s http://127.0.0.1:8080/bookmarks -H "Authorization: Bearer $token" \
    --json '{"url": "https://example.com", "title": "Example"}'
```
