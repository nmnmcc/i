# Club

A club welcomes its new members by mail. Signing up saves the member and the mail in one transaction, and workers send
the mails, also those of other programs that use the same tables. The program uses a database in memory and a clock that
moves by itself, or a server of PostgreSQL, MySQL, or MariaDB and the real clock.

## What it demonstrates

- **Jobs that a database keeps.** [`mail`](src/mail.i) has a queue of `std/jobs`. A mail that cannot be sent now is
  sent again, and one whose address does not exist is kept as failed.
- **Work that happens only if the change does.** [`club`](src/club.i) adds the job in the transaction that saves the
  member, so a name that is taken sends no mail.
- **One program, four databases.** [`club`](src/club.i) is written once, with `std/sql/orm`. Only [`main`](src/main.i) names
  a database: it chooses the driver by the URL.
- **Packages of the toolchain.** [`i.toml`](i.toml) asks for `postgresql` and `mysql` with `{ toolchain = true }`.
- **Services as test doubles.** The mail server is the service `#Mailer`: [`main`](src/main.i) simulates one, and
  [`club_test`](src/club_test.i) one that writes down what it sends.
- **Time as a service.** The waits between the tries take seconds with a server, and no time in the tests.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | who signs up, a simulated mail server, and the choice of the database |
| [`club`](src/club.i) | the members, and signing up |
| [`mail`](src/mail.i) | the queue of the welcome mails, and how one is sent |
| [`club_test`](src/club_test.i) | the tests of `club` and `mail` |

```console
$ i test examples/club
$ i run examples/club
$ i run examples/club -- postgresql://user:password@localhost/club
```

The last command creates the tables `member` and `i_jobs` in that database, unless they are there, and leaves them there.
Start the command several times at once to see the programs share the mails.
