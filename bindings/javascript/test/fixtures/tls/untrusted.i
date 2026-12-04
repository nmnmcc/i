(
	i/net
	i/tls
	i/task
	i/stdio
	i/resource
	i/fail
	i/core
)

// The client dials with no roots for the test CA, so it rejects the server's
// certificate and goes away during the handshake. Both ends must fail with
// a TlsError, and neither may wait for ever: io.test.mjs puts the PEM text
// of server.pem and server.key in place of the two @...@ words.
stage = (result) {
	result |>
		(Ok(_)) { "ok" }
		& (Error(tls.TlsError(stage = s, reason = _))) { s }
}

main = () {
	resource.scoped(() {
		listener = net.listen("127.0.0.1", 0)
		port = net.local_port(listener)
		ident = tls.identity(<<"@SERVER_PEM@":utf8>>, <<"@SERVER_KEY@":utf8>>)
		opts = tls.options()
		task.run(() {
			task.scope((scope) {
				server = task.go(scope, () {
					resource.scoped(() {
						stream = net.accept(listener)
						stage(fail.catch(() {
							tls.accept(stream, ident, opts)
							()
						}))
					})
				})
				client = resource.scoped(() {
					stream = net.connect("localhost", port)
					stage(fail.catch(() {
						tls.connect(stream, "localhost", opts)
						()
					}))
				})
				stdio.print(core.concat(["client ", client, ", server ", task.join(server)]))
			})
		})
	})
}
