#!/usr/bin/env bash
# The parts of scripts/checks come from one list, PARTS: the help, the
# "unknown part" message, the parts that run with no argument and the
# options of a part are all read from it.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

help="$(scripts/checks --help)"
names="$(sed -n '3,$p' <<<"$help" | awk '/^[a-z]/ { print $1 }')"
[[ -n "$names" ]] || { echo "checks-parts-test: --help lists no part" >&2; exit 1; }

set +e
unknown="$(scripts/checks no-such-part 2>&1)"
status=$?
set -e
[[ $status -eq 2 ]] || { echo "checks-parts-test: an unknown part exits $status, not 2" >&2; exit 1; }
for name in $names; do
  [[ "$unknown" == *"$name"* ]] || { echo "checks-parts-test: the unknown-part message does not name '$name'" >&2; exit 1; }
done

defaults="$(sed -n '2p' <<<"$help")"
[[ "$defaults" == "With no part: rust script-tests i js editors." ]] || { echo "checks-parts-test: $defaults" >&2; exit 1; }

set +e
option="$(scripts/checks rust --only x 2>&1)"
status=$?
set -e
[[ $status -eq 2 && "$option" == *"has no option '--only'"* ]] || { echo "checks-parts-test: rust took --only: $option" >&2; exit 1; }

# --only takes a name of SCRIPT_TESTS. The first test is found (once the
# lookup stopped at the first match, cut its pipe, and read the name as
# unknown), and a name that is no test is the one the error names. Nothing
# runs: the names are checked before any test.
first="$(sed -n "/^SCRIPT_TESTS=(/{n;p;q}" scripts/checks | sed -E "s/^ *'([^ ]*) .*/\1/")"
first="$(basename -- "$first")"
for _ in 1 2 3 4 5; do
  set +e
  only="$(scripts/checks script-tests --only "$first" --only no-such-test 2>&1)"
  status=$?
  set -e
  [[ $status -eq 2 && "$only" == "script-tests: --only no-such-test names no test of SCRIPT_TESTS" ]] \
    || { echo "checks-parts-test: --only $first --only no-such-test gave ($status): $only" >&2; exit 1; }
done

echo "checks-parts-test: $(wc -w <<<"$names") parts, one list"
