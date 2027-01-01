// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"
#include <errno.h>
#include <limits.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif

static Text parent(Text path) {
    Text slash = strrchr(path, '/');
    return !slash ? "." : slash == path ? "/" : copy(path, slash - path);
}

Text installation(void) {
    char path[PATH_MAX], absolute[PATH_MAX];
#ifdef __APPLE__
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size)) fatal("The executable path is too long.");
#else
    ssize_t n = readlink("/proc/self/exe", path, sizeof path - 1);
    if (n < 0) fatal("Cannot locate the compiler.");
    path[n] = 0;
#endif
    if (!realpath(path, absolute)) fatal("Cannot resolve %s.", path);
    return parent(parent(absolute));
}

static void mkdirs(Text path) {
    if (same(path, ".") || same(path, "/")) return;
    if (mkdir(path, 0755) == 0 || errno == EEXIST) return;
    if (errno == ENOENT) {
        mkdirs(parent(path));
        if (mkdir(path, 0755) == 0 || errno == EEXIST) return;
    }
    fatal("%s: %s", path, strerror(errno));
}

static int execute(const char *const *args, Text *output, Text toolchain) {
    int channel[2];
    if (output && pipe(channel)) fatal("Cannot open a pipe: %s", strerror(errno));
    pid_t child = fork();
    if (child < 0) fatal("Cannot start %s: %s", args[0], strerror(errno));
    if (!child) {
        if (output) {
            close(channel[0]);
            if (dup2(channel[1], STDOUT_FILENO) < 0) _exit(127);
            close(channel[1]);
        }
        if (toolchain) {
            setenv("I_TOOLCHAIN", toolchain, 1);
            unsetenv("I_LEAKS");
        }
        execvp(args[0], (char *const *) args);
        fprintf(stderr, "i: Cannot start %s: %s\n", args[0], strerror(errno));
        _exit(127);
    }
    if (output) {
        close(channel[1]);
        char bytes[8192];
        Buffer result = {0};
        for (;;) {
            ssize_t n = read(channel[0], bytes, sizeof bytes);
            if (n < 0 && errno == EINTR) continue;
            if (n < 0) fatal("Cannot read the output of %s.", args[0]);
            if (!n) break;
            writef(&result, "%.*s", (int) n, bytes);
        }
        close(channel[0]);
        *output = result.data ? result.data : "";
    }
    int status;
    while (waitpid(child, &status, 0) < 0)
        if (errno != EINTR) fatal("Cannot wait for %s.", args[0]);
    return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
}

int package_graph(Text root, Text *output) {
    Text toolchain = installation();
    Text args[] = {fmt("%s/bin/pm", toolchain), "--sources", root, NULL};
    return execute(args, output, toolchain);
}

// pkg-config quotes paths with spaces. Interpret its quoting without
// passing a library name or a flag through a command shell.
static void libraries(Names *compile, Names names) {
    if (!names.len) return;
    Names args = {0};
    push(args, "pkg-config");
    push(args, "--cflags");
    push(args, "--libs");
    each (i, names) push(args, names.items[i]);
    push(args, NULL);
    Text p;
    if (execute(args.items, &p, NULL)) fatal("Cannot locate the C libraries with pkg-config.");
    while (*(p += strspn(p, " \t\r\n"))) {
        char *arg = alloc(strcspn(p, "\n") + 1);
        size_t n = 0;
        char quote = 0;
        while (*p && *p != '\n' && (quote || !strchr(" \t\r", *p))) {
            char c = *p++;
            if (c == quote)
                quote = 0;
            else if (!quote && (c == '\'' || c == '"'))
                quote = c;
            else if (c == '\\' && quote != '\'' && *p)
                arg[n++] = *p++;
            else
                arg[n++] = c;
        }
        if (quote) fatal("Unclosed quote in the output of pkg-config.");
        if (n) push(*compile, arg);
    }
}

static Text temporary, source, executable, header;
static bool in_expansion;

static void cleanup(void) {
    if (in_expansion) return;
    if (header) unlink(header);
    if (source) unlink(source);
    if (executable) unlink(executable);
    if (temporary) rmdir(temporary);
    reset();
}

static void save(Program *program, Text file) {
    FILE *out = fopen(file, "w");
    if (!out) fatal("%s: %s", file, strerror(errno));
    emit(program, out);
    if (ferror(out) || fclose(out)) fatal("Cannot write %s.", file);
}

static void prepare(Text dir) {
    temporary = mkdtemp((char *) fmt("%s/.i.XXXXXX", dir));
    if (!temporary) fatal("Cannot create a build directory in %s: %s", dir, strerror(errno));
    source = fmt("%s/program.c", temporary);
    executable = fmt("%s/program", temporary);
    header = fmt("%s/declarations.h", temporary);
}

static Text c_compiler(void) {
    Text cc = getenv("CC");
#ifdef I_DEFAULT_CC
    if (!cc || !*cc) cc = I_DEFAULT_CC;
#elif defined(__APPLE__)
    if ((!cc || !*cc || same(cc, "clang")) && exists("/usr/bin/clang")) cc = "/usr/bin/clang";
#endif
    return cc && *cc ? cc : "clang";
}

static int build(Program *program, Text root, bool publish) {
    Names compile = {0};
    Text flags[] = {c_compiler(),
                    "-std=gnu11",
                    "-ffp-contract=off",
                    "-D_GNU_SOURCE",
                    "-D_DARWIN_C_SOURCE",
                    publish ? "-DNDEBUG" : "-UNDEBUG",
                    "-Wall",
                    "-Werror",
                    "-Wno-unused-label",
                    "-I",
                    fmt("%s/runtime", root),
                    NULL};
    for (int n = 0; flags[n]; n++) push(compile, flags[n]);
    // Keep the driver's default for development. A toolchain that enables
    // _FORTIFY_SOURCE also supplies the optimization level it requires.
    if (publish) push(compile, "-O2");
    if (program->companions.len) {
        FILE *file = fopen(header, "w");
        if (!file) fatal("Cannot create %s.", header);
        fprintf(file, "#include \"native.h\"\n%s", program->prototypes.data);
        if (ferror(file) || fclose(file)) fatal("Cannot write %s.", header);
        push(compile, "-I");
        push(compile, fmt("%s/bin/openssl/include", root));
        push(compile, "-I");
        push(compile, fmt("%s/bin/toml/src", root));
        push(compile, "-include");
        push(compile, header);
        each (n, program->companions) {
            Text path = program->companions.items[n];
            push(compile, *path == '/' ? path : fmt("./%s", path));
        }
    }
    push(compile, source);
    if (program->evaluation) push(compile, fmt("%s/bin/libexpand.a", root));
    push(compile, fmt("%s/bin/libi.a", root));
    push(compile, fmt("%s/bin/libpcre2-16.a", root));
    push(compile, fmt("%s/bin/libmpdec.a", root));
    push(compile, fmt("%s/bin/libnghttp2.a", root));
    push(compile, fmt("%s/bin/libssl.a", root));
    push(compile, fmt("%s/bin/libcrypto.a", root));
#ifdef __APPLE__
    push(compile, "-Wl,-dead_strip,-dead_strip_dylibs,-adhoc_codesign");
    if (publish) push(compile, "-Wl,-S,-x");
#else
#ifdef I_STATIC_LIBC
    bool system = program->libraries.len != 0;
#ifdef __GLIBC__
    // Name service modules on glibc must match the host libc. A separate
    // C translation unit may also call the resolver.
    system = system || program->resolver || program->companions.len;
#endif
    if (!system) {
        push(compile, "-static");
#ifdef I_STATIC_LIBDIR
        push(compile, "-L" I_STATIC_LIBDIR);
#endif
    }
#endif
    push(compile, "-Wl,--as-needed,--gc-sections,--exclude-libs,ALL");
    if (publish) push(compile, "-Wl,-s");
    push(compile, "-ldl");
    push(compile, "-pthread");
#endif
    push(compile, "-lm");
    libraries(&compile, program->libraries);
    push(compile, "-o");
    push(compile, executable);
    push(compile, NULL);
    return execute(compile.items, NULL, NULL);
}

// Generate each compile-time call in its own address space. Reachability and generated
// names for this call must not affect those of the program that contains it.
Text evaluate(Program *program, Module *module, Node *call) {
    Text root = installation();
    Text tmp = getenv("TMPDIR");
    char resolved[PATH_MAX];
    if (!realpath(tmp && *tmp ? tmp : "/tmp", resolved)) fatal("Cannot locate temporary files.");
    prepare(resolved);
    Text value = fmt("%s/value.i", temporary), reads = fmt("%s/inputs", temporary);
    Text arguments = fmt("%s/arguments", temporary), errors = fmt("%s/errors", temporary);
    Package *pkg = package_of(program, module->path);
    Text directory = pkg ? pkg->root : parent(module->file);
    pid_t child = fork();
    if (child < 0) fatal("Cannot start compile-time call.");
    if (!child) {
        in_expansion = true;
        // Attach failures of compile-time code to the call site.
        if (!freopen(errors, "w", stderr)) _exit(1);
        setvbuf(stderr, NULL, _IONBF, 0);
        problems = NULL;
        recovery = NULL;
        report = NULL;
        program->evaluation = call;
        Text inputs = syntax_inputs(program, call);
        save(program, source);
        if (inputs) {
            FILE *file = fopen(arguments, "wb");
            if (!file || fputs(inputs, file) < 0 || fclose(file)) fatal("Cannot write macro arguments.");
        }
        if (build(program, root, false) || chdir(directory)) _exit(1);
        unsetenv("I_LEAKS");
        const char *args[] = {executable, value, reads, arguments, pkg && pkg->cached ? "cached" : NULL, NULL};
        if (execute(args, NULL, NULL)) _exit(1);
        _exit(0);
    }
    int status;
    while (waitpid(child, &status, 0) < 0)
        if (errno != EINTR) fatal("Cannot wait for the compile-time call.");
    bool ok = WIFEXITED(status) && WEXITSTATUS(status) == 0 && exists(value);
    Text result = ok ? read_file(value) : NULL;
    if (result && program->points.len) {
        Text marks = strrchr(result, '\n');
        if (!marks || strncmp(marks, "\n// ", 4) || strlen(marks + 4) != (size_t) program->points.len)
            fatal("Missing coverage data from expansion.");
        each (k, program->points) program->points.items[k].reached |= marks[k + 4] == '1';
    }
    Text cause = exists(errors) ? read_file(errors) : "";
    unlink(errors);
    unlink(reads);
    unlink(value);
    unlink(arguments);
    unlink(source);
    unlink(executable);
    unlink(header);
    rmdir(temporary);
    temporary = source = executable = header = NULL;
    if (!ok) {
        size_t n = strlen(cause);
        while (n && (cause[n - 1] == '\r' || cause[n - 1] == '\n')) n--;
        error(at(call), "7.1", "The compile-time call failed.%s%s", n ? "\n" : "", copy(cause, n));
    }
    if (*cause) fputs(cause, stderr);
    return result;
}

// The seed builds two projects. Only the reference tests need an evaluator.
int bootstrap(Text input, Text output, bool publish) {
    atexit(cleanup);
    Text root = installation();
    Program program = {.library = fmt("%s/pkgs", root)};
    if (!analyze(&program, input, false, false)) {
        print_errors(&program);
        return 1;
    }
    if (!output) {
        emit(&program, stdout);
        return ferror(stdout) != 0;
    }
    if (!program.project) fatal("Expected a project.");
    Text name = program.project->name;
    if (!*name || strchr(name, '/') || same(name, ".") || same(name, "..")) fatal("Invalid executable name.");
    mkdirs(output);
    prepare(output);
    save(&program, source);
    int status = build(&program, root, publish);
    if (status) return status;
    Text dest = fmt("%s/%s", output, name);
    if (rename(executable, dest)) fatal("Cannot install %s: %s", dest, strerror(errno));
    executable = NULL;
    puts(dest);
    return 0;
}
