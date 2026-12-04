//! `I_RUN_CPU_LIMIT`, the review corpus's bound, limits the processor time
//! of the program and not of the build: a program whose build takes longer
//! than the limit still runs, and a program that does not stop is stopped
//! with `SIGXCPU`. See docs/testing.md.
#![cfg(unix)]

#[path = "common/test_project.rs"]
mod test_project;
use std::os::unix::process::ExitStatusExt;
use std::path::Path;
use std::process::Command;

const FAST: &str = "(\n\t(Io) = i/io\n)\n\nmain = () <- (io : Io) {\n\tio.print(\"done\")\n}\n";
const LOOP: &str =
    "(\n\tspin\n)\n\nspin = (n : Int) -> Never { spin(n + 1) }\n\nmain = () { spin(0) }\n";

fn package(main: &str) -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(dir.path().join("src")).unwrap();
    std::fs::create_dir_all(dir.path().join("test")).unwrap();
    std::fs::write(dir.path().join("i.toml"), test_project::manifest("app")).unwrap();
    std::fs::write(dir.path().join("src/main.i"), main).unwrap();
    let test = if main == LOOP {
        "(\n\ttestlib = (test) = i/test\n\tapp/main\n)\n\ntest(\"spins\", () { main.spin(0) })\n"
    } else {
        "(\n\ttestlib = (test) = i/test\n)\n\ntest(\"fast\", () { () })\n"
    };
    std::fs::write(dir.path().join("test/main_test.i"), test).unwrap();
    dir
}

/// Processor time used by the children of this process that have ended.
fn children_cpu() -> f64 {
    // SAFETY: `getrusage` writes only to `usage`.
    let mut usage = unsafe { std::mem::zeroed::<libc::rusage>() };
    assert_eq!(
        unsafe { libc::getrusage(libc::RUSAGE_CHILDREN, &mut usage) },
        0
    );
    let time = |t: libc::timeval| t.tv_sec as f64 + t.tv_usec as f64 / 1e6;
    time(usage.ru_utime) + time(usage.ru_stime)
}

/// Runs `i <command> --opt 0` with a limit of one second and no compiled
/// code from an earlier process, and gives its output and processor time.
fn i(command: &str, project: &Path) -> (std::process::Output, f64) {
    let before = children_cpu();
    let out = Command::new(env!("CARGO_BIN_EXE_i"))
        .args([command, "--opt", "0", "--project"])
        .arg(project)
        .env("I_RUN_CPU_LIMIT", "1")
        .env("I_CACHE", "off")
        .env("NO_COLOR", "1")
        .output()
        .unwrap();
    (out, children_cpu() - before)
}

#[test]
fn the_limit_starts_after_the_build() {
    let dir = package(FAST);
    for command in ["run", "test"] {
        let (out, cpu) = i(command, dir.path());
        let stdout = String::from_utf8_lossy(&out.stdout);
        assert!(
            out.status.success(),
            "{command}: {:?}\n{}",
            out.status,
            String::from_utf8_lossy(&out.stderr)
        );
        assert!(
            stdout.contains(if command == "run" { "done" } else { "1 passed" }),
            "{command}: {stdout}"
        );
        // Only meaningful while building takes longer than the limit.
        assert!(
            cpu > 1.5,
            "{command} took only {cpu:.2} s of processor time"
        );
    }
}

#[test]
fn a_program_that_does_not_stop_gets_sigxcpu() {
    let dir = package(LOOP);
    for command in ["run", "test"] {
        let (out, _) = i(command, dir.path());
        assert_eq!(
            out.status.signal(),
            Some(libc::SIGXCPU),
            "{command}: {:?}\n{}",
            out.status,
            String::from_utf8_lossy(&out.stderr)
        );
    }
}

#[test]
fn a_limit_that_is_not_a_number_is_an_error() {
    let dir = package(FAST);
    let out = Command::new(env!("CARGO_BIN_EXE_i"))
        .args(["run", "--project"])
        .arg(dir.path())
        .env("I_RUN_CPU_LIMIT", "soon")
        .output()
        .unwrap();
    assert!(!out.status.success());
    assert!(
        String::from_utf8_lossy(&out.stderr).contains("I_RUN_CPU_LIMIT must be a positive number"),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
}
