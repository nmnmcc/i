// SPDX-License-Identifier: GPL-3.0-or-later
#include "compiler.h"
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif

static void usage(void) {
    puts("Usage: i <command> [file | directory] [options]\n"
         "  run       Compile and run a program. Pass arguments after --.\n"
         "  build     Write an executable to the project's bin, to out for a file, or to -o DIR.\n"
         "  publish   Write an optimized executable to publish or to the directory given by -o.\n"
         "  test      Run the tests in a project. Use --filter for names and --watch to watch inputs.\n"
         "  check     Check a file or project.\n"
         "  fmt       Format source files, or list changes with --check. Use - for standard input.\n"
         "  lsp       Serve an editor over standard input and output.\n"
         "  types     Print the types of top-level definitions.\n"
         "  core      Display the checked program in the core language.\n"
         "  emit      Write the generated C to standard output.\n"
         "  add, remove, list, why, lock, fetch, update   Manage packages.\n"
         "  upgrade   Install a version of i.\n"
         "Use --release for optimization with build or run.");
}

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

static int child_process(const char *const *args, Text directory, Text *output, Text toolchain, unsigned seconds) {
    int channel[2];
    if (output && pipe(channel)) fatal("Cannot open a pipe: %s", strerror(errno));
    pid_t child = fork();
    if (child < 0) fatal("Cannot start %s: %s", args[0], strerror(errno));
    if (!child) {
        if (directory && chdir(directory)) {
            perror(directory);
            _exit(127);
        }
        if (output) {
            close(channel[0]);
            if (dup2(channel[1], STDOUT_FILENO) < 0) _exit(127);
            close(channel[1]);
        }
        if (toolchain) {
            setenv("I_TOOLCHAIN", toolchain, 1);
            unsetenv("I_LEAKS");
        }
        if (seconds) {
            signal(SIGALRM, SIG_DFL);
            alarm(seconds);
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
    if (WIFSIGNALED(status)) {
        if (seconds && WTERMSIG(status) == SIGALRM)
            fprintf(stderr, "The editor stopped the call after %u seconds.\n", seconds);
        return 128 + WTERMSIG(status);
    }
    return WEXITSTATUS(status);
}

int command(const char *const *args, Text directory, Text *output) {
    return child_process(args, directory, output, NULL, 0);
}

int package_graph(Text root, Text *output) {
    Text toolchain = installation();
    Text args[] = {fmt("%s/bin/pm", toolchain), "--sources", root, NULL};
    return child_process(args, NULL, output, toolchain, 0);
}

static int execute(const char *const *args) { return command(args, NULL, NULL); }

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
    if (command(args.items, NULL, &p)) fatal("Cannot locate the C libraries with pkg-config.");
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

static volatile sig_atomic_t running;

static void forward(int signal, siginfo_t *info, void *context) {
    // A terminal interrupts the foreground group, including the child.
    // A caller that signals i by PID expects its program to be interrupted.
    int saved = errno;
    if (running && info->si_pid > 0) kill(running, signal);
    errno = saved;
}

static int run_program(const char *const *args) {
    sigset_t set, previous;
    sigemptyset(&set);
    sigaddset(&set, SIGINT);
    sigaddset(&set, SIGTERM);
    sigprocmask(SIG_BLOCK, &set, &previous);
    pid_t program = fork();
    if (program < 0) fatal("Cannot run the program: %s", strerror(errno));
    if (!program) {
        sigprocmask(SIG_SETMASK, &previous, NULL);
        execv(executable, (char *const *) args);
        perror(executable);
        _exit(127);
    }
    running = program;
    struct sigaction handler = {.sa_sigaction = forward, .sa_flags = SA_SIGINFO};
    handler.sa_mask = set;
    sigaction(SIGINT, &handler, NULL);
    sigaction(SIGTERM, &handler, NULL);
    sigprocmask(SIG_SETMASK, &previous, NULL);

    watch_ready();
    // The child owns its copy of the arguments. Keep just the two paths
    // needed for cleanup, even when the program runs for days.
    char *binary = strdup(executable), *dir = strdup(temporary);
    executable = temporary = NULL;
    unlink(source);
    unlink(header);
    source = header = NULL;
    reset();
    int status;
    while (waitpid(program, &status, 0) < 0)
        if (errno != EINTR) fatal("Cannot wait for the program.");
    running = 0;
    if (binary) unlink(binary);
    if (dir) rmdir(dir);
    free(binary);
    free(dir);
    return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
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

Text c_compiler(void) {
    Text cc = getenv("CC");
#ifdef I_DEFAULT_CC
    if (!cc || !*cc) cc = I_DEFAULT_CC;
#elif defined(__APPLE__)
    if ((!cc || !*cc || same(cc, "clang")) && exists("/usr/bin/clang")) cc = "/usr/bin/clang";
#endif
    return cc && *cc ? cc : "clang";
}

typedef enum { DEVELOPMENT, OPTIMIZED, PUBLISHED } Build;

static int build(Program *program, Text root, Build mode) {
    bool release = mode != DEVELOPMENT;
    Names compile = {0};
    Text flags[] = {c_compiler(),
                    "-std=gnu11",
                    "-ffp-contract=off",
                    "-D_GNU_SOURCE",
                    "-D_DARWIN_C_SOURCE",
                    release ? "-DNDEBUG" : "-UNDEBUG",
                    "-Wall",
                    "-Werror",
                    "-Wno-unused-label",
                    "-I",
                    fmt("%s/runtime", root),
                    NULL};
    for (int n = 0; flags[n]; n++) push(compile, flags[n]);
    // Keep the driver's default for development. A toolchain that enables
    // _FORTIFY_SOURCE also supplies the optimization level it requires.
    if (release) push(compile, "-O2");
#ifdef __APPLE__
    // The system compiler can default to the host CPU even when i runs
    // under translation. Use the architecture of the installed archives.
    push(compile, "-arch");
#ifdef __x86_64__
    push(compile, "x86_64");
#else
    push(compile, "arm64");
#endif
#endif
    if (program->companions.len) {
        header = fmt("%s/declarations.h", temporary);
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
    if (mode == PUBLISHED) push(compile, "-Wl,-S,-x");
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
    if (mode == PUBLISHED) push(compile, "-Wl,-s");
    push(compile, "-ldl");
    push(compile, "-pthread");
#endif
    push(compile, "-lm");
    libraries(&compile, program->libraries);
    push(compile, "-o");
    push(compile, executable);
    push(compile, NULL);
    return execute(compile.items);
}

static int compile(Program *p, Text root, Build mode, Text cached) {
    if (cached && !access(cached, X_OK) && reuse(cached, executable)) return 0;
    int status = build(p, root, mode);
    if (!status) cache_executable(executable, cached);
    return status;
}

// Generate each compile-time call in its own address space. Reachability and generated
// names for this call must not affect those of the program that contains it.
Text evaluate(Program *program, Module *module, Node *call) {
    Text root = installation();
    Text tmp = getenv("TMPDIR");
    char resolved[PATH_MAX];
    if (!realpath(tmp && *tmp ? tmp : "/tmp", resolved)) fatal("Cannot locate temporary files.");
    prepare(resolved);
    prepare_cache(program, root);
    Text value = fmt("%s/value.i", temporary), reads = fmt("%s/inputs", temporary);
    Text arguments = fmt("%s/arguments", temporary), errors = fmt("%s/errors", temporary);
    Package *pkg = package_of(program, module->path);
    Text directory = pkg ? pkg->root : parent(module->file);
    pid_t child = fork();
    if (child < 0) fatal("Cannot start compile-time call.");
    if (!child) {
        in_expansion = true;
        // Carry the cause to the diagnostic at the call site. The editor
        // has no separate terminal for failures of compile-time code.
        if (!freopen(errors, "w", stderr)) _exit(1);
        setvbuf(stderr, NULL, _IONBF, 0);
        problems = NULL;
        recovery = NULL;
        report = NULL;
        program->evaluation = call;
        Text inputs = syntax_inputs(program, call);
        save(program, source);
        Text binary = program_key(program, source, false);
        Text cached = expansion_key(binary, inputs);
        if (reuse(cached, value)) _exit(0);
        if (inputs) {
            FILE *file = fopen(arguments, "wb");
            if (!file || fputs(inputs, file) < 0 || fclose(file)) fatal("Cannot write macro arguments.");
        }
        if (compile(program, root, DEVELOPMENT, binary) || chdir(directory)) _exit(1);
        unsetenv("I_LEAKS");
        const char *args[] = {executable, value, reads, arguments, pkg && pkg->cached ? "cached" : NULL, NULL};
        if (child_process(args, NULL, NULL, NULL, program->expansion_seconds)) _exit(1);
        if (!exists(reads)) reuse(value, cached);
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
    if (program->runner || observed) expansion_inputs(module, directory, reads, result ? result : "");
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

int cli(int argc, char **argv) {
    if (argc < 2 || same(argv[1], "--help") || same(argv[1], "help") || same(argv[1], "-h")) {
        usage();
        return argc < 2;
    }
    if (same(argv[1], "--version") || same(argv[1], "version")) {
        puts(I_VERSION);
        return 0;
    }
    atexit(cleanup);
    Text command = argv[1], input = NULL, output = NULL;
    if (same(command, "lsp")) {
        execl(fmt("%s/bin/ilsp", installation()), "i lsp", I_VERSION, (char *) NULL);
        fatal("Cannot start the language server: %s", strerror(errno));
    }
    if (same(command, "fmt")) return format_files(argc - 2, argv + 2);
    Text packages[] = {"add", "remove", "lock", "fetch", "update", "list", "why", "upgrade", NULL};
    for (int n = 0; packages[n]; n++)
        if (same(command, packages[n])) {
            Text installation_root = installation();
            setenv("I_TOOLCHAIN", installation_root, 1);
            execv(fmt("%s/bin/pm", installation_root), argv);
            fatal("Cannot start the package manager: %s", strerror(errno));
        }
    bool results = true, custom = false;
    Names options = {0};
    bool coverage = false, watch = false;
    bool testing = same(command, "test");
    bool run = same(command, "run") || testing, publish = same(command, "publish"), release = publish;
    bool checking = same(command, "check"), show = same(command, "types"), generate = same(command, "emit");
    bool dump = same(command, "core");
    if (!run && !publish && !checking && !show && !generate && !dump && !same(command, "build"))
        fatal("Unknown command '%s'.", command);
    int i = 2;
    for (; i < argc; i++) {
        Text arg = argv[i];
        if (same(arg, "--help") || same(arg, "-h")) {
            usage();
            return 0;
        }
        if (dump && same(arg, "--native")) continue;
        if (testing) {
            if (same(arg, "-w") || same(arg, "--watch")) {
                watch = true;
                continue;
            }
            if (same(arg, "-f")) arg = "--filter";
            if (same(arg, "-v")) arg = "--verbose";
            if (same(arg, "-u")) arg = "--update";
            if (same(arg, "-b")) arg = "--bench";
            if (same(arg, "-c")) arg = "--coverage";
            if (same(arg, "--native")) continue;
        }
        if (testing && (same(arg, "--update") || same(arg, "--fresh") || same(arg, "--json") ||
                        same(arg, "--verbose") || same(arg, "--coverage") || same(arg, "--bench"))) {
            if (same(arg, "--bench")) release = true;
            if (same(arg, "--coverage")) coverage = true;
            if (same(arg, "--coverage") || same(arg, "--bench") || same(arg, "--update")) results = false;
            push(options, arg);
            continue;
        }
        if (testing &&
            (same(arg, "--filter") || same(arg, "--seed") || same(arg, "--timeout") || same(arg, "--results"))) {
            if (++i >= argc) fatal("Expected a value for %s.", arg);
            if (same(arg, "--results")) custom = true;
            if (same(arg, "--seed") || same(arg, "--timeout")) {
                char *end;
                errno = 0;
                int64_t value = strtoll(argv[i], &end, 10);
                if (errno || end == argv[i] || *end || (same(arg, "--timeout") && (value < 0 || value > INT32_MAX)))
                    fatal("Invalid value for %s.", arg);
            }
            push(options, fmt("%s=%s", arg, argv[i]));
            continue;
        }
        if (same(arg, "--") && run) {
            ++i;
            break;
        }
        if (same(arg, "--release"))
            release = true;
        else if ((same(arg, "-o") || same(arg, "--output")) && (publish || same(command, "build"))) {
            if (++i >= argc || !argv[i][0]) fatal("Expected an output directory.");
            output = argv[i];
        } else if (*arg == '-')
            fatal("Unknown option '%s'.", arg);
        else if (input)
            fatal("Expected one source file or project.");
        else
            input = arg;
    }
    if (!input) input = ".";
    Text root = installation();
    if (coverage && release) fatal("Coverage requires a debug build.");
    if (watch) watch_tests();
    Program program = {.library = fmt("%s/pkgs", root), .coverage = coverage};
    if (!analyze(&program, input, checking || testing || show, testing)) {
        print_errors(&program);
        return 1;
    }
    if (testing && results && (program.project || custom)) {
        test_codes(&program, root, release);
        if (!custom) push(options, "--results=obj/test/results.json");
    }
    if (checking) return 0;
    if (show) {
        types(&program, stdout);
        return 0;
    }
    if (dump) {
        core(&program, stdout);
        return ferror(stdout) != 0;
    }
    if (generate) {
        emit(&program, stdout);
        return ferror(stdout) != 0;
    }

    Text name;
    if (program.project)
        name = program.project->name;
    else {
        Text base = strrchr(input, '/');
        name = base ? base + 1 : input;
        if (ends(name, ".i")) name = copy(name, strlen(name) - 2);
    }
    if (!*name || strchr(name, '/') || same(name, ".") || same(name, "..")) fatal("Invalid executable name.");
    if (!output) output = publish ? "publish" : program.project ? fmt("%s/bin", program.project->root) : "out";
    if (!run) mkdirs(output);
    Text temp = getenv("TMPDIR");
    Text dir = run ? (temp && *temp ? temp : "/tmp") : output;
    prepare(dir);
    save(&program, source);
    if (run) prepare_cache(&program, root);
    Text cached = run ? program_key(&program, source, release) : NULL;
    Build mode = publish ? PUBLISHED : release ? OPTIMIZED : DEVELOPMENT;
    int status = compile(&program, root, mode, cached);
    if (status) return status;
    if (run) {
        if (testing) {
            char path[PATH_MAX];
            if (!realpath(input, path)) fatal("Cannot open %s.", input);
            Text folder = program.project ? program.project->root : parent(path);
            if (!program.project) {
                for (Text dir = folder; !same(dir, parent(dir)); dir = parent(dir))
                    if (exists(fmt("%s/i.toml", dir))) {
                        folder = dir;
                        break;
                    }
            }
            if (chdir(folder)) fatal("Cannot run tests from %s.", folder);
            if (coverage || (program.project && results && !custom)) mkdirs("obj/test");
            Names args = {0};
            push(args, executable);
            each (k, options) push(args, options.items[k]);
            for (; i < argc; i++) push(args, argv[i]);
            push(args, NULL);
            return run_program(args.items);
        }
        argv[i - 1] = (char *) executable;
        return run_program((const char *const *) &argv[i - 1]);
    }
    Text dest = fmt("%s/%s", output, name);
    if (rename(executable, dest)) fatal("Cannot install %s: %s", dest, strerror(errno));
    executable = NULL;
    puts(dest);
    return 0;
}
