#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# The compiler's own companions do not call the system resolver.
set -eu
if [ -n "$STATIC_LIBDIR" ]; then
    set -- "-L$STATIC_LIBDIR" "$@"
fi
exec "$BOOTSTRAP_CC" -static "$@"
