# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the installed language server over its actual byte stream."""

import json
import os
from pathlib import Path
import select
import subprocess
from tempfile import TemporaryDirectory
import time


compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()


class Editor:
    def __init__(self, root):
        self.server = subprocess.Popen(
            [compiler, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            bufsize=0, cwd=root)
        self.serial = 0
        self.notifications = []
        self.patterns = set()
        self.documents = {}
        self.capabilities = self.ask(
            "initialize", rootUri=root.as_uri(), initializationOptions={"runs": True},
            capabilities={"workspace": {"didChangeWatchedFiles": {"dynamicRegistration": True}}},
        )["capabilities"]
        assert self.capabilities["positionEncoding"] == "utf-16"
        self.notify("initialized")

    def send(self, **message):
        payload = json.dumps(dict(jsonrpc="2.0", **message), ensure_ascii=False).encode()
        self.server.stdin.write(f"Content-Length: {len(payload)}\r\n\r\n".encode() + payload)

    def read(self):
        stream = self.server.stdout
        assert select.select([stream], [], [], 60)[0], "No answer from i lsp"
        header = stream.readline()
        assert header.startswith(b"Content-Length: "), header
        size = int(header.split(b":")[1])
        assert stream.readline() == b"\r\n"
        buf = bytearray()
        while len(buf) < size:
            piece = stream.read(size - len(buf))
            assert piece, "Server exited while writing a message"
            buf.extend(piece)
        response = json.loads(buf)
        if response.get("method") == "client/registerCapability":
            for item in response["params"]["registrations"]:
                for watch in item["registerOptions"]["watchers"]:
                    assert watch["globPattern"] not in self.patterns, watch
                    self.patterns.add(watch["globPattern"])
            self.send(id=response["id"], result=None)
        if response.get("method") == "textDocument/publishDiagnostics":
            self.notifications.append(response["params"])
        return response

    def ask(self, method, *, error=None, **params):
        self.serial += 1
        self.send(id=self.serial, method=method, **({"params": params} if params else {}))
        while True:
            response = self.read()
            if response.get("id") != self.serial:
                continue
            if error:
                assert error in response["error"]["message"], response
                return
            assert "result" in response, response
            return response["result"]

    def notify(self, method, **params):
        self.send(method=method, **({"params": params} if params else {}))

    def change(self, path, source):
        uri = path.as_uri()
        version = self.documents.get(uri, 0) + 1
        doc = dict(uri=uri, version=version)
        if version == 1:
            self.notify("textDocument/didOpen", textDocument=dict(doc, languageId="i", text=source))
        else:
            self.notify("textDocument/didChange", textDocument=doc, contentChanges=[dict(text=source)])
        self.documents[uri] = version

    def diagnostics(self, path):
        uri = path.as_uri()
        while True:
            while self.notifications:
                item = self.notifications.pop(0)
                if item["uri"] == uri and item.get("version") == self.documents.get(uri):
                    return item["diagnostics"]
            self.read()

    def close(self, path):
        self.notify("textDocument/didClose", textDocument=dict(uri=path.as_uri()))
        del self.documents[path.as_uri()]
        assert not self.diagnostics(path)

    def stop(self):
        try:
            self.ask("shutdown")
            self.notify("exit")
            assert self.server.wait(timeout=10) == 0
        finally:
            if self.server.poll() is None:
                self.server.kill()
                self.server.wait()


def basic(client, root):
    path = root / "有 空格.i"
    path.write_text("saved = 1\n")
    prefix = 'main = () { print("编译🌿"); print('
    client.change(path, prefix + "1) }\n")
    issue, = client.diagnostics(path)
    assert issue["code"] == "I0405" and "'text' must be String" in issue["message"], issue
    assert issue["codeDescription"]["href"].endswith("/SPEC.md#45--functions")
    assert issue["range"]["start"] == {"line": 0, "character": len(prefix.encode("utf-16-le")) // 2}
    client.change(path, 'main = () {\n     print( "hello" )\n}\n')
    assert client.diagnostics(path) == []
    edit, = client.ask("textDocument/formatting", textDocument={"uri": path.as_uri()})
    assert edit["newText"] == '\tprint("hello")\n', edit
    assert edit["range"] == dict(start=dict(line=1, character=0), end=dict(line=2, character=0))
    assert path.read_text() == "saved = 1\n"
    client.change(path, "main = (")
    assert client.diagnostics(path)
    assert not client.ask("textDocument/formatting", textDocument={"uri": path.as_uri()})
    client.close(path)


def messages(client, root):
    # Exercise an incomplete UTF-8 code point, a second frame already in
    # the stream, and recovery from an invalid JSON message.
    bad = b"content-length: 1\r\n\r\n{"
    data = json.dumps(dict(jsonrpc="2.0", method="completionItem/resolve", id="next",
                           params={"label": "🌱" * 8192}), ensure_ascii=False).encode()
    header = f"Content-Length: {len(data)}\r\n\r\n".encode()
    payload = bad + header + data
    start = payload.index("🌱".encode()) + 1
    for part in (payload[:3], payload[3:start], payload[start:]):
        client.server.stdin.write(part)
    while (error := client.read()).get("method"):
        pass
    assert error["id"] is None and error["error"]["code"] == -32700, error
    response = client.read()
    assert response["id"] == "next" and response["result"]["label"] == "🌱" * 8192
    path = root / "closed.i"
    client.ask("textDocument/definition", textDocument=dict(uri=path.as_uri()), error="Open")
    client.ask("unknown", error="Unknown method")
    client.ask("initialize", error="Unexpected request")


def snapshots(client, root):
    project = root / "draft"
    project.mkdir()
    manifest = project / "i.toml"
    manifest.write_text('name = "draft"\n')
    other = project / "src" / "nested" / "data.i"
    main = project / "src" / "main.i"
    source = "(draft/nested/data)\nmain = () { print(show(data.answer)) }\n"
    client.change(other, "(answer)\nanswer = 42\n")
    client.change(main, source)
    assert not client.diagnostics(main)
    doc = dict(uri=main.as_uri())
    definition = client.ask("textDocument/definition", textDocument=doc, position=position(source, "answer"))
    assert definition["uri"] == other.as_uri(), definition
    assert not main.exists() and not other.exists()
    manifest.write_text("name = [")
    client.notify("workspace/didChangeWatchedFiles", changes=[dict(uri=manifest.as_uri(), type=2)])
    client.change(main, 'main = () { print( "draft" ) }\n')
    errors = client.diagnostics(main)
    assert any(d["code"] == "I0313" for d in errors), errors
    assert client.ask("textDocument/formatting", textDocument=doc)
    manifest.write_text('name = "draft"\n')
    client.change(main, source)
    assert not client.diagnostics(main)
    client.close(main)
    client.close(other)
    assert not (project / "src").exists()


def cancellation(client, root):
    path = root / "never.i"
    hung = ("forever = (written : #Syntax) -> #Syntax { forever(written) }\n"
            "x = @forever(1)\nmain = () { print(show(x)) }\n")
    client.change(path, hung)
    request = dict(textDocument=dict(uri=path.as_uri()))
    client.send(id="cancel", method="textDocument/hover", params=request)
    client.notify("$/cancelRequest", id="cancel")
    while (cancelled := client.read()).get("id") != "cancel":
        pass
    assert cancelled["error"]["code"] == -32800
    client.send(id="cancel", method="textDocument/documentSymbol", params=request)
    time.sleep(1)
    client.change(path, "main = () { () }\n")
    assert not client.diagnostics(path)
    while (symbols := client.read()).get("id") != "cancel":
        pass
    assert [entry["name"] for entry in symbols["result"]] == ["main"], symbols
    client.change(path, hung)
    issues = client.diagnostics(path)
    assert any(issue["code"] == "I0701" and "10 seconds" in issue["message"] for issue in issues), issues
    client.change(path, "main = () { () }\n")
    assert not client.diagnostics(path)
    client.close(path)


def position(source, word, occurrence=0):
    start = source.index(word)
    for _ in range(occurrence):
        start = source.index(word, start + 1)
    prefix = source[:start]
    return dict(line=prefix.count("\n"), character=len(prefix.split("\n")[-1]))


def changed(source, edits):
    lines = source.splitlines(keepends=True)

    def offset(place):
        return sum(len(line) for line in lines[:place["line"]]) + place["character"]

    for edit in sorted(edits, key=lambda e: offset(e["range"]["start"]), reverse=True):
        first, last = (offset(edit["range"][end]) for end in ("start", "end"))
        source = source[:first] + edit["newText"] + source[last:]
    return source


def navigation(client, root):
    path = root / "calls.i"
    source = ("// Twice a number.\ntwice = (n : Int) { n * 2 }\n\nmain = () {\n\tresult = twice(1)\n"
              "\tarrays.each(arrays.of(result), (value) { print(show(value)) })\n}\n")
    client.change(path, source)
    doc = dict(uri=path.as_uri())
    here = dict(textDocument=doc, position=position(source, "twice(1)"))
    assert not client.diagnostics(path)
    hover = client.ask("textDocument/hover", **here)["contents"]["value"]
    assert "twice : (n : Int) -> Int" in hover and "Twice a number." in hover
    definition = client.ask("textDocument/definition", **here)
    assert definition["range"]["start"] == position(source, "twice =")
    refs = client.ask("textDocument/references", **here, context={"includeDeclaration": True})
    assert [ref["range"]["start"]["line"] for ref in refs] == [1, 4]
    assert len(client.ask("textDocument/documentHighlight", **here)) == 2
    assert client.ask("textDocument/prepareRename", **here)["placeholder"] == "twice"
    client.ask("textDocument/rename", **here, newName="main", error="defined more than once")
    edits = client.ask("textDocument/rename", **here, newName="double")["changes"][path.as_uri()]
    assert changed(source, edits) == source.replace("twice", "double")
    data = client.ask("textDocument/semanticTokens/full", **here)["data"]
    assert data[:15] == [1, 0, 5, 2, 1, 0, 9, 1, 4, 1, 0, 4, 3, 1, 0]
    assert [s["name"] for s in client.ask("textDocument/documentSymbol", **here)] == ["twice", "main"]
    assert [s["name"] for s in client.ask("workspace/symbol", query="mn")] == ["main"]
    assert [(h["position"], h["label"]) for h in client.ask("textDocument/inlayHint", **here)] == [
        (dict(line=4, character=7), " : Int"), (dict(line=5, character=38), " : Int")]
    lens, = client.ask("textDocument/codeLens", **here)
    assert lens["command"]["arguments"] == ["run", str(path)]
    item, = [item for item in client.ask("textDocument/completion", **here)["items"] if item["label"] == "twice"]
    assert client.ask("completionItem/resolve", **item)["detail"] == "(n : Int) -> Int"
    client.change(path, "a = (x : Int) { x }\nb = (x : Int) { x }\n")
    edits = client.ask("textDocument/rename", textDocument=doc, position=dict(line=0, character=5),
                       newName="fresh")["changes"][path.as_uri()]
    assert len(edits) == 2 and all(edit["range"]["start"]["line"] == 0 for edit in edits)
    client.close(path)


def at_cursor(client, path, code, method):
    point = position(code, "¦")
    client.change(path, code.replace("¦", ""))
    return client.ask("textDocument/" + method, textDocument=dict(uri=path.as_uri()),
                      position=point, range=dict(start=point, end=point))


def calls(client, root):
    path = root / "help.i"
    move = ("#Point = (x = Int, y = Int)\n"
            "move = (point : #Point, right : Int, up : Int = 0) { (point, right, up) }\n")

    def offered(body):
        info = at_cursor(client, path, move + "main = () { " + body + " }\n", "completion")
        return [item["label"] for item in info["items"]]

    assert offered('print("not ¦code")') == []
    assert offered("print(show(#Point(x = 1, y = 2).¦))") == ["x", "y"]
    assert offered("p = #Point(x = 1, y = 2)\n\tprint(show(p.¦") == ["x", "y"]
    assert offered("p = (drivers = #Point(x = 1, y = 2))\n\tprint(show(p.drivers.¦))") == ["x", "y"]
    assert not offered("print(show(maps.from_array(arrays.of((1, 2))).¦))")
    assert offered("move(#Point(x = 1, y = 2), ¦)")[:2] == ["right = ", "up = "]
    assert offered("#Point(x = 1, y = 2) |> move(¦)")[:2] == ["right = ", "up = "]
    assert "first" in offered("arrays.fi¦")
    assert "Int" in offered("f = (n : ¦) { n }")
    assert "move" not in offered("f = (n : ¦) { n }")
    for expression, expected in [("move(¦)", "point : #Point"), ("move(1, ¦)", "right : Int"),
                                 ("1 |> move(¦)", "right : Int"), ("move(1, up = ¦)", "up : Int = _"),
                                 ("print(show(#Some(¦)))", "A")]:
        info = at_cursor(client, path, move + "main = () { " + expression + " }\n", "signatureHelp")
        sig = info["signatures"][info["activeSignature"]]
        start, end = sig["parameters"][sig["activeParameter"]]["label"]
        assert sig["label"][start:end] == expected, sig
    client.close(path)


def observed(client, root):
    path, note = root / "reads.i", root / "note.txt"
    client.change(path, "( (#Files) = std/system/files )\n"
                  "text = (path : String) <- (files : #Files) -> String { files.read(path) }\n"
                  'note = @text("note.txt")\nmain = () { print(note) }\n')
    missing, = client.diagnostics(path)
    assert "NotFound" in missing["message"], missing
    assert {"**/note.txt", "**/i.lock"} <= client.patterns, client.patterns
    note.write_text("ok")
    client.notify("workspace/didChangeWatchedFiles", changes=[dict(uri=note.as_uri(), type=1)])
    assert not client.diagnostics(path)
    note.unlink()
    client.notify("workspace/didChangeWatchedFiles", changes=[dict(uri=note.as_uri(), type=3)])
    assert client.diagnostics(path)
    client.close(path)



def projects(client, root):
    shop = root / "shop"
    src = shop / "src"
    src.mkdir(parents=True)
    (shop / "i.toml").write_text('name = "shop"\n')
    path = src / "main.i"
    other = src / "prices.i"
    prices = "(#Price(..), vat)\n\n#Price = (cents = Int)\n\n// The rate.\nvat = 19\n"
    other.write_text(prices)
    uri = path.as_uri()

    def complete(source, name, expected):
        items = at_cursor(client, path, source, "completion")["items"]
        matching = [i for i in items if i["label"] == name]
        assert len(matching) == 1, (source, name, [i["label"] for i in items][:20])
        item = matching[0]
        edits = [item["textEdit"]] + item.get("additionalTextEdits", [])
        result = changed(source.replace("¦", ""), edits)
        assert result == expected, (result, expected)

    imports = "(\n\tshop/prices,\n)\n\n"
    complete("// Starts here.\nmain = () { pri¦ }\n", "prices",
             imports + "// Starts here.\nmain = () { prices }\n")
    complete("(\n\tstd/concurrency/tasks,\n)\n\nmain = () { print(show(prices.¦)) }\n", "vat",
             "(\n\tshop/prices,\n\tstd/concurrency/tasks,\n)\n\nmain = () { print(show(prices.vat)) }\n")
    complete("main = () { print(show(va¦)) }\n", "vat",
             "(\n\t(vat) = shop/prices,\n)\n\nmain = () { print(show(vat)) }\n")
    complete("(\n\t(vat) = shop/prices,\n)\n\ntotal = (price : #Pri¦) { price.cents + vat }\n", "#Price",
             "(\n\t(#Price, vat) = shop/prices,\n)\n\ntotal = (price : #Price) { price.cents + vat }\n")
    complete("(\n\t(// Keep this comment.\n\t\tvat) = shop/prices,\n)\n\ntotal = (price : #Pri¦) { price.cents + vat }\n", "#Price",
             "(\n\t(// Keep this comment.\n\t\t#Price, vat) = shop/prices,\n)\n\ntotal = (price : #Price) { price.cents + vat }\n")
    complete("main = () { regex.fi¦ }\n", "find", "main = () { regex.find }\n")
    complete("main = () { reg¦ }\n", "regex", "main = () { regex }\n")

    def fixed(source, title, expected):
        items = at_cursor(client, path, source, "codeAction")
        match = [a for a in items if a["title"] == title]
        assert len(match) == 1, (title, [a["title"] for a in items])
        edits = match[0]["edit"]["changes"][uri]
        result = changed(source.replace("¦", ""), edits)
        assert result == expected, (result, expected)

    fixed("main = () { print(show(pri¦ces.vat)) }\n", "Import 'shop/prices'",
          imports + "main = () { print(show(prices.vat)) }\n")
    fixed("main = () { print(show(va¦t)) }\n", "Import 'vat' from 'shop/prices'",
          "(\n\t(vat) = shop/prices,\n)\n\nmain = () { print(show(vat)) }\n")
    fixed("(\n\tshop/pri¦ces,\n)\n\nmain = () { () }\n", "Remove the unused import", "main = () { () }\n")
    fixed('main = () { arrays.each(arrays.of(1), (n¦) { print("") }) }\n',
          "Write '_n', which says that it is not used",
          'main = () { arrays.each(arrays.of(1), (_n) { print("") }) }\n')
    main = imports + "main = () {\n\tp = prices.#Price(cents = 4)\n\tprint(show(p.cents + prices.vat))\n}\n"
    client.change(path, main)
    assert not client.diagnostics(path)
    doc = dict(uri=uri)
    at = position(main, "vat")
    definition = client.ask("textDocument/definition", textDocument=doc, position=at)
    assert definition["uri"] == other.as_uri() and definition["range"]["start"] == position(prices, "vat =")
    hover = client.ask("textDocument/hover", textDocument=doc, position=at)
    assert "The rate." in hover["contents"]["value"]
    for before, after in [("vat", "rate"), ("cents", "amount"), ("#Price", "#Money")]:
        edits = client.ask("textDocument/rename", textDocument=doc, position=position(main, before),
                           newName=after)["changes"]
        assert changed(prices, edits[other.as_uri()]) == prices.replace(before, after), edits
        assert changed(main, edits[uri]) == main.replace(before, after), edits
    edits = client.ask("textDocument/rename", textDocument=doc, position=position(main, "prices."),
                       newName="costs")["changes"]
    assert changed(main, edits[uri]) == main.replace("prices.", "costs.").replace("shop/", "costs = shop/")
    moved = client.ask("workspace/willRenameFiles", files=[
        dict(oldUri=other.as_uri(), newUri=(src / "costs.i").as_uri())])
    assert changed(main, moved["changes"][uri]) == main.replace("prices", "costs")
    client.close(path)


def bindings(client, root):
    path = root / "bindings.i"
    doc = dict(uri=path.as_uri())

    def rename(source, name, **options):
        at = position(source, "¦")
        client.change(path, source.replace("¦", ""))
        result = client.ask("textDocument/rename", textDocument=doc, position=at, newName=name, **options)
        if result:
            return changed(source.replace("¦", ""), result["changes"][path.as_uri()])

    s = "first = [A](x : A) -> A { x }\nsecond = [A](x : A) -> A { x }\n"
    assert rename(s.replace("[A]", "[¦A]", 1), "Value") == s.replace("A", "Value", 3)
    rename("main = () { print(show(arrays.ma¦p(arrays.of(1), (n) { n }))) }\n", "each", error="toolchain")
    rename("main = () { x¦ = 1; print(show(x)) }\n", "Value", error="valid replacement")
    rename("f = (b : Int) -> Int { ((a¦ : Int) { a + b })(1) }\nmain = () { print(show(f(1))) }\n",
           "b", error="defined")
    source = '#Timer = (ticks = Int)\nwait : (#Timer) -> #Timer = @extern("i_wait", pure = #True())\n'
    assert rename(source.replace("#Timer", "#Tim¦er", 1), "#Clock") == source.replace("#Timer", "#Clock")
    assert rename(source.replace("wait :", "wa¦it :"), "delay") == source.replace("wait :", "delay :")
    offer = at_cursor(client, path, 'count : () -> Int = @ext¦\n', "completion")
    assert "extern" in [item["label"] for item in offer["items"]]
    hover = at_cursor(client, path, 'count : () -> Int = @ext¦ern("process_count")\n', "hover")
    assert "process_count" in hover["contents"]["value"] and "#Foreign" in hover["contents"]["value"]
    source = ('code = (text : String) <- (c : #Compiler) -> #Syntax { c.parse(text, 1, 1) }\n'
              '@code("limit = 7")\nmain = () { print(show(limit)) }\n')
    assert rename(source.replace("limit = ", "lim¦it = "), "size") == source.replace("limit", "size")
    source = ('bad = (_ : String, _ : String) <- (c : #Compiler) -> #Syntax { c.at(syntax.error("Here"), 3, 4) }\n'
              '@bad("first",\n\t"next\\n\\u{1f600}\\tlast")\n')
    client.change(path, source)
    issue, = client.diagnostics(path)
    assert issue["code"] == "I0701" and issue["range"]["start"] == position(source, "last"), issue
    client.close(path)


def dependencies(client, root):
    def package(name, manifest, module, source):
        project = root / name
        (project / "src").mkdir(parents=True)
        (project / "i.toml").write_text(f'name = "{name}"\n{manifest}')
        file = project / "src" / (module + ".i")
        file.write_text(source)
        return file

    source = "(\n\tbig,\n)\n\nbig = 10\n"
    sizes = package("parts", "", "sizes", source)
    main = package("app", '[dependencies]\nparts = { path = "../parts" }\n',
                   "main", "(parts/sizes)\n\nmain = () { print(show(sizes.big)) }\n")
    client.change(sizes, source)
    assert not client.diagnostics(sizes)
    here = dict(textDocument=dict(uri=sizes.as_uri()), position=position(source, "big ="))
    refs = client.ask("textDocument/references", **here, context=dict(includeDeclaration=False))
    assert {(r["uri"], r["range"]["start"]["line"]) for r in refs} == {(sizes.as_uri(), 1), (main.as_uri(), 2)}, refs
    edits = client.ask("textDocument/rename", **here, newName="large")["changes"]
    assert changed(main.read_text(), edits[main.as_uri()]) == main.read_text().replace("big", "large")
    client.close(sizes)


def detached(client, root):
    # With a broken manifest, an open file belongs to no module. Queries still have to answer.
    project = root / "detached"
    (project / "src").mkdir(parents=True)
    (project / "i.toml").write_text("name = \n")
    source = "helper = () { 1 }\nother = () { hel }\n"
    path = project / "src" / "main.i"
    client.change(path, source)
    here = dict(textDocument=dict(uri=path.as_uri()), position=position(source, "hel }"))
    client.ask("textDocument/completion", **here)
    client.ask("textDocument/hover", **here)
    client.ask("textDocument/documentSymbol", textDocument=here["textDocument"])
    client.close(path)


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        root = Path(directory)
        client = Editor(root)
        try:
            messages(client, root)
            basic(client, root)
            snapshots(client, root)
            navigation(client, root)
            calls(client, root)
            projects(client, root)
            bindings(client, root)
            dependencies(client, root)
            detached(client, root)
            observed(client, root)
            cancellation(client, root)
        finally:
            client.stop()
    print("Language server passed")
