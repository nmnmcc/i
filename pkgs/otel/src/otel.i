// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Sends the spans, measurements, and messages of a program to a collector of OpenTelemetry, such as the OpenTelemetry
// Collector, Jaeger, or Grafana, with the protocol OTLP:
//
//     greet = (_ : #Request) -> #Response { http.text("Hello") }
//
//     main = () { otel.live("greeter", () { server.listen(greet, 8080) }) }
//
// It sends the spans and measurements of 'std/system/telemetry', those of the requests that the program answers and
// makes, the measurements of the runtime of .NET, and the messages of '#Log', which also go where they went before. The
// variables of the environment that OpenTelemetry defines, such as 'OTEL_EXPORTER_OTLP_ENDPOINT', apply.

(
	live,
)

--- csharp Microsoft.AspNetCore.App
using System;
using System.Collections.Generic;
using Microsoft.Extensions.Logging;
using OpenTelemetry;
using OpenTelemetry.Exporter;
using OpenTelemetry.Logs;
using OpenTelemetry.Metrics;
using OpenTelemetry.Resources;
using OpenTelemetry.Trace;
using I.Runtime;

private sealed class Sending : IDisposable
{
    private readonly TracerProvider spans;
    private readonly MeterProvider measurements;
    private readonly ILoggerFactory messages;
    public readonly ILogger Log;

    public Sending(string service, string endpoint)
    {
        var resource = ResourceBuilder.CreateDefault().AddService(service);
        Action<OtlpExporterOptions> To(string signal) => options =>
        {
            // The specification of OpenTelemetry prefers HTTP, the library of .NET gRPC.
            if (Environment.GetEnvironmentVariable("OTEL_EXPORTER_OTLP_PROTOCOL") is null)
                options.Protocol = OtlpExportProtocol.HttpProtobuf;
            if (endpoint == "") return;
            var path = options.Protocol == OtlpExportProtocol.HttpProtobuf ? "/v1/" + signal : "";
            options.Endpoint = new Uri(endpoint.TrimEnd('/') + path);
        };
        spans = Sdk.CreateTracerProviderBuilder()
            .SetResourceBuilder(resource)
            .AddSource("i", "Microsoft.AspNetCore", "System.Net.Http")
            .AddOtlpExporter(To("traces"))
            .Build();
        measurements = Sdk.CreateMeterProviderBuilder()
            .SetResourceBuilder(resource)
            .AddMeter("i", "Microsoft.AspNetCore.Hosting", "Microsoft.AspNetCore.Server.Kestrel", "System.Net.Http",
                "System.Runtime")
            .AddOtlpExporter(To("metrics"))
            .Build();
        messages = LoggerFactory.Create(builder => builder.SetMinimumLevel(LogLevel.Debug).AddOpenTelemetry(options =>
        {
            options.SetResourceBuilder(resource);
            options.IncludeFormattedMessage = true;
            options.AddOtlpExporter(To("logs"));
        }));
        Log = messages.CreateLogger("i");
    }

    public void Dispose()
    {
        spans.Dispose();
        measurements.Dispose();
        messages.Dispose();
    }
}

public static object Connect(string service, string endpoint) => new Sending(service, endpoint);

public static void Disconnect(object sending) => ((Sending)sending).Dispose();

public static void Send(object sending, string level, string message, object fields)
{
    var set = (SetValue)fields;
    var state = new List<KeyValuePair<string, object>>();
    for (var i = 0; i < set.Shape.Labels.Length; i++)
    {
        var value = set.Fields[set.Shape.Positions + i];
        state.Add(new(set.Shape.Labels[i], value is long or double or string ? value : Runtime.Show(value)));
    }
    var severity = level switch { "debug" => LogLevel.Debug, "info" => LogLevel.Information, "warn" => LogLevel.Warning, _ => LogLevel.Error };
    ((Sending)sending).Log.Log(severity, default, (IReadOnlyList<KeyValuePair<string, object>>)state, null, (_, _) => message);
}

--- i
// live calls 'body' with telemetry and a log whose records also go to the collector at 'endpoint', as those of
// 'service'. Without an endpoint, the variables of the environment say where, and otherwise it is
// 'http://localhost:4318'. What is still waiting is sent when 'body' returns or fails. A message of the level 'debug'
// is sent only if 'I_LOG' is 'debug'.
live = [A, N](service : String, body : () <- (..N, #Log, #Telemetry) -> A, endpoint : String = "") <- (
	log     : #Log,
	process : #Process,
	foreign : #Foreign,
) -> A {
	exporter = connect(service, endpoint)
	verbose = process.variable("I_LOG") == #Some("debug")
	// The operations of the log need no service, so they keep the one that sends.
	forward = (level : "debug" | "info" | "warn" | "error", message : String, fields : Any) {
		send(exporter, level, message, fields) <- (foreign)
	}
	ensure(
		() {
			body() <- (
				#Log(
					debug = (message, .. = fields) {
						@if(verbose, forward("debug", message, fields), ())
						log.debug(message, ..fields)
					},
					info = (message, .. = fields) {
						forward("info", message, fields)
						log.info(message, ..fields)
					},
					warn = (message, .. = fields) {
						forward("warn", message, fields)
						log.warn(message, ..fields)
					},
					error = (message, .. = fields) {
						forward("error", message, fields)
						log.error(message, ..fields)
					},
				),
				telemetry.live(),
			)
		},
		() { disconnect(exporter) },
	)
}
