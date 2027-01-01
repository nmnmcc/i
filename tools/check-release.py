#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Serve a single host's release and test it through its public installer."""

from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile
import threading


class Mirror(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


root = Path(__file__).resolve().parents[1]
release = Path(sys.argv[1]).resolve()
platform = sys.argv[2]
with tarfile.open(release / f"i-{platform}.tar.gz") as archive:
    prefix = "i/lib/i/"
    for entry in archive:
        assert not any(".xattr." in key for key in entry.pax_headers), entry.name
    tools = {entry.name.removeprefix(prefix + "bin/") for entry in archive
             if entry.name.startswith(prefix + "bin/") and entry.isfile() and entry.mode & 0o111}
    assert tools == {"i", "ilsp", "pm"}, tools
    notices = archive.extractfile(prefix + "THIRD-PARTY-NOTICES.md").read().decode()
    assert notices == (root / "THIRD-PARTY-NOTICES.md").read_text()
    licenses = re.findall(r"\| `([^\s`]+)` \|$", notices, re.M)
    if "musl" in platform:
        licenses.append("MUSL-COPYRIGHT")
    else:
        licenses.remove("LIBUCONTEXT-LICENSE")
        if platform.startswith("linux") and Path("/usr/share/doc/libc6/copyright").exists():
            licenses += ["GLIBC-COPYRIGHT", "LGPL-2.1"]
    for file in ["LICENSE", "RUNTIME-EXCEPTION", *licenses]:
        assert archive.getmember(prefix + file).size > 0, file
    for name in ("i", "ilsp", "pm", "libi.a", "libexpand.a"):
        data = archive.extractfile(prefix + "bin/" + name).read()
        assert (str(root) + "/").encode() not in data, f"{name} contains the build directory"

with tempfile.TemporaryDirectory() as mirror:
    subprocess.run([root / "tools/mirror.sh", release, mirror, platform], check=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), partial(Mirror, directory=mirror)) as server:
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            url = f"http://127.0.0.1:{server.server_port}"
            subprocess.run([root / "tools/check-install.sh", url, root], check=True, timeout=180)
        finally:
            server.shutdown()
            thread.join()
