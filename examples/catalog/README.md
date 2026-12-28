# Lending library

Reads the records of a lending library as JSON, reports which loans are out or late, and totals the fines. Records
that are not valid are reported with every problem and its place.

## What it demonstrates

- **Data described once.** [`model`](src/model.i) describes each record with `@schemas.of`. Reading, checking, and the
  JSON Schema that the program prints at the end follow from it.
- **Nominal types and unions in JSON.** The status of a loan is one of three types, and the output names each with a
  `$type` member.
- **Failures that have types.** Text that is not JSON, records that the schema does not accept, and a loan that names
  an unknown book are different failures, and [`main`](src/main.i) handles each.
- **Time as a service.** The program reads the date through `#Clock`, and `clock.virtual` sets it, so that the output is
  the same every day.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | reads, reports, and handles failures |
| [`model`](src/model.i) | the records and their schemas |
| [`report`](src/report.i) | the status of each loan and the fines |
| [`input`](src/input.i) | the sample records |

```console
$ i run examples/catalog
```
