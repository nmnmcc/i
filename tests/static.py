# SPDX-License-Identifier: GPL-3.0-or-later
"""Check placement, closure conversion and service slots in native output."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()

program = """
((bound) = std/core)

#Scale = (factor = Int)
#Pair = (second = Int, first = Int)
#Small = (value = Int)
#Large = (tag = String, value = Int)

point = () { (#Pair(second = 2, first = 1), 9223372036854775807, #Some(#False()), -0.0) }
same_point = () { (#Pair(first = 1, second = 2), 9223372036854775807, #Some(#False()), -0.0) }
variable = (x : #Small | #Large) { x.value }
fixed = (x : #Pair) { x.first * 10 + x.second }
replaced = (x : (items = Array[Int], n = Int), i : Int) { n = x.n + 1; (items = arrays.set(x.items, i, n), n = n) }
scale = (x : Int) <- (s : #Scale) { x * s.factor }
known = (x : #Some[Array[Int]] | #None) { x |> (some : #Some[Array[Int]]) { arrays.length(some.0) } & (_) { 0 } }
unsure = (x : Any) { x |> (some : #Some[Array[Int]]) { arrays.length(some.0) } & (_) { 0 } }
found = (items : Array[Array[String]], x : String, i : Int) {
	@if(i == arrays.length(items), -1, { row = arrays.at(items, i); @if(arrays.at(row, 0) == x, i, found(items, x, i + 1)) })
}
apart = (x : (Int, (Int, Int))) { x |> ((a, (b, c))) { a + b * c } }
report = (n : Int) { print(show(n)); n }
digits = (a : Int, b : Int, c : Int, d : Int = 4) { 1000 * a + 100 * b + 10 * c + d }
replace = (pair : #Pair, n : Int) { #Pair(..pair, first = n) }
packed = (items : (Int, Int)) { digits(..items, ..items) }
triple = (a : Int, b : Int, c : Int) { digits(a, b, c) }
named = (items : (c = Int, b = Int)) { triple(..items, a = 1) }
more = (..items : Int) { arrays.of(..items) }
counters = (values : Array[Int]) { more(..values) }
empty = (x : ()) { digits(1, ..x, 2, 3) }
#Branch = (left = Tree, right = Tree)
Tree = #Branch | #None
depth = (tree : Tree) -> Int {
    tree |> (#None()) { 0 } & (branch : #Branch) { 1 + depth(branch.left) }
}
four_arguments = (n : Int, a : Int, b : Int, c : Int) -> Int {
    @if(n == 0, a + b + c, four_arguments(n - 1, a + 1, b, c))
}
overridden = (n : Int) -> Int {
    @if(n == 0, scale(2), overridden(n - 1) <- (#Scale(factor = n)))
}
floats = (x : Float, y : Float) { (x * y, x % y, x <= y, -x, x / y) }
looks = (items : Array[Int], text : String) { arrays.length(items) == 2 && { arrays.at(items, 0) == 5 && text == "a" } }
saved = () <- (_ : #Scale) { bound(scale) }

main = () {
    print(show(point()))
    print(show(point() == same_point()))
    print(show(packed((1, 2))))
    print(show(named((b = 2, c = 3))))
    print(show(empty(())))
    print(show(replace(#Pair(first = 1, second = 2), 3)))
    print(show((first = report(4), ..#Pair(first = report(5), second = report(6)), second = report(7))))
    print(show(counters(arrays.of(5, 6))))
    print(show(depth(#Branch(left = #None(), right = #None()))))
    print(show(digits(c = report(3), report(1), b = report(2))))
    print(show(fixed(#Pair(second = 1, first = 2))))
    print(show(replaced((items = arrays.of(1, 2), n = 4), 1).items))
    print(show((known(#Some(arrays.of(1, 2))), unsure(#Some(arrays.of(1))), unsure(#Some(arrays.of("a"))), apart((1, (2, 3))), found(arrays.of(arrays.of("a"), arrays.of("b")), "b", 0))))
    print(show((variable(#Small(value = 4)), variable(#Large(tag = "", value = 5)))))
    print(show(four_arguments(1000000, 0, 1, 2)))
    print(show(floats(5.0, 2.0)))
    nan = 0.0 / 0.0
    print(show((nan == nan, nan > 0.0, -0.0 == 0.0)))
    print(show((-9223372036854775808 % -1, 4611686018427387904 + 1)))
    print(show(looks(arrays.of(5, 6), "a")))
    f = saved() <- (#Scale(factor = 3))
    print(show((f(4), scale(4) <- (#Scale(factor = 5)), scale(4))) <- (#Scale(factor = 7)))
    print(show(overridden(100000) <- (#Scale(factor = 10))))
    data = encoding.to_gzip("hello")
    print(show(encoding.from_gzip(data) == #Some(encoding.to_utf8("hello"))))
    sqlite.memory(() { sql.or_panic(() { _ = sql.execute("create table sample (n integer)"); () }) })
}
"""


def invoke(*args):
    result = subprocess.run(args, cwd=root, env={**os.environ, "I_LEAKS": "1"},
                            timeout=120, text=True, capture_output=True)
    assert result.returncode == 0, (args, result.stdout, result.stderr)
    return result.stdout, result.stderr


def function(name):
    match = re.search(r"static I (fn\d+_" + name + r")\(I self,.*?\n(.*?)\n\}\n(?=static |int main)", code, re.S)
    assert match, name
    return match.groups()


with TemporaryDirectory() as temporary:
    root = Path(temporary)
    source = root / "static.i"
    source.write_text(program)
    code, _ = invoke(compiler, "emit", source)
    name, body = function("four_arguments")
    assert "I_TAIL " + name + "(" in body and "i_set(" not in body
    assert name + "_code" not in code and name + "_any" not in code
    assert "_point(" not in code
    assert "static const Integer" in code and "static const Set" in code
    fields = re.findall(r"&set\d+\b", function("main")[1])
    assert fields[:3] == [fields[0]] * 3
    assert "I_FIELD(a0,0)" in function("fixed")[1]
    replaced = function("replaced")[1]
    assert "i_is_unique(v[0])" in replaced and "i_p_array_set(i_move(&v[" in replaced
    assert "!test" not in function("known")[1] and "!test" in function("unsure")[1]
    assert "i_take(" not in function("apart")[1]
    assert "i_keep(" not in function("found")[1] and "i_move(" not in function("found")[1]
    assert "i_get(" in function("variable")[1]
    assert "i_required(" in function("scale")[1]
    assert re.search(r"=x\d+\*x\d+;", function("floats")[1])
    assert "i_p_multiply" not in function("floats")[1]
    assert "i_keep(" not in function("looks")[1] and "i_n_array_at(a0," in function("looks")[1]
    assert "i_take(" not in function("digits")[1]

    assert "i_shape(" not in code and "i_shapes[]=" in code
    assert not re.search(r"plan\d+\.shape=", code)
    slots, *indices = map(int, re.findall(r"globals\[(\d+)\]", code))
    assert set(indices) == set(range(slots))
    for fn in ("replace", "packed", "named", "more", "empty"):
        assert "i_start(" not in function(fn)[1], fn
    for fn in ("packed", "named", "empty"):
        assert "i_set(" not in function(fn)[1], fn
    assert "i_start(" in function("counters")[1]
    expected = """(#Pair(first = 1, second = 2), 9223372036854775807, #Some(#False()), -0.0)
#True()
1212
1234
1234
#Pair(first = 3, second = 2)
4
5
6
7
(first = 5, second = 7)
arrays.of(5, 6)
1
3
1
2
1234
21
arrays.of(1, 5)
(2, 1, 0, 7, 1)
(4, 5)
1000003
(10.0, 1.0, #False(), -5.0, 2.5)
(#False(), #False(), #True())
(0, 4611686018427387905)
#True()
(12, 20, 28)
2
#True()
"""
    for command in ("build", "publish"):
        invoke(compiler, command, source, "-o", root)
        binary = root / "static"
        out, err = invoke(binary)
        assert out == expected and err == "leaks: 0\n", (out, err)
        if sys.platform == "darwin":
            libs, _ = invoke("otool", "-L", binary)
            if command == "publish":
                symbols, _ = invoke("nm", "-pa", binary)
                assert " OSO " not in symbols, "Published program refers to debug objects."
        elif shutil.which("readelf"):
            libs, _ = invoke("readelf", "-d", binary)
            if command == "publish":
                sections, _ = invoke("readelf", "-S", binary)
                assert ".symtab" not in sections, sections
            if os.getenv("I_STATIC_LIBC") == "yes":
                assert "NEEDED" not in libs, libs
        else:
            continue
        for name in ("sqlite3", "z", "ssl", "crypto", "nghttp2", "mpdec", "pcre2-16"):
            assert f"lib{name}." not in libs, libs
    if sys.platform == "linux" and shutil.which("readelf") and os.getenv("I_STATIC_LIBC") == "yes":
        for name in ("i", "ilsp", "pm"):
            executable = compiler.resolve().with_name(name)
            libs, _ = invoke("readelf", "-d", executable)
            needed = re.findall(r"\(NEEDED\).*?\[([^]]+)\]", libs)
            # Only the package manager needs system name services on glibc.
            allowed = {"libc.so.6", "libm.so.6"} if name == "pm" and os.getenv("I_MUSL") != "yes" else set()
            assert set(needed) <= allowed, (name, needed)

    # The module table needs no startup code. The table in local captures x.
    tables = root / "tables.i"
    tables.write_text("""
#Item = (Int)
base = 10
callbacks = (wrapped = #Item, direct = increment, nested = ((x : Int) { increment(x) + base }, 7))
increment = (n : Int) { n + 1 }
alias = increment
item = #Item(4)
apply = (x : Int) {
    (callbacks.wrapped(x), callbacks.direct(x), callbacks.nested.0(x), alias(x), item)
}
local = (x : Int) {
    table = (add = (n : Int) { x + n })
    table.add(3)
}
offset = () {
    steps = (sizes = (2, 5), value = 21)
    (n : Int) { n + steps.sizes.1 + steps.value }
}
main = () { print(show(apply(1))); print(show(local(8))); print(show(offset()(7))) }
""")
    code, _ = invoke(compiler, "emit", tables)
    assert "globals[" not in function("apply")[1]
    assert "i_function(" in function("local")[1]
    assert "i_function(" not in function("offset")[1]
    assert "v[" not in function("offset")[1]
    assert "I_FIELD(I_FIELD(" in code
    assert re.search(r"static const Set set\d+=.*_increment_value.*&set\d+.*_generated_value", code)
    results = ("(#Item(1), 2, 12, 2, #Item(4))\n11\n33\n", "leaks: 0\n")
    assert invoke(compiler, "run", tables) == results
    assert invoke(compiler, "run", tables, "--release") == results

    # Shape initializers can point to a later function that uses those
    # shapes. A nested provider must leave the caller's table unchanged.
    metadata = root / "metadata.i"
    metadata.write_text("""
#Count = (value = Int)
#Empty = ()
first = {#Count}(value = 11)
to_source = (c : #Count) -> String { "count " <> show(c.value) } & (#Empty()) { "empty" }
read = () <- (c : #Count) { c }
nested = () <- (_ : #Count) {
    a = {{read}}()
    b = {print("before"); read}() <- (#Count(value = 17))
    (a, b, read(), #Empty())
}
main = () {
    result = nested() <- (first)
    print(show(result))
}
""")
    code, _ = invoke(compiler, "emit", metadata)
    assert "static Shape " not in code and "->source=" not in code
    for tag in ("Count", "Empty"):
        assert re.search(r'static const Shape shape\d+=.*\.name="#' + tag + r'".*\.source=.*_to_source_value', code)
    assert "static const Services initial=" in code
    start = code.split("static I start(void){", 1)[1]
    assert "i_writable(" not in start and "i_apply1(" not in start
    assert re.search(r"result=fn\d+_run\(i_unit,.*_main_value", start)
    assert function("nested")[1].count(function("read")[0] + "(") >= 2
    results = ("before\n(count 11, count 17, count 11, empty)\n", "leaks: 0\n")
    assert invoke(compiler, "run", metadata) == results
    assert invoke(compiler, "run", metadata, "--release") == results

    # The read of #Count is in a callback of #Read. Its provider precedes
    # the callback. Two unused providers have observable effects.
    providers = root / "providers.i"
    providers.write_text("""#Read = (read = () <- (#Count) -> Int)
#Count = (value = Int)
#Unused = (report = () <- (#Console) -> ())
#Steps = (run = () -> Int)
#Start = ()
#End = ()

read = () <- (r : #Read) { r.read() }
reader = () { #Read(read = () <- (c : #Count) { c.value }) }
counter = () { #Count(value = 42) }
discarded = () { #Unused(report = () { print("should not be present") }) }
step_result = (n : Int) { n + 1 }
start = () { print("first"); #Start() }
finish = () { print("last"); #End() }

main = () {
    run = () { step_result(1) }
    print(show(read())) <- (start(), counter(), discarded(), reader(), #Steps(run = run), finish())
}

""")
    generated, _ = invoke(compiler, "emit", providers)
    for unused in ("_discarded(", "_step_result(", "i_p_launch(", "i_p_file_open("):
        assert unused not in generated, unused
    out, err = invoke(compiler, "run", providers)
    assert out == "first\nlast\n42\n" and err == "leaks: 0\n", (out, err)
    providers.write_text("""#Unused = ()
fail = () -> #Unused { panic("provider failed") }
main = () { print("should not run") <- (fail()) }
""")
    failure = subprocess.run([compiler, "run", providers], cwd=root, env={**os.environ, "I_LEAKS": "1"},
                             capture_output=True, text=True, timeout=90)
    assert not failure.stdout and failure.returncode == 134, failure
    assert failure.stderr.startswith("Unhandled error: provider failed\n"), failure
    assert failure.stderr.endswith("leaks: 0\n"), failure

    # Tail calls through a callback used to overwrite a saved register on
    # x86-64 when the two source locations crossed the ABI as a struct.
    callback = root / "sites.i"
    callback.write_text("""last = (n : Int) -> Int { panic(show(n)) }
through = (n : Int) -> Int { last(n + 1) }
main = () {
    print(show(arrays.map(arrays.of(7), (n : Int) { through(n) })))
}
""")
    invoke(compiler, "publish", callback, "-o", root)
    failure = subprocess.run([root / "sites"], cwd=root, env={**os.environ, "I_LEAKS": "1"},
                             capture_output=True, text=True, timeout=30)
    assert failure.returncode == 134 and failure.stderr.startswith("Unhandled error: 8\n"), failure
    assert re.findall(r"sites.i\((\d+),", failure.stderr) == ["1", "2", "4", "4", "3"], failure.stderr
    assert failure.stderr.endswith("leaks: 0\n"), failure.stderr
print("Static calls, record layouts, numeric operations, service slots and linked libraries passed")
