#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# The program links only the C objects it uses. No shared OpenSSL installation
# or loadable providers are needed on the machine running it.
set -eu
sh build-aux/source.sh OPENSSL "$1" bin/openssl
cd bin/openssl
perl Configure --openssldir=/etc/ssl no-shared no-tests no-apps no-docs no-module no-dso no-engine \
    no-legacy no-comp no-zlib no-sock
"$2" -s build_libs
for archive in libssl.a libcrypto.a; do
    cp "$archive" "../$archive.tmp"
    mv -f "../$archive.tmp" "../$archive"
done
