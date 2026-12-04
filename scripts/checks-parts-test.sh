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

echo "checks-parts-test: $(wc -w <<<"$names") parts, one list"
