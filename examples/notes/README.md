# Notes

A program that keeps notes and offers them over HTTP, over JSON-RPC, with GraphQL, with gRPC, and to language models over
the Model Context Protocol: on a connection for each call, on one for many calls, and on standard input and output. It
visits itself in each of these ways and prints what the visitor saw, which is the same every time.

## What it demonstrates

- **One description, many protocols.** [`contract`](src/contract.i) says what the procedures take, answer, and raise. A
  protocol is a function from the handlers to a server, and for the client a value of `#Remote`. Neither
  [`service`](src/service.i) nor [`client`](src/client.i) changes when a protocol is added.
- **Notes that lead to others.** With GraphQL a client says what it needs in one request. [`service`](src/service.i) links
  `related` to a note, which finds the related ones of all notes in an answer at once. The types follow from the contract.
- **A service for other languages.** With gRPC the same procedures are the service `notes.v1.Notes`. The argument `proto`
  prints its definitions, from which other programs make their clients, and tools ask the server for them.
- **Tools for a model.** Over the Model Context Protocol, each procedure is a tool, whose description and schema are
  those of the contract, and a note is also a resource with the address `notes://1`. `follow_notes` is a tool that lasts
  until the client cancels it, and each note is a message about its progress.
- **News.** `follow_notes` is a subscription: the notes that there are, and then each new one. The service publishes to a
  topic, which passes a note to everyone who follows. It subscribes before it looks at what there is, so that no note is
  missed in between.
- **A service made of functions.** `#Notes` says what the handlers need of a place for notes, and `store.memory` is one.
  A database would be another.
- **Tests without a server.** [`service_test`](src/service_test.i) calls the handlers through `rpc.local`.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | the protocols, and visits over each of them |
| [`contract`](src/contract.i) | the procedures, where they are in the HTTP interface, and what is a resource |
| [`service`](src/service.i) | what answers each procedure |
| [`store`](src/store.i) | where the notes are: the service `#Notes` |
| [`client`](src/client.i) | the calls and their results |
| [`service_test`](src/service_test.i) | tests of the handlers |

```console
$ i run examples/notes
$ i test examples/notes
$ i run examples/notes -- serve             # port 8080, or 'serve 9000' for another
$ curl -s http://127.0.0.1:8080/notes --json '{"title": "Bread", "text": "flour, water, salt"}'
$ curl -s http://127.0.0.1:8080/rpc --json '{"jsonrpc": "2.0", "id": 1, "method": "find_note", "params": [1]}'
$ curl -s http://127.0.0.1:8080/graphql --json '{"query": "{ searchNotes(words: \"salt\") { title related { title } } }"}'
$ curl -sN http://127.0.0.1:8080/news       # each new note, until you stop it
$ grpcurl -plaintext -d '{"words": "salt"}' 127.0.0.1:8080 notes.v1.Notes/SearchNotes
$ i run examples/notes -- proto             # the definitions for other languages
$ echo '{"jsonrpc": "2.0", "id": 1, "method": "rpc.discover"}' | i run examples/notes -- stdio
$ claude mcp add notes -- i run examples/notes -- mcp     # or another program that has a model
```
