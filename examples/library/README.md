# Library

A service that lends books: a SQLite database, procedures over it with an HTTP interface, and a client that visits it.
The program starts the server on a free port of this computer, with a database in memory and a clock that it moves, and
calls every procedure.

## What it demonstrates

- **Tables with typed columns.** [`tables`](src/tables.i) defines each table once. A query that compares a column with
  a value of another type does not compile, and the rows of a query have the types of the columns.
- **Migrations that are checked.** The history of the database is a list of steps in SQL, each with a name. `orm.check`
  compares what they made with the definitions when the program starts.
- **Changes that happen together.** [`lending`](src/lending.i) looks for a book and lends it in one transaction, so of
  20 who ask for it at once only one gets it. A unique index says the same in the database itself.
- **Errors that stay apart.** A failure of the library, such as `#Lent`, reaches the client with a status of its own. A
  failure of the database stops the request: `sql.or_panic` removes it from the failures of a handler and keeps the
  others.
- **Tests.** [`lending_test`](src/lending_test.i) checks what the library does without its HTTP interface. Each test
  has a database in memory and a clock of its own, on which two weeks pass at once. One of them tries histories that
  nobody wrote: `testing.property` makes them from a schema, and compares the library with a map of who has which book.
  [`service_test`](src/service_test.i) calls the procedures as a client does, but without a server: `rpc.local` passes
  each call to the handlers themselves.
- **Work on a schedule.** [`reminders`](src/reminders.i) adds a job every Monday morning with `jobs.every`, and the job
  reminds whoever has a book that should be back.
- **Time as a service.** The overdue books are found twenty days later without waiting, with `clock.virtual`.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | starts the service and visits it, or serves until interrupted |
| [`tables`](src/tables.i) | the tables, and the history of the database |
| [`lending`](src/lending.i) | what the library does, as functions on its database |
| [`lending_test`](src/lending_test.i) | the tests of `lending` |
| [`service_test`](src/service_test.i) | the tests of `contract` and `service` |
| [`contract`](src/contract.i) | the procedures, the status of each failure, and the endpoints |
| [`service`](src/service.i) | what answers each procedure |
| [`reminders`](src/reminders.i) | the weekly reminders of late books |
| [`reminders_test`](src/reminders_test.i) | the test of `reminders` |

```console
$ i test examples/library
$ i run examples/library
$ i run examples/library -- serve 9000       # keeps the data in 'library.db' of the current directory
$ curl -s http://127.0.0.1:9000/books --json '{"title": "Emma", "author": "Jane Austen"}'
$ curl -s http://127.0.0.1:9000/books
```
