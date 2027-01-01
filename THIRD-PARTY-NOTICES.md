# Third-party notices

The native toolchain uses the following libraries. The [source list](build-aux/sources) records each archive
and its SHA-256 digest. The license files in the table are installed in `lib/i` beside this notice.

| Source | Use | License | File |
|---|---|---|---|
| cJSON 1.7.19 | Language server messages | MIT | `CJSON-LICENSE` |
| mpdecimal 4.0.1 | Decimal arithmetic | BSD-2-Clause | `MPDECIMAL-COPYRIGHT.txt` |
| nghttp2 1.70.0 | HTTP/2 protocol library | MIT | `NGHTTP2-COPYING` |
| OpenSSL 3.6.4 | TLS and cryptographic operations | Apache-2.0 | `OPENSSL-LICENSE.txt` |
| PCRE2 10.49 | 16-bit regular expressions without JIT | BSD-3-Clause WITH PCRE2-exception | `PCRE2-LICENCE.md` |
| SQLite 3.54.1 | Embedded database | Public domain | See the notice in `sqlite3.h` in the source archive |
| tomlc17 R20260501 | Project manifests | MIT | `TOML-LICENSE` |
| libucontext 1.3.3 | Context switching on musl | ISC | `LIBUCONTEXT-LICENSE` |
| zlib 1.4 | Compression | Zlib | `ZLIB-LICENSE` |

Linux releases link the target system's C library. Alpine builds use musl and include `MUSL-COPYRIGHT`.
Ubuntu builds include the GNU C Library notices in `GLIBC-COPYRIGHT` and `LGPL-2.1`. The macOS build
uses the system libraries supplied by Apple.

The PostgreSQL and MySQL packages use the system's libpq and MariaDB Connector/C through `pkg-config`.
The toolchain does not distribute those clients or the database servers.

The [i Runtime Exception](RUNTIME-EXCEPTION) applies to i's runtime material. Each third-party component
retains its own license.
