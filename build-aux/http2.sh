#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# nghttp2's protocol library is C. Only extract that library and its license.
set -eu
sh build-aux/source.sh NGHTTP2 "$1" bin/nghttp2 "nghttp2-1.70.0/lib" "nghttp2-1.70.0/COPYING"
cd bin/nghttp2
"$CC" -std=gnu11 -O2 -Ilib/includes -DHAVE_ARPA_INET_H -DHAVE_NETINET_IN_H -DHAVE_TIME_H \
    -DHAVE_SYS_TIME_H -DHAVE_CLOCK_GETTIME -c lib/*.c
rm -f libnghttp2.a
"$AR" rcs libnghttp2.a ./*.o
mv -f libnghttp2.a ..
