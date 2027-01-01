# SPDX-License-Identifier: GPL-3.0-or-later
"""Round-trip data through source, the compiler and a native executable [5.8]."""

import math
import os
from pathlib import Path
from random import Random
import struct
import subprocess
from tempfile import TemporaryDirectory

compiler = Path(os.getenv("I_COMPILER", "bin/i")).absolute()
random = Random(1)


def number():
    n, = struct.unpack("d", struct.pack("Q", random.getrandbits(64)))
    if not math.isfinite(n):
        return "math.nan" if math.isnan(n) else ("-" if n < 0 else "") + "math.infinity"
    base, e, power = repr(n).partition("e")
    return (base if "." in base else base + ".0") + e + power.lstrip("+")


def data(depth):
    def items():
        return [data(depth - 1) for _ in range(random.randrange(4))]

    choice = random.randrange(10 if depth else 7)
    if choice == 0:
        return str(random.randrange(-(2**63), 2**63))
    if choice == 1:
        return random.choice(["-9223372036854775808", "9223372036854775807", "0", "-1", "#True()"])
    if choice == 2:
        return random.choice(["math.infinity", "-math.infinity", "math.nan", "-0.0", "5.0e-324", "1.0e16"])
    if choice == 3:
        return number()
    if choice == 4:
        return '"' + "".join(r"\u{%x}" % random.randrange(65536) for _ in range(random.randrange(5))) + '"'
    if choice == 5:
        alphabet = ["a", r"\"", r"\\", r"\n", r"\r", r"\t", r"\u{0}", "\u2028", "🌿", r"\u{df00}", "~"]
        return '"' + "".join(random.choice(alphabet) for _ in range(random.randrange(10))) + '"'
    if choice == 6:
        numbers = [str(random.randrange(256)) for _ in range(random.randrange(5))]
        return "bytes.from_array(arrays.of(" + ", ".join(numbers) + "))"
    if choice == 7:
        return "arrays.of(" + ", ".join(items()) + ")"
    if choice == 8:
        return "#Some(" + data(depth - 1) + ")"
    fields = items()
    for name in ("a", "b", "to_text"):
        if random.randrange(3) == 0:
            fields.append(name + " = " + data(depth - 1))
    return "(" + ", ".join(fields) + ")"


def run(*args):
    result = subprocess.run([compiler, *args], cwd=root, env={**os.environ, "I_LEAKS": "1"},
                            capture_output=True, text=True, timeout=180)
    assert result.returncode == 0 and result.stderr == "leaks: 0\n", (args, result.stderr[:2000])
    return result.stdout


def shown(values, *flags):
    # Keep all the calls in one function, including a string that spans a long source line.
    body = "".join(f"    print(show({value}))\n" for value in values)
    file.write_text("main = () {\n" + body + "}\n")
    output = run("run", *flags, file).removesuffix("\n").split("\n")
    assert len(output) == len(values)
    return output


with TemporaryDirectory() as temporary:
    root = Path(temporary)
    file = root / "values.i"
    file.write_text("""number = (s : String) -> #Syntax { #Syntax("Float", s, arrays.of()) }
main = () {
    print(show((@number("5.0e-324"), @number("-0.0"), @number("42.0"), @number("1.0e-500"))))
    print(show((5.0e-324, -0.0, 42.0, 1.0e-500)))
}
""")
    assert run("run", file) == "(5.0e-324, -0.0, 42.0, 0.0)\n" * 2
    samples = []
    for i in range(400):
        value = data(3)
        if i % 4 == 0:
            value = f"maps.from_array(arrays.of(({i}, {value})))"
        elif i % 4 == 1:
            value = f"(sets.from_array(arrays.of({value})), {i})"
        samples.append(value)
    samples.append('"' + "a" * 70000 + '"')
    values = shown(samples)
    assert values[-1] == samples[-1]
    repeated = shown(values, "--release")
    for i, (actual, expected) in enumerate(zip(repeated, values)):
        assert actual == expected, (samples[i], expected, actual)
    print("Source round trips, long lines and binary64 boundaries passed")
