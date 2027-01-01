# SPDX-License-Identifier: GPL-3.0-or-later
"""Count connections at a peer outside the i runtime."""
import os
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Peer(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        self.server.clients.add(self.client_address)
        self.send_response(200)
        self.send_header("Content-Length", "4")
        self.end_headers()
        self.wfile.write(b"echo")

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory() as directory, ThreadingHTTPServer(("127.0.0.1", 0), Peer) as peer:
    source = Path(directory) / "client.i"
    source.write_text("""// SPDX-License-Identifier: GPL-3.0-or-later
main = () <- (process : #Process) {
	url = arrays.at(process.arguments(), 0)
	http.live(() {
		arrays.each(arrays.range(0, 12), (_) { print(http.body_text(http.get(url))) })
	})
}
""")
    peer.clients = set()
    url = f"http://127.0.0.1:{peer.server_port}/"
    threading.Thread(target=peer.serve_forever, daemon=True).start()
    try:
        program = subprocess.run(
            [os.getenv("I_COMPILER", "bin/i"), "run", source, "--", url],
            env=dict(os.environ, I_LEAKS="1"), check=True, capture_output=True, timeout=60,
        )
        assert program.stdout == b"echo\n" * 12, program.stdout
        assert program.stderr == b"leaks: 0\n", program.stderr
        assert len(peer.clients) == 1, peer.clients
    finally:
        peer.shutdown()
