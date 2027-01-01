# SPDX-License-Identifier: GPL-3.0-or-later
# Clang implements the guaranteed tail calls of Section 5.2.
CC = clang
ifeq ($(shell uname),Darwin)
LDFLAGS += -Wl,-adhoc_codesign
ifneq ($(wildcard /usr/bin/clang),)
CC = /usr/bin/clang
endif
endif
PREFIX ?= /usr/local
CFLAGS ?= -O2 -g
ifeq ($(shell uname),Linux)
MUSL ?= $(shell ldd --version 2>&1 | grep -qi musl && echo yes)
# A configured compiler can find the host libc.a but use a different sysroot
# for linking. Check the link itself, including the other system libraries.
ifndef STATIC_LIBC
STATIC_LIBC := $(shell echo 'int main(void) { return 0; }' | $(CC) -x c - -static -ldl -lm -pthread -o /dev/null >/dev/null 2>&1 && echo yes)
endif
ifeq ($(STATIC_LIBC),yes)
LDFLAGS += -static
STATIC_BUILD = yes
ifdef STATIC_LIBDIR
LDFLAGS += -L$(STATIC_LIBDIR)
endif
endif
ifeq ($(MUSL),yes)
CONTEXT = bin/ucontext/libucontext.a
endif
endif
WARNINGS = -Wall -Wextra -Werror -Wno-unused-parameter
FLAGS = -std=gnu11 -D_GNU_SOURCE -D_DARWIN_C_SOURCE -ffunction-sections -fdata-sections $(WARNINGS) $(CPPFLAGS) $(CFLAGS)
COMPILER := $(patsubst compiler/native/%.c,bin/compiler/%.o,$(wildcard compiler/native/*.c)) bin/runtime/float_text.o
RUNTIME := $(patsubst runtime/%.c,bin/runtime/%.o,$(wildcard runtime/*.c))

PM := $(shell find tools/pm/src pkgs/std/src -type f ! -name '*_test.*')
SELF := $(shell find compiler/src -type f ! -name '*_test.*') compiler/i.toml
ARCHIVES = bin/libi.a bin/libpcre2-16.a bin/libmpdec.a bin/libnghttp2.a bin/libssl.a bin/libcrypto.a
SEED = bin/bootstrap/bin/i

.PHONY: all clean test install
all: bin/i bin/pm

bin/compiler/%.o: compiler/native/%.c compiler/native/compiler.h compiler/native/syntax.h
	@mkdir -p $(@D)
	$(CC) $(FLAGS) -c $< -o $@

bin/toml/src/tomlc17.h: build-aux/source.sh build-aux/sources
	sh build-aux/source.sh TOML "$(TOML_SOURCE)" bin/toml \
	    tomlc17-R20260501/src/tomlc17.c tomlc17-R20260501/src/tomlc17.h tomlc17-R20260501/LICENSE
	touch $@

bin/toml.o: bin/toml/src/tomlc17.h
	$(CC) -std=c17 -O2 -c bin/toml/src/tomlc17.c -o $@

# The seed and the compiler it builds share the host link settings.
bin/compiler/config.h: VERSION Makefile FORCE
	@mkdir -p $(@D)
	@{ printf '%s\n' '// SPDX-License-Identifier: GPL-3.0-or-later'; \
	    printf '#define I_VERSION "%s"\n' "$$(cat VERSION)"; \
	    $(if $(DEFAULT_CC),printf '#define I_DEFAULT_CC "%s"\n' '$(DEFAULT_CC)';) \
	    $(if $(STATIC_BUILD),printf '#define I_STATIC_LIBC 1\n';) \
	    $(if $(and $(STATIC_BUILD),$(STATIC_LIBDIR)),printf '#define I_STATIC_LIBDIR "%s"\n' '$(STATIC_LIBDIR)';) \
	} > $@.tmp
	@if cmp -s $@.tmp $@; then rm $@.tmp; else mv $@.tmp $@; fi

.PHONY: FORCE
FORCE:

bin/compiler/driver.o: bin/compiler/config.h compiler/src/driver/foreground.h
bin/compiler/driver.o: CPPFLAGS += -include bin/compiler/config.h
bin/compiler/project.o: bin/toml/src/tomlc17.h
bin/compiler/project.o: CPPFLAGS += -Ibin/toml/src

bin/libcrypto.a: build-aux/tls.sh build-aux/source.sh build-aux/sources
	+CC="$(CC)" sh build-aux/tls.sh "$(OPENSSL_SOURCE)" "$(MAKE)"

bin/libssl.a: bin/libcrypto.a
	@test -f "$@"

bin/libnghttp2.a: build-aux/http2.sh build-aux/source.sh build-aux/sources
	CC="$(CC)" AR="$(AR)" sh build-aux/http2.sh "$(NGHTTP2_SOURCE)"

# Follow PCRE2's NON-AUTOTOOLS-BUILD. The 16-bit library needs the JIT
# stubs even when building without a JIT. The character tables use the C locale.
PCRE2 = auto_possess chkdint compile compile_cgroup compile_class config context convert dfa_match \
    error extuni find_bracket jit_compile maketables match match_data match_next newline ord2utf \
    pattern_info script_run serialize string_utils study substitute substring tables ucd valid_utf xclass chartables
bin/pcre2/src/pcre2.h: Makefile build-aux/source.sh build-aux/sources
	sh build-aux/source.sh PCRE2 "$(PCRE2_SOURCE)" bin/pcre2 pcre2-10.49/src pcre2-10.49/LICENCE.md
	cp bin/pcre2/src/config.h.generic bin/pcre2/src/config.h
	cp bin/pcre2/src/pcre2_chartables.c.dist bin/pcre2/src/pcre2_chartables.c
	cp $@.generic $@

bin/pcre2/%.o: bin/pcre2/src/pcre2.h
	$(CC) -std=gnu11 -O2 -DHAVE_CONFIG_H -DPCRE2_CODE_UNIT_WIDTH=16 -DSUPPORT_PCRE2_16 \
	    -DSUPPORT_UNICODE -DPCRE2_STATIC -DHAVE_BUILTIN_MUL_OVERFLOW -DHAVE_BUILTIN_UNREACHABLE \
	    -ffunction-sections -fdata-sections -fvisibility=hidden -c bin/pcre2/src/pcre2_$*.c -o $@

bin/libpcre2-16.a: $(addprefix bin/pcre2/,$(addsuffix .o,$(PCRE2)))
	rm -f $@.tmp
	$(AR) rcs $@.tmp $^
	mv -f $@.tmp $@

bin/mpdecimal/libmpdec/mpdecimal.h: build-aux/source.sh build-aux/sources
	sh build-aux/source.sh MPDECIMAL "$(MPDECIMAL_SOURCE)" bin/mpdecimal \
	    mpdecimal-4.0.1/libmpdec mpdecimal-4.0.1/COPYRIGHT.txt
	sed 's/@MPD_HEADER_CONFIG@/#define MPD_CONFIG_64 1/' $@.in >$@

MPDECIMAL = basearith context constants convolute crt mpdecimal mpsignal difradix2 fnt fourstep io mpalloc numbertheory sixstep transpose
bin/mpdecimal/%.o: bin/mpdecimal/libmpdec/mpdecimal.h
	$(CC) -std=gnu11 -O2 -DCONFIG_64 -DANSI -DHAVE_UINT128_T -c bin/mpdecimal/libmpdec/$*.c -o $@

bin/libmpdec.a: $(addprefix bin/mpdecimal/,$(addsuffix .o,$(MPDECIMAL)))
	rm -f $@.tmp
	$(AR) rcs $@.tmp $^
	mv -f $@.tmp $@

bin/runtime/testing.o bin/compiler/cache.o: runtime/digest.h
bin/compiler/cache.o: compiler/src/driver/cache_files.h
bin/compiler/read.o $(RUNTIME): runtime/float_text.h
ifdef ZONEINFO
bin/runtime/calendar.o: CPPFLAGS += -DI_ZONEINFO='"$(ZONEINFO)"'
endif
bin/runtime/decimal.o: bin/mpdecimal/libmpdec/mpdecimal.h
bin/runtime/decimal.o: CPPFLAGS += -Ibin/mpdecimal/libmpdec
bin/runtime/regex.o: bin/libpcre2-16.a
bin/runtime/regex.o: CPPFLAGS += -Ibin/pcre2/src

bin/runtime/tcp.o bin/runtime/tls.o: runtime/tcp.h
bin/runtime/client.o bin/runtime/http.o bin/runtime/http1.o bin/runtime/http2.o bin/runtime/websocket.o: runtime/http.h runtime/tcp.h
bin/runtime/%.o: runtime/%.c runtime/i.h runtime/native.h runtime/tasks.h
	@mkdir -p $(@D)
	$(CC) $(FLAGS) -c $< -o $@

# Both libraries ship as members of libi.a. Programs that use neither
# compression nor SQLite pull in no objects from these two sources.
bin/sqlite/sqlite3.h: build-aux/source.sh build-aux/sources
	sh build-aux/source.sh SQLITE "$(SQLITE_SOURCE)" bin/sqlite \
	    sqlite-autoconf-3540100/sqlite3.h sqlite-autoconf-3540100/sqlite3.c
	touch $@

bin/sqlite/sqlite3.o: bin/sqlite/sqlite3.h
	$(CC) -std=gnu11 -O2 -fvisibility=hidden -ffunction-sections -fdata-sections \
	    -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE \
	    -DSQLITE_ENABLE_MATH_FUNCTIONS -c bin/sqlite/sqlite3.c -o $@

bin/runtime/sqlite.o: bin/sqlite/sqlite3.h
bin/runtime/sqlite.o: CPPFLAGS += -Ibin/sqlite

ZLIB = adler32 crc32 deflate inflate inftrees inffast trees zutil
ZHEADERS = crc32 deflate gzguts inffast inffixed inflate inftrees trees zconf zlib zutil
bin/zlib/zlib.h: build-aux/source.sh build-aux/sources
	sh build-aux/source.sh ZLIB "$(ZLIB_SOURCE)" bin/zlib \
	    $(addprefix zlib-1.4/,$(addsuffix .c,$(ZLIB)) $(addsuffix .h,$(ZHEADERS)) LICENSE)
	touch $@

bin/zlib/%.o: bin/zlib/zlib.h
	$(CC) -std=gnu11 -O2 -DZ_PREFIX -fvisibility=hidden -c bin/zlib/$*.c -o $@

bin/runtime/compression.o bin/runtime/http.o: bin/zlib/zlib.h
bin/runtime/compression.o bin/runtime/http.o: CPPFLAGS += -Ibin/zlib -DZ_PREFIX


# musl declares the context operations but provides no implementation.
bin/ucontext/libucontext.a: build-aux/source.sh build-aux/sources
	sh build-aux/source.sh UCONTEXT "$(UCONTEXT_SOURCE)" bin/ucontext
	$(MAKE) -C bin/ucontext CC="$(CC)" libucontext.a

bin/libi.a: $(RUNTIME) bin/toml.o bin/sqlite/sqlite3.o $(addprefix bin/zlib/,$(addsuffix .o,$(ZLIB))) $(CONTEXT)
	rm -f $@.tmp
	$(AR) rcs $@.tmp $(filter %.o,$^) $(if $(CONTEXT),bin/ucontext/arch/$(shell uname -m)/*.o)
	mv -f $@.tmp $@

# The self-built compiler supplies the parser for macro evaluators.
bin/compiler/service.c: bin/i2 compiler/bridge.i
	rm -rf bin/bootstrap/service
	mkdir -p bin/bootstrap/service
	printf '%s\n' '# SPDX-License-Identifier: GPL-3.0-or-later' 'name = "compiler"' > bin/bootstrap/service/i.toml
	cp -R compiler/src bin/bootstrap/service/
	cp compiler/bridge.i bin/bootstrap/service/src/main.i
	I_COMPILER_LEAKS=1 bin/i2 emit bin/bootstrap/service > $@.tmp
	mv -f $@.tmp $@

bin/compiler/bridge.o: compiler/bridge.c bin/compiler/service.c runtime/i.h runtime/native.h
	$(CC) $(FLAGS) -Wno-unused-label -Iruntime -Ibin/compiler -c $< -o $@

bin/libexpand.a: bin/compiler/bridge.o
	rm -f $@.tmp
	$(AR) rcs $@.tmp $^
	mv -f $@.tmp $@

bin/runtime/client.o bin/runtime/http.o bin/runtime/http2.o bin/runtime/http1.o bin/runtime/websocket.o bin/runtime/tls.o: CPPFLAGS += -Ibin/nghttp2/lib/includes -Ibin/openssl/include
bin/runtime/client.o bin/runtime/http.o bin/runtime/http2.o bin/runtime/http1.o bin/runtime/websocket.o bin/runtime/tls.o: bin/libnghttp2.a bin/libssl.a
ifneq ($(shell uname),Darwin)
bin/runtime/testing.o bin/runtime/hashes.o bin/compiler/cache.o: bin/libcrypto.a
bin/runtime/testing.o bin/runtime/hashes.o bin/compiler/cache.o: CPPFLAGS += -Ibin/openssl/include
CRYPTO = bin/libcrypto.a -ldl -pthread
endif

# Only the editor speaks JSON-RPC. Keep its parser and index out of i
# and out of programs built by i.
EDITOR := $(patsubst compiler/editor/%.c,bin/editor/%.o,$(wildcard compiler/editor/*.c))
bin/cjson/cJSON.h: build-aux/source.sh build-aux/sources
	sh build-aux/source.sh CJSON "$(CJSON_SOURCE)" bin/cjson \
	    cJSON-1.7.19/cJSON.c cJSON-1.7.19/cJSON.h cJSON-1.7.19/LICENSE
	touch $@

bin/cjson.o: bin/cjson/cJSON.h
	$(CC) -std=c11 -O2 -c bin/cjson/cJSON.c -o $@

bin/editor/sections.h: SPEC.md build-aux/spec.awk
	@mkdir -p $(@D)
	LC_ALL=C awk -f build-aux/spec.awk SPEC.md > $@

bin/editor/workspace.o: bin/editor/sections.h
bin/editor/%.o: compiler/editor/%.c compiler/editor/editor.h compiler/native/compiler.h bin/cjson/cJSON.h
	@mkdir -p $(@D)
	$(CC) $(FLAGS) -Icompiler/native -Ibin/cjson -Ibin/editor -c $< -o $@

bin/ilsp: $(EDITOR) $(filter-out bin/compiler/main.o,$(COMPILER)) bin/toml.o bin/cjson.o bin/libcrypto.a
	$(CC) $(LDFLAGS) $(CFLAGS) $(EDITOR) $(filter-out bin/compiler/main.o,$(COMPILER)) bin/toml.o bin/cjson.o $(CRYPTO) -lm -o $@.tmp
	mv -f $@.tmp $@

# Give the seed a private installation. Its package manager only reads
# the source graph and does not need the macro service.
$(SEED): $(COMPILER) bin/toml.o bin/libcrypto.a Makefile
	mkdir -p $(@D)
	for dir in runtime pkgs compiler; do ln -sfn ../../$$dir bin/bootstrap/$$dir; done
	for name in $(notdir $(ARCHIVES)) openssl toml; do ln -sfn ../../$$name $(@D)/$$name; done
	$(CC) $(LDFLAGS) $(CFLAGS) $(COMPILER) bin/toml.o $(CRYPTO) -lm -o $@.tmp
	mv -f $@.tmp $@

bin/bootstrap/bin/pm: $(SEED) $(ARCHIVES) $(PM) tools/pm/i.toml compiler/graph.i compiler/foundation.i
	rm -rf bin/bootstrap/graph
	mkdir -p bin/bootstrap/graph
	cp -R tools/pm/src tools/pm/i.toml bin/bootstrap/graph/
	cp compiler/graph.i bin/bootstrap/graph/src/main.i
	I_CACHE=off $(SEED) build -o $(@D) bin/bootstrap/graph

# On glibc a companion can use the host resolver. The compiler's own C
# inputs are known at build time and can link against a static libc.
ifeq ($(STATIC_BUILD),yes)
ifneq ($(MUSL),yes)
SELF_CC = BOOTSTRAP_CC="$(CC)" STATIC_LIBDIR="$(STATIC_LIBDIR)" CC="$(CURDIR)/build-aux/static-cc.sh"
endif
endif

bin/i1: bin/bootstrap/bin/pm $(SELF) bin/compiler/config.h build-aux/static-cc.sh
	$(SELF_CC) I_CACHE=off $(SEED) publish -o bin/bootstrap/first compiler
	mv -f bin/bootstrap/first/compiler $@

bin/i2: bin/i1
	$(SELF_CC) I_CACHE=off I_COMPILER_LEAKS=1 bin/i1 publish -o bin/bootstrap/second compiler
	mv -f bin/bootstrap/second/compiler $@

bin/i: bin/i2 bin/libexpand.a | bin/ilsp
	cp bin/i2 $@.tmp
	mv -f $@.tmp $@

bin/pm: bin/i $(PM) tools/pm/i.toml
	I_CACHE=off I_COMPILER_LEAKS=1 bin/i publish -o bin tools/pm

bin/assertions bin/style bin/relations bin/reference: bin/%: tests/%.c $(filter-out bin/compiler/main.o,$(COMPILER)) bin/toml.o bin/libcrypto.a
	$(CC) $(FLAGS) $(LDFLAGS) -Icompiler/native $< $(filter-out bin/compiler/main.o,$(COMPILER)) bin/toml.o $(CRYPTO) -lm -o $@.tmp
	mv -f $@.tmp $@

bin/index: tests/index.c bin/editor/index.o bin/editor/protocol.o bin/editor/workspace.o $(filter-out bin/compiler/main.o,$(COMPILER)) bin/toml.o bin/cjson.o bin/libcrypto.a
	$(CC) $(FLAGS) $(LDFLAGS) -Icompiler/native -Icompiler/editor -Ibin/cjson -Wl,$(if $(filter Darwin,$(shell uname)),-dead_strip,--gc-sections) $(filter-out bin/libcrypto.a,$^) $(CRYPTO) -lm -o $@.tmp
	mv -f $@.tmp $@

# Compare the C before the platform linker can add timestamps or build IDs.
.PHONY: bootstrap
bootstrap: bin/i bin/pm
	cmp bin/i2 bin/i
	$(SEED) emit compiler > bin/bootstrap/seed.c
	I_COMPILER_LEAKS=1 bin/i1 emit compiler > bin/bootstrap/first.c
	cmp bin/bootstrap/seed.c bin/bootstrap/first.c
	I_COMPILER_LEAKS=1 "$${I_COMPILER:-bin/i}" emit compiler > bin/bootstrap/second.c
	cmp bin/bootstrap/first.c bin/bootstrap/second.c
	$(SEED) emit bin/bootstrap/service > bin/bootstrap/service.c
	cmp bin/compiler/service.c bin/bootstrap/service.c
	I_COMPILER_LEAKS=1 bin/i fmt --check compiler
	bin/i run tests/run/hello.i > bin/bootstrap/hello.out
	cmp tests/run/hello.out bin/bootstrap/hello.out
	I_CACHE=off bin/i run examples/languages > bin/bootstrap/languages.out
	cmp examples/languages/expected.out bin/bootstrap/languages.out
	I_CACHE=off bin/i run examples/macros > bin/bootstrap/macros.out
	cmp examples/macros/expected.out bin/bootstrap/macros.out

test: bootstrap bin/assertions bin/style bin/relations bin/index bin/reference
	python3 tests/repository.py
	bin/style
	bin/index compiler tests/frontend/i.toml pkgs/*/i.toml tools/*/i.toml examples/*/i.toml tests/run/*.i tests/process/*.i
	python3 tests/editor.py
	python3 tests/relations.py
	python3 tests/format.py
	python3 tests/frontend.py
	python3 tests/style.py
	python3 tests/cases.py
	python3 tests/diagnostics.py
	python3 tests/mistakes.py
	sh tests/native.sh
	python3 tests/build.py
	python3 tests/core.py
	I_STATIC_LIBC="$(STATIC_LIBC)" I_MUSL="$(MUSL)" python3 tests/static.py
	python3 tests/values.py
	python3 tests/testing.py
	python3 tests/watch.py
	python3 tests/packages.py
	python3 tests/http_client.py
	python3 tests/process.py

install: bin/i bin/pm
	install -d "$(DESTDIR)$(PREFIX)/bin" "$(DESTDIR)$(PREFIX)/lib/i/bin" "$(DESTDIR)$(PREFIX)/lib/i/runtime"
ifdef CONTEXT
	install -m644 bin/ucontext/LICENSE "$(DESTDIR)$(PREFIX)/lib/i/LIBUCONTEXT-LICENSE"
	install -m644 build-aux/musl-COPYRIGHT "$(DESTDIR)$(PREFIX)/lib/i/MUSL-COPYRIGHT"
else ifeq ($(STATIC_LIBC),yes)
ifneq ($(wildcard /usr/share/doc/libc6/copyright),)
	install -m644 /usr/share/doc/libc6/copyright "$(DESTDIR)$(PREFIX)/lib/i/GLIBC-COPYRIGHT"
	install -m644 /usr/share/common-licenses/LGPL-2.1 "$(DESTDIR)$(PREFIX)/lib/i/LGPL-2.1"
endif
endif
	install -m755 bin/i bin/pm bin/ilsp "$(DESTDIR)$(PREFIX)/lib/i/bin/"
	install -m644 $(ARCHIVES) bin/libexpand.a "$(DESTDIR)$(PREFIX)/lib/i/bin/"
	install -m644 runtime/*.h "$(DESTDIR)$(PREFIX)/lib/i/runtime/"
	install -m644 bin/mpdecimal/COPYRIGHT.txt "$(DESTDIR)$(PREFIX)/lib/i/MPDECIMAL-COPYRIGHT.txt"
	install -m644 bin/pcre2/LICENCE.md "$(DESTDIR)$(PREFIX)/lib/i/PCRE2-LICENCE.md"
	install -d "$(DESTDIR)$(PREFIX)/lib/i/bin/openssl/include/openssl"
	install -m644 bin/openssl/include/openssl/*.h "$(DESTDIR)$(PREFIX)/lib/i/bin/openssl/include/openssl/"
	install -m644 bin/openssl/LICENSE.txt "$(DESTDIR)$(PREFIX)/lib/i/OPENSSL-LICENSE.txt"
	install -m644 bin/toml/src/tomlc17.h "$(DESTDIR)$(PREFIX)/lib/i/runtime/"
	install -m644 bin/zlib/LICENSE "$(DESTDIR)$(PREFIX)/lib/i/ZLIB-LICENSE"
	install -m644 bin/cjson/LICENSE "$(DESTDIR)$(PREFIX)/lib/i/CJSON-LICENSE"
	install -m644 bin/toml/LICENSE "$(DESTDIR)$(PREFIX)/lib/i/TOML-LICENSE"
	install -m644 bin/nghttp2/COPYING "$(DESTDIR)$(PREFIX)/lib/i/NGHTTP2-COPYING"
	install -m644 LICENSE RUNTIME-EXCEPTION THIRD-PARTY-NOTICES.md "$(DESTDIR)$(PREFIX)/lib/i/"
	install -d "$(DESTDIR)$(PREFIX)/lib/i/compiler"
	install -m644 compiler/foundation.i "$(DESTDIR)$(PREFIX)/lib/i/compiler/"
	find pkgs/*/i.toml pkgs/*/src -type f \( -name i.toml -o -name '*.i' -o -name '*.c' -o -name '*.h' \) \
		! -name '*_test.*' | while IFS= read -r file; do \
		install -d "$(DESTDIR)$(PREFIX)/lib/i/$$(dirname "$$file")"; \
		install -m644 "$$file" "$(DESTDIR)$(PREFIX)/lib/i/$$file"; \
	done
	ln -sfn ../lib/i/bin/i "$(DESTDIR)$(PREFIX)/bin/i"

clean:
	rm -rf bin/bootstrap bin/seed bin/i1 bin/i2
	rm -f bin/reference
	rm -rf bin/ucontext
	rm -rf bin/index bin/ilsp bin/editor bin/cjson bin/cjson.o bin/pm bin/zlib bin/sqlite bin/toml bin/toml.o bin/assertions bin/style bin/relations bin/nghttp2 bin/libnghttp2.a bin/openssl bin/libssl.a bin/libcrypto.a bin/mpdecimal bin/libmpdec.a bin/pcre2 bin/libpcre2-16.a bin/compiler bin/runtime bin/libi.a bin/libexpand.a bin/i
