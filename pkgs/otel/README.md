# OpenTelemetry

Sends the spans, measurements, and messages of a program to a collector of [OpenTelemetry](https://opentelemetry.io), such
as the OpenTelemetry Collector, Jaeger, or Grafana, with the protocol OTLP. It is built on the
[OpenTelemetry SDK for .NET](https://github.com/open-telemetry/opentelemetry-dotnet), comes with the toolchain, and a
project asks for it in `i.toml`:

```toml
[dependencies]
otel = { toolchain = true }
```

```i
(
	otel/otel,
)

greet = (_ : #Request) -> #Response { http.text("Hello") }

main = () { otel.live("greeter", () { server.listen(greet, 8080) }) }
```

`otel.live` calls its function with telemetry and a log that also go to the collector, and sends what is still waiting
when the function returns:

| Signal | What is sent |
|---|---|
| traces | the spans of `std/system/telemetry`, and those of the requests that the program answers and makes |
| metrics | the measurements of `std/system/telemetry`, and those of the requests, the server, and the runtime of .NET |
| logs | the messages of `#Log`, with their fields, which also go to standard error as before; those of the level `debug` only if `I_LOG` is `debug` |

The collector is at the address in `endpoint`, or else where the variables of OpenTelemetry say, such as
`OTEL_EXPORTER_OTLP_ENDPOINT`, and otherwise at `http://localhost:4318`. It is reached over HTTP, unless
`OTEL_EXPORTER_OTLP_PROTOCOL` says `grpc`.

A request carries its trace: the program at the other end continues it, because .NET sends and reads the header
`traceparent` of W3C. So the spans of a request that one of your programs makes to another are parts of one trace.

## Tests

`i test pkgs/otel` runs the tests of the package. They need no services: a collector of their own receives what the
programs of the tests send.
