(
	i/net
	i/tls
	i/task
	i/stdio
	i/resource
)

// A TLS round trip on 127.0.0.1, with no outside server: io.test.mjs puts the
// PEM text of server.pem, server.key and ca.pem in place of the three @...@
// words, and runs the program with the Node host.
main = () {
	resource.scoped(() {
		listener = net.listen("127.0.0.1", 0)
		port = net.local_port(listener)
		ident = tls.identity(<<"@SERVER_PEM@":utf8>>, <<"@SERVER_KEY@":utf8>>)
		opts = (..tls.options(), alpn = ["test"], roots = <<"@CA_PEM@":utf8>>)
		task.run(() {
			task.scope((scope) {
				task.go(scope, () {
					resource.scoped(() {
						stream = tls.accept(net.accept(listener), ident, opts)
						assert(tls.alpn(stream) == "test")
						assert(tls.read(stream, 4) == <<"ping":utf8>>)
						tls.write(stream, <<"pong":utf8>>)
					})
				})
				resource.scoped(() {
					stream = tls.dial("localhost", port, opts)
					assert(tls.alpn(stream) == "test")
					tls.write(stream, <<"ping":utf8>>)
					assert(tls.read(stream, 4) == <<"pong":utf8>>)
					()
				})
			})
		})
	})
	stdio.print("tls ok")
}
