# Bookmarks

A small web service that keeps bookmarks, and a client that visits it. The program starts the server on a free port of
this computer, calls every endpoint, and prints what the server logged.

## What it demonstrates

- **One description.** [`contract`](src/contract.i) says what each endpoint takes and returns, with schemas. The
  server, the client, the checks of requests, and the OpenAPI document follow from it.
- **Typed errors.** An endpoint lists what can go wrong and the status of each case. The server raises a value, and
  the client receives the same value.
- **State as a service.** [`service`](src/service.i) keeps the bookmarks in `#State`. Requests are answered at the same
  time, so it decides and writes in one step with `states.modify`.
- **Middleware and credentials without features for them.** [`middleware`](src/middleware.i) is a function from a
  handler to a handler. A handler that needs the request declares it, and the [client](src/client.i) adds its token
  with an `#Http` of its own around another.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | starts the service and visits it, or serves until interrupted |
| [`contract`](src/contract.i) | the data, the errors, and the endpoints |
| [`service`](src/service.i) | what answers each endpoint |
| [`middleware`](src/middleware.i) | logging of each request |
| [`client`](src/client.i) | the calls and their results |

```console
$ i run examples/bookmarks
$ i run examples/bookmarks -- serve          # port 8080, or 'serve 9000' for another
$ curl -s http://127.0.0.1:8080/openapi.json
$ curl -s -X POST http://127.0.0.1:8080/bookmarks -H 'Authorization: Bearer open sesame' \
    -d '{"url": "https://example.com", "title": "Example"}'
```
