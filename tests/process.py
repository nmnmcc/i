# SPDX-License-Identifier: GPL-3.0-or-later
"""Programs that need their own process, standard streams or working directory."""

from contextlib import contextmanager
import os
from pathlib import Path
import select
import signal
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()
programs = Path("tests/process").absolute()
env = dict(os.environ, I_LEAKS="1")


@contextmanager
def run(name, **variables):
    local = root / (name + ".i")
    source = local if local.is_file() else programs / (name + ".i")
    with subprocess.Popen([compiler, "run", source], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, env=env | variables, cwd=root, start_new_session=True) as child:
        try:
            yield child
        finally:
            if child.poll() is None:
                os.killpg(child.pid, signal.SIGKILL)


def finish(child, data=b"", status=0):
    output, errors = child.communicate(data, timeout=90)
    assert child.returncode == status, (child.args, child.returncode, output[:500], errors)
    assert errors.endswith(b"leaks: 0\n"), (child.args, errors)
    return output.decode(), errors.decode().removesuffix("leaks: 0\n")


def check(name, expected, message="", data=b"", status=0, **variables):
    with run(name, **variables) as child:
        actual = finish(child, data, status)
        assert actual == (expected, message), (name, actual)
    print("passed", name, flush=True)


def console():
    # Both readers time out after reading part of a line. The next read
    # gets all of it, even a character split between the two writes.
    with run("reads") as child:
        child.stdin.write(b"first \xf0\x9f")
        child.stdin.flush()
        assert select.select([child.stderr], [], [], 30)[0]
        assert child.stderr.readline() == b"asking\n"
        expected = '#None()\n#None()\n#Some("first 😁")\n#Some("")\n"third\\nfourth"\n#None()\n""\n'
        actual = finish(child, b"\x98\x81\r\n\nthird\nfourth")
        assert actual == (expected, ""), actual
    check("lines", '200000\n#Some("next")\n', data=b"a" * 200000 + b"\nnext\n")
    check("writes", ("x" * 2000 + "\n") * 300)


def blocked():
    for name, call in [
        ("stuck", "stuck()"),
        ("both", "_ = tasks.both(stuck, () { () }); ()"),
        ("real", "wait_for_value()"),
        ("real_both", "_ = tasks.both(wait_for_value, () { () }); ()"),
    ]:
        if name != "stuck":
            source = (programs / "stuck.i").read_text().replace("stuck()", call, 1)
            (root / (name + ".i")).write_text(source)
        with run(name) as child:
            out, err = finish(child, status=134)
            assert out == "cleaning up\n" and err.count("Every task waits for another one") == 1, (out, err)


def trace():
    def places(name, source, expected, absent=()):
        if source:
            (root / (name + ".i")).write_text(source)
        with run(name) as child:
            out, err = finish(child, status=134)
            for place in expected:
                assert f"{name}.i({place}" in err, (name, out, err)
            for line in absent:
                assert f"{name}.i({line}," not in err, (name, out, err)
        return err

    places("panic", None, ["3,", "6,"])
    error = places("loop", """divide = (a : Int, b : Int) -> Int {
    q = a / b
    q
}
count = (n : Int, total : Int) -> Int {
    v = divide(100, n)
    count(n - 1, total + v)
}
main = () { print(show(count(100000, 0))) }
""", ["2,11)", "6,15)", "9,"])
    assert "zero" in error
    for call in ["divide(\n\t\tdouble(1),\n\t\tdouble(0),\n\t)",
                 "arrays.at(arrays.of(divide), 0)(\n\t\tdouble(1),\n\t\tdouble(0),\n\t)",
                 "double(1) / {\n\t\tdouble(\n\t\t\t0,\n\t\t)\n\t}"]:
        places("multi", """divide = (a : Int, b : Int) -> Int { a / b }

double = (n : Int) -> Int { n * 2 }

main = () {
    result = CALL
    print(show(result))
}
""".replace("CALL", call), ["6,"], (7, 8, 9))
    places("argument", 'main = () {\n\tprint(@if(\n\t\t1 > 2,\n\t\t"a",\n\t\tshow(arrays.at(arrays.of(1), 4)),\n\t))\n}\n',
           ["5,17)"])
    places("tail", 'a = 1\n\nb = a + 1\n\nmain = () {\n\tprint(show(b))\n\tpanic("stop")\n}\n',
           ["5,", "7,"], (3,))
    assert places("twice", 'main = () { ensure(() { panic("same") }, () { panic("same") }) }\n',
                  ["1,"]).count("Unhandled error: same") == 2
    wide = "a" * 70000
    (root / "wide.i").write_text(f'main = () {{ print("{wide}" <> show(1 + 2)) }}\n')
    check("wide", wide + "3\n")


def servers():
    with run("server") as child:
        output, errors = finish(child)
        assert output == "released\n500\n500\n#False()\n#None()\nfine\n", output
        for path in ["panic", "header", "half", "socket"]:
            assert f"server: GET /{path} failed." in errors, errors
        assert "Unhandled error: boom" in errors
    check("limits", "at once: 2\nplain: 200\nsecond feed: 200\nsocket: 101\nsecond connection: refused\n")
    with run("stop") as child:
        output, errors = finish(child)
        assert not errors and sorted(output.splitlines()) == ["#False()", "#None()", "released", "stopped"], (output, errors)
    check("leave", "")


with TemporaryDirectory() as folder:
    root = Path(folder)
    (root / "chunks").mkdir()
    console()
    trace()
    blocked()
    check("chunks", '(200000, #True())\n#Error("no more")\n(#True(), arrays.of("copy.bin"))\n"not found"\n"not found"\n')
    check("unawaited", '#Error("somebody waits")\n', 'A task failed, and nothing was waiting for it: "nobody waits"\n')
    check("interrupt", "cleaned up\n", status=130)
    check("fifo", "arrays.of(1, 2, 3, 4, 0)\n")
    check("database", "#Some(100)\n#None()\n#Some(100)\n#Ok(())\nrefused\n")
    order = ", ".join(map(str, range(20)))
    check("writers", f"#Some(#Some(0))\narrays.of({order})\n#Ok(())\n")
    for count in "1", "2", "4", "16":
        check("processors", "(440842, 2000)\n64000\n3996000\n4498500\n#True()\n#True()\n", I_PROCESSORS=count)
    check("many", "4999950000\n")
    servers()
