#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Run the generated programs in a fresh directory. An unexpected leak changes the exit status.
set -eu
i="${I_COMPILER:-$PWD/bin/i}"
work=$(mktemp -d "${TMPDIR:-/tmp}/i-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
export I_LEAKS=1

run() {
    echo "run $1${3:+ $3}"
    "$i" run "$1" ${3:+"$3"} >"$work/actual" 2>"$work/log" || {
        result=$?
        echo "i run $1${3:+ $3} exited with status $result." >&2
        cat "$work/log" >&2
        return "$result"
    }
    diff -u "$work/clean" "$work/log"
    if [ "${I_ACCEPT:-}" = 1 ] && [ "$#" = 2 ]; then
        cp "$work/actual" "$2"
    else
        diff -u "$2" "$work/actual"
    fi
}

echo 'leaks: 0' >"$work/clean"
"$i" check compiler
"$i" test compiler --fresh
"$i" test tools/pm --fresh
"$i" test tools/ilsp --fresh
"$i" test pkgs/std --fresh
I_PROCESSORS=1 "$i" test pkgs/std --fresh
"$i" test pkgs/jose --fresh
"$i" test pkgs/otel --fresh
for package in postgresql mysql; do
    "$i" test "pkgs/$package" --fresh --timeout 60
done
for project in examples/*/i.toml; do
    directory=${project%/*}
    if [ -n "$(find "$directory/src" -name '*_test.i' -print -quit)" ]; then
        "$i" test "$directory" --fresh
    fi
done

cat >"$work/example_test.i" <<'END'
// SPDX-License-Identifier: GPL-3.0-or-later
(fails, stops, skipped, later)
fails = () { print("captured"); testing.equal(2, 3) }
stops = () { panic("boom") }
skipped = () { testing.skip("not today") }
later = () { testing.equal(testing.panics(() { panic("caught") }), "caught") }
END
status=0
"$i" test "$work/example_test.i" --verbose >"$work/actual" 2>"$work/log" || status=$?
test "$status" = 1
grep -F "failed test/stops (" "$work/actual"
grep -Fx "        captured" "$work/actual"
grep -F "skipped test/skipped (" "$work/actual"
grep -F "1 passed, 2 failed, 1 skipped (" "$work/actual"
diff -u "$work/clean" "$work/log"
for source in tests/run/*.i; do
    run "$source" "${source%.i}.out"
    run "$source" "${source%.i}.out" --release
done
for project in examples/*/i.toml; do
    run "${project%/*}" "${project%/*}/expected.out"
done

echo "publish a standalone program"
cat >"$work/arguments.i" <<'END'
// SPDX-License-Identifier: GPL-3.0-or-later
main = () <- (process : #Process) -> Int {
	print(show(process.arguments()))
	print(show(process.variable("I_TEST_VARIABLE")))
	7
}
END
"$i" publish "$work/arguments.i" -o "$work/a directory"
status=0
env -i I_TEST_VARIABLE=你好 I_LEAKS=1 "$work/a directory/arguments" 'two words' '😀' >"$work/actual" 2>"$work/log" || status=$?
test "$status" = 7
printf '%s\n' 'arrays.of("two words", "😀")' '#Some("你好")' >"$work/expected"
diff -u "$work/expected" "$work/actual"
diff -u "$work/clean" "$work/log"

reject() {
    printf '%s\n' "$1" >"$work/bad.i"
    if "$i" check "$work/bad.i" 2>"$work/log"; then
        echo "Expected a diagnostic for $1" >&2
        exit 1
    fi
    grep -F "$2" "$work/log" || { cat "$work/log" >&2; exit 1; }
}
reject 'main = () { missing }' I0310
reject 'main = (x : Int) { x }' I0501
reject 'main = () { "text" }' I0501
reject 'x = x' I0311
reject 'main = () { print(1) }' I04
