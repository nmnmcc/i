# OpenTelemetry

Sends the spans, measurements, and messages of a program to a collector of [OpenTelemetry](https://opentelemetry.io), such
as the OpenTelemetry Collector, Jaeger, or Grafana. The package writes
[OTLP protobuf messages](https://github.com/open-telemetry/opentelemetry-proto/tree/main/opentelemetry/proto)
in i and sends them with the standard HTTP client. To use it, add a dependency in `i.toml`.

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
| metrics | the measurements of `std/system/telemetry`, request durations, and the number of live objects in the i runtime |
| logs | the messages of `#Log`, with their fields, which also go to standard error as before; those of the level `debug` only if `I_LOG` is `debug` |

The endpoint defaults to `OTEL_EXPORTER_OTLP_ENDPOINT` or `http://localhost:4318` for HTTP/protobuf.
Set `OTEL_EXPORTER_OTLP_PROTOCOL=grpc` for gRPC on port 4317. The exporter also reads
`OTEL_EXPORTER_OTLP_HEADERS`, `OTEL_EXPORTER_OTLP_TIMEOUT` (in milliseconds), and
`OTEL_EXPORTER_OTLP_COMPRESSION=gzip`. Signal-specific values such as `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT`
take precedence over the common values. An explicit `endpoint` overrides all endpoint variables.

The exporter sends a batch every second or after 512 records. While a collector is slow, it buffers up to
2,048 more records. It drops excess records and does not retry failed exports. On return or failure, it
waits for the final batch.

HTTP requests carry a W3C `traceparent` header so that the receiving server can continue the trace.

## Tests

`i test pkgs/otel` runs the tests of the package. They need no services: a collector of their own receives what the
programs of the tests send.
