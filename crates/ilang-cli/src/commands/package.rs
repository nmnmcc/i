//! The commands for packages: `i new`, `i add`, `i remove`,
//! `i update`, `i publish`, `i interface`, and `i deps`.
//!
//! These are tools, not rules of the language. `i.toml` is changed with
//! `toml_edit`, so its formatting and comments are kept, and then the
//! package is loaded, which brings `i.lock` up to date. When loading
//! fails, `i.toml` and `i.lock` are both put back as they were.
//!
//! `i add` and `i update` print the host services and external functions
//! that the new versions can use and the old ones could not, as
//! `new permission: …`; `i deps` prints them all. A package can use what
//! its modules declare, and the host services of the library modules that
//! they import: a module that imports `i/io` can print.

use crate::output::outln;
use anyhow::{Context, Result, anyhow, bail};
use clap::Subcommand;
use ilang_check::hir::{self, DefKind, TypeBody, TypeKind, TypeRef};
use ilang_check::identity::{PackageIdentity, type_identity};
use ilang_check::types::ShownType;
use ilang_package::git::Git;
use ilang_package::manifest::{self, DependencySource, Version, parse_location, parse_version};
use ilang_package::{Diagnostic, LoadOptions, ModuleKind, PackageGraph, PackageId, is_name};
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};
use toml_edit::{DocumentMut, InlineTable, Item, TableLike, Value};

#[derive(Subcommand)]
pub enum PackageCommand {
    /// Make a new package, with a program and a test.
    New {
        /// The name of the package.
        name: String,
        /// The directory to make; by default `NAME`.
        #[arg(long)]
        path: Option<PathBuf>,
    },
    /// Add a dependency to `i.toml`, and bring `i.lock` up to date.
    Add {
        /// The dependency name.
        name: String,
        /// `location` or `location@version`. With no version, the newest
        /// tag `vX.Y.Z` of the repository is used, or for `repo//dir` the
        /// newest tag `dir-vX.Y.Z` (`/` in the directory written as `-`).
        #[arg(required_unless_present = "path", conflicts_with = "path")]
        location: Option<String>,
        /// A package in a directory on this computer, in place of a location.
        #[arg(long)]
        path: Option<PathBuf>,
        /// Add it to `[dev-dependencies]`: only the tests use it.
        #[arg(long)]
        dev: bool,
        /// The package directory, with its `i.toml`.
        #[arg(long, default_value = ".")]
        project: PathBuf,
    },
    /// Take a dependency out of `i.toml`, and bring `i.lock` up to date.
    Remove {
        /// The dependency name.
        name: String,
        #[arg(long, default_value = ".")]
        project: PathBuf,
    },
    /// Raise dependencies to the newest version with the same major version,
    /// and bring `i.lock` up to date.
    Update {
        /// The dependencies to raise; by default all of them.
        names: Vec<String>,
        #[arg(long, default_value = ".")]
        project: PathBuf,
    },
    /// Check the package and tag a new version `vX.Y.Z` in git, or
    /// `dir-vX.Y.Z` for a package in the directory `dir` of the repository.
    /// Nothing is pushed.
    Publish {
        /// The version, as `1.4.0`.
        version: String,
        /// Do every check, but make no tag.
        #[arg(long)]
        dry_run: bool,
        #[arg(long, default_value = ".")]
        project: PathBuf,
    },
    /// Write the public interface of the package to a file, with the
    /// stability mark of each export; or compare the package with such a
    /// file, and say the version step that the changes need. The comparison
    /// is the one of `i publish`. Nothing in the package is changed.
    Interface {
        /// With no `--against`: the version of the package now, as `1.0.0`.
        /// With `--against`: the next version, which must be a big enough
        /// step from the version of the file.
        #[arg(long, required_unless_present = "against")]
        version: Option<String>,
        /// An interface file written by `i interface`, to compare with.
        #[arg(long, conflicts_with = "output")]
        against: Option<PathBuf>,
        /// The file to write; by default the interface goes to the standard
        /// output.
        #[arg(long)]
        output: Option<PathBuf>,
        #[arg(long, default_value = ".")]
        project: PathBuf,
    },
    /// Print the packages that the program uses, and the host services and
    /// external functions that each one can use.
    Deps {
        #[arg(long, default_value = ".")]
        project: PathBuf,
        #[arg(long, value_enum)]
        target: Option<crate::TargetArg>,
    },
}

/// Runs a package command.
pub fn run(command: PackageCommand) -> Result<ExitCode> {
    match command {
        PackageCommand::New { name, path } => new(&name, path),
        PackageCommand::Add {
            name,
            location,
            path,
            dev,
            project,
        } => add(&project, &name, location.as_deref(), path.as_deref(), dev),
        PackageCommand::Remove { name, project } => remove(&project, &name),
        PackageCommand::Update { names, project } => update(&project, &names),
        PackageCommand::Publish {
            version,
            dry_run,
            project,
        } => publish(&project, &version, dry_run),
        PackageCommand::Interface {
            version,
            against,
            output,
            project,
        } => interface(
            &project,
            version.as_deref(),
            against.as_deref(),
            output.as_deref(),
        ),
        PackageCommand::Deps { project, target } => {
            deps(&project, target.map(ilang_wasm::Target::from))
        }
    }
}

// ---- i new ----

/// The standard library: the package in the directory `stdlib` of the
/// repository of the language. `i new` makes every package depend on it, at
/// the newest tag `stdlib-vX.Y.Z` when the package is made.
const LIBRARY_PLACE: &str = "github.com/nmnmcc/i//stdlib";

fn new(name: &str, path: Option<PathBuf>) -> Result<ExitCode> {
    if !is_name(name) {
        bail!(
            "the package name `{name}` must be a name: a lowercase letter, then lowercase letters, digits and `_`"
        );
    }
    if name == "i" {
        bail!("the package name `i` is reserved for the standard library");
    }
    let dir = path.unwrap_or_else(|| PathBuf::from(name));
    if dir.exists() && std::fs::read_dir(&dir)?.next().is_some() {
        bail!("`{}` is already there and is not empty", dir.display());
    }
    // The version of the standard library is resolved before anything is
    // written, so that a package is made whole or not at all.
    let newest = newest_library()?;
    let files = [
        (
            "i.toml",
            format!(
                "name = {name:?}\n[test]\ncollection = \"i/test.tests\"\n[dependencies]\ni = \"{LIBRARY_PLACE}@{newest}\"\n"
            ),
        ),
        (".gitignore", "/build/\n".to_string()),
        ("src/main.i", formatted(main_module(name))),
        ("test/main_test.i", formatted(test_module(name))),
    ];
    for (file, text) in &files {
        let p = dir.join(file);
        if let Some(parent) = p.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(&p, text)
            .with_context(|| format!("`{}` could not be written", p.display()))?;
    }
    outln!("made the package `{name}` in `{}`", dir.display());
    outln!("run it with `i run --project {}`", dir.display());
    Ok(ExitCode::SUCCESS)
}

/// The newest version of the standard library, from the tags
/// `stdlib-vX.Y.Z` of its repository: fetched, or when offline, in the cache.
fn newest_library() -> Result<Version> {
    let cannot = |why: String| {
        anyhow!(
            "the newest version of the standard library `{LIBRARY_PLACE}` could not be found, so no package was made: {why}"
        )
    };
    let mut git = git().map_err(|e| cannot(e.to_string()))?;
    let tags = fetched_tags(&mut git, LIBRARY_PLACE).map_err(|e| cannot(e.to_string()))?;
    tags.last().copied().ok_or_else(|| {
        let why = if LoadOptions::from_env().offline {
            "it has no tag `stdlib-vX.Y.Z` in the cache, and the network may not be used (offline)"
        } else {
            "it has no tag `stdlib-vX.Y.Z`"
        };
        cannot(why.to_string())
    })
}

/// The source as `i fmt` writes it, so that `i fmt --check` passes on a new
/// package.
fn formatted(source: String) -> String {
    ilang_syntax::format::format(&source).unwrap_or(source)
}

fn main_module(name: &str) -> String {
    format!(
        r#"//// The package `{name}`. It imports the standard service `Io` from `i/io`
//// (§9.7), and `i run` gives it, so the program can print.

((Io) = i/io)

(greeting)

/// The greeting for `who`.
greeting = (who : String) -> String {{ "Hello, " <> who <> "!" }}

main = () <- (io : Io) {{
  io.print(greeting("{name}"))
}}
"#
    )
}

fn test_module(name: &str) -> String {
    format!(
        r#"(
	testlib = (test) = i/test
	{name}/main)


test("greets", () {{
  main.greeting("i") |>
    ("Hello, i!") {{ () }}
    & (other) {{ panic(other) }}
}})
"#
    )
}

// ---- Loading ----

/// Loads the package in `project` with its tests, so that its
/// dev-dependencies are loaded too, with the options of the environment.
fn load(project: &Path, write_lock: bool) -> (PackageGraph, Vec<Diagnostic>) {
    ilang_package::load_with(
        project,
        &LoadOptions {
            tests: true,
            write_lock,
            ..LoadOptions::from_env()
        },
    )
}

/// The rendered problems, as an error.
fn problems(graph: &PackageGraph, diags: &[Diagnostic]) -> anyhow::Error {
    let errors = diags.iter().filter(|d| d.is_error()).count();
    let mut lines = graph.sources.render_all(diags);
    lines.push(format!(
        "{errors} error{}",
        if errors == 1 { "" } else { "s" }
    ));
    anyhow!(lines.join("\n"))
}

/// Git for the cache and the URLs of the environment.
fn git() -> Result<Git> {
    let options = LoadOptions::from_env();
    let cache = options.cache.ok_or_else(|| {
        anyhow!("there is no cache directory for packages got by location; set `ILANG_CACHE`")
    })?;
    Ok(Git::new(cache, options.offline, options.git_urls))
}

/// The versions of the tags `<prefix>vX.Y.Z` of the package at `place` (a
/// location with its `//dir`, without a version), newest last: `vX.Y.Z` for
/// the root package of a repository, `stdlib-vX.Y.Z` for `//stdlib`. The
/// tags are fetched first, unless offline.
fn fetched_tags(git: &mut Git, place: &str) -> Result<Vec<Version>> {
    if !LoadOptions::from_env().offline {
        git.fetch(place).map_err(|e| anyhow!(e.message))?;
    }
    git.tags(place).map_err(|e| anyhow!(e.message))
}

// ---- i.toml ----

/// The `i.toml` of a package, to be changed.
struct PackageFile {
    path: PathBuf,
    /// The text as it was read, to put back when something fails.
    text: String,
    /// `i.lock` as it was before, or `None` when there was none, to put
    /// back when something fails: loading may write it before it finds a
    /// problem.
    lock: Option<Vec<u8>>,
    doc: DocumentMut,
    manifest: manifest::Manifest,
}

const TABLES: [&str; 2] = ["dependencies", "dev-dependencies"];

impl PackageFile {
    fn read(project: &Path) -> Result<PackageFile> {
        let path = project.join("i.toml");
        let text = std::fs::read_to_string(&path)
            .with_context(|| format!("there is no `i.toml` in `{}`", project.display()))?;
        let doc: DocumentMut = text
            .parse()
            .with_context(|| format!("`{}` is not correct TOML", path.display()))?;
        let (manifest, diags) = manifest::parse_manifest(&text);
        let Some(manifest) = manifest else {
            let why: Vec<String> = diags.iter().map(|d| d.message.clone()).collect();
            bail!("`{}` is not correct: {}", path.display(), why.join("; "));
        };
        let lock = std::fs::read(project.join("i.lock")).ok();
        Ok(PackageFile {
            path,
            text,
            lock,
            doc,
            manifest,
        })
    }

    /// The table `[dependencies]` or `[dev-dependencies]`, made when it is
    /// not there.
    fn table(&mut self, dev: bool) -> Result<&mut dyn TableLike> {
        let key = TABLES[dev as usize];
        self.doc
            .entry(key)
            .or_insert(toml_edit::table())
            .as_table_like_mut()
            .ok_or_else(|| anyhow!("`{key}` in `i.toml` must be a table"))
    }

    /// Which table has the dependency `name`: `Some(false)` for
    /// `[dependencies]`, `Some(true)` for `[dev-dependencies]`.
    fn find(&self, name: &str) -> Option<bool> {
        TABLES.iter().enumerate().find_map(|(i, key)| {
            self.doc
                .get(key)
                .and_then(Item::as_table_like)
                .filter(|t| t.contains_key(name))
                .map(|_| i == 1)
        })
    }

    /// Sets the dependency `name` in its table to `value`, keeping the
    /// comments around an entry that was there: the key, with the comments
    /// above it, stays, and the value keeps its trailing comment. An entry
    /// written as its own table is changed by [`set_table`].
    fn set(&mut self, dev: bool, name: &str, mut value: Value) -> Result<()> {
        if let Some(Item::Table(parent)) = self.doc.get_mut(TABLES[dev as usize])
            && matches!(parent.get(name), Some(Item::Table(_)))
        {
            set_table(parent, name, value);
            return Ok(());
        }
        let table = self.table(dev)?;
        match table.get_mut(name) {
            Some(old) => {
                if let Some(v) = old.as_value() {
                    *value.decor_mut() = v.decor().clone();
                }
                *old = Item::Value(value);
            }
            None => {
                table.insert(name, Item::Value(value));
            }
        }
        Ok(())
    }

    /// The changed text, with the line ends of the file as it was read.
    fn changed_text(&self) -> String {
        let text = self.doc.to_string();
        if self.text.contains("\r\n") {
            text.replace("\r\n", "\n").replace('\n', "\r\n")
        } else {
            text
        }
    }

    fn write(&self) -> Result<()> {
        std::fs::write(&self.path, self.changed_text())
            .with_context(|| format!("`{}` could not be written", self.path.display()))
    }

    /// Puts `i.toml` and `i.lock` back as they were read.
    fn restore(&self) {
        let _ = std::fs::write(&self.path, &self.text);
        let lock = self.path.with_file_name("i.lock");
        let _ = match &self.lock {
            Some(bytes) => std::fs::write(&lock, bytes),
            None => std::fs::remove_file(&lock),
        };
    }
}

/// Sets the dependency `name` of `parent`, written as its own table
/// `[dependencies.name]`, to `value`, keeping its comments. A path stays
/// that table, with its header and the comments of its entries. A location
/// is a string, so it becomes an entry `name = "…"`: when `parent` has no
/// header of its own, it takes the header's place and its comments;
/// otherwise the comments above the header go above the entry.
fn set_table(parent: &mut toml_edit::Table, name: &str, mut value: Value) {
    let Some(Item::Table(old)) = parent.get_mut(name) else {
        return;
    };
    if let Value::InlineTable(new) = value {
        let gone: Vec<String> = old
            .iter()
            .map(|(k, _)| k.to_string())
            .filter(|k| !new.contains_key(k))
            .collect();
        for k in gone {
            old.remove(&k);
        }
        for (k, mut v) in new {
            match old.get(&k).and_then(Item::as_value) {
                Some(o) => *v.decor_mut() = o.decor().clone(),
                None => v.decor_mut().clear(),
            }
            old.insert(&k, Item::Value(v));
        }
        return;
    }
    let decor = old.decor().clone();
    let position = old.position();
    // The key keeps its place in `parent`, but not the format it had in
    // the header.
    if parent.is_implicit() {
        parent.set_implicit(false);
        *parent.decor_mut() = decor;
        parent.set_position(position);
        parent.insert(name, Item::Value(value));
        if let Some(mut key) = parent.key_mut(name) {
            key.leaf_decor_mut().clear();
        }
        return;
    }
    let text = |raw: Option<&toml_edit::RawString>| {
        raw.and_then(|r| r.as_str()).unwrap_or_default().to_string()
    };
    let comments = text(decor.prefix());
    let comments = comments.trim_start_matches(['\n', '\r', ' ', '\t']);
    let after = text(decor.suffix());
    if after.trim_start().starts_with('#') {
        value.decor_mut().set_suffix(after);
    }
    parent.insert(name, Item::Value(value));
    if let Some(mut key) = parent.key_mut(name) {
        key.leaf_decor_mut().clear();
        if !comments.is_empty() {
            key.leaf_decor_mut().set_prefix(comments);
        }
    }
}

/// Writes the changed `i.toml`, loads the package, which brings `i.lock` up
/// to date, and prints what is new in the permissions compared to `before`.
/// When loading fails, `i.toml` is put back.
fn write_and_load(project: &Path, file: &PackageFile, before: &Report) -> Result<()> {
    file.write()?;
    let (graph, diags) = load(project, true);
    if diags.iter().any(Diagnostic::is_error) || graph.root.is_none() {
        file.restore();
        return Err(problems(&graph, &diags).context(
            "the package could not be loaded, so `i.toml` and `i.lock` were not changed",
        ));
    }
    match report(&graph) {
        Ok(after) => print_new_permissions(before, &after),
        Err(e) => eprintln!("warning: the permissions could not be listed: {e:#}"),
    }
    Ok(())
}

/// The report of the package as it is now, before a change. Empty when it
/// cannot be made, so that everything is shown as new after the change.
fn report_before(project: &Path) -> Report {
    let (graph, diags) = load(project, false);
    if diags.iter().any(Diagnostic::is_error) {
        return Report::default();
    }
    report(&graph).unwrap_or_default()
}

// ---- i add ----

fn add(
    project: &Path,
    name: &str,
    location: Option<&str>,
    path: Option<&Path>,
    dev: bool,
) -> Result<ExitCode> {
    let mut file = PackageFile::read(project)?;
    // The dependency name is a name, not `i`, and not the name of this package.
    if !is_name(name) || name == "i" || name == file.manifest.name {
        bail!(
            "the dependency name `{name}` must be a name, not `i`, and not the name of this package"
        );
    }
    if let Some(other) = file.find(name)
        && other != dev
    {
        bail!(
            "`{name}` is already in `[{}]`; a dependency name and a dev-dependency name may not be the same",
            TABLES[other as usize]
        );
    }
    let before = report_before(project);
    let (value, shown) = match (location, path) {
        (Some(location), _) => {
            let full = match location.rsplit_once('@') {
                Some(_) => location.to_string(),
                None => {
                    let place = parse_location(&format!("{location}@0.0.0"))
                        .map_err(|(_, m)| anyhow!(m))?;
                    let place = place.place();
                    let tags = fetched_tags(&mut git()?, &place)?;
                    let newest = tags.last().ok_or_else(|| {
                        let prefix = ilang_package::git::tag_prefix(
                            ilang_package::git::split_place(&place).1,
                        );
                        anyhow!("`{place}` has no tag `{prefix}vX.Y.Z`, so it has no version")
                    })?;
                    format!("{location}@{newest}")
                }
            };
            parse_location(&full).map_err(|(_, m)| anyhow!(m))?;
            (Value::from(full.clone()), full)
        }
        (None, Some(path)) => {
            let target = path
                .canonicalize()
                .with_context(|| format!("there is no directory `{}`", path.display()))?;
            if !target.join("i.toml").is_file() {
                bail!("there is no `i.toml` in `{}`", path.display());
            }
            let base = project.canonicalize()?;
            let rel = relative(&base, &target);
            let mut t = InlineTable::new();
            t.insert("path", Value::from(rel.clone()));
            (Value::InlineTable(t), format!("{{ path = \"{rel}\" }}"))
        }
        (None, None) => bail!("give a location, or `--path`"),
    };
    file.set(dev, name, value)?;
    write_and_load(project, &file, &before)?;
    outln!("added `{name} = {shown}` to [{}]", TABLES[dev as usize]);
    Ok(ExitCode::SUCCESS)
}

// ---- i remove ----

fn remove(project: &Path, name: &str) -> Result<ExitCode> {
    let mut file = PackageFile::read(project)?;
    let Some(dev) = file.find(name) else {
        bail!("`{name}` is not a dependency or a dev-dependency of this package");
    };
    file.table(dev)?.remove(name);
    file.write()?;
    let (graph, diags) = load(project, true);
    if diags.iter().any(Diagnostic::is_error) || graph.root.is_none() {
        file.restore();
        return Err(problems(&graph, &diags).context(
            "the package could not be loaded, so `i.toml` and `i.lock` were not changed",
        ));
    }
    outln!("removed `{name}` from [{}]", TABLES[dev as usize]);
    Ok(ExitCode::SUCCESS)
}

// ---- i update ----

fn update(project: &Path, names: &[String]) -> Result<ExitCode> {
    // Authenticate the current resolution before changing requirements. A
    // version bump must not hide a moved historical tag (or corrupt cache),
    // and a no-op update must not report success without checking integrity.
    let (graph, diags) = load(project, false);
    if diags.iter().any(|d| {
        matches!(
            d.code,
            ilang_package::code::LOCK_MISMATCH | ilang_package::code::PACKAGE_FILES
        )
    }) {
        return Err(problems(&graph, &diags));
    }
    let mut file = PackageFile::read(project)?;
    let all: Vec<(bool, manifest::Dependency)> = file
        .manifest
        .dependencies
        .iter()
        .map(|d| (false, d.clone()))
        .chain(
            file.manifest
                .dev_dependencies
                .iter()
                .map(|d| (true, d.clone())),
        )
        .collect();
    for n in names {
        if !all.iter().any(|(_, d)| &d.name == n) {
            bail!("`{n}` is not a dependency or a dev-dependency of this package");
        }
    }
    let before = report_before(project);
    let mut git = git()?;
    // By repository and tag prefix, as `place` is: one repository may hold
    // the tags of several packages.
    let mut fetched: HashSet<String> = HashSet::new();
    let mut changes = Vec::new();
    for (dev, d) in &all {
        if !names.is_empty() && !names.contains(&d.name) {
            continue;
        }
        let DependencySource::Location(loc) = &d.source else {
            if names.contains(&d.name) {
                outln!("`{}` is a path dependency; it has no versions", d.name);
            }
            continue;
        };
        let place = loc.place();
        let tags = if fetched.insert(place.clone()) {
            fetched_tags(&mut git, &place)?
        } else {
            git.tags(&place).map_err(|e| anyhow!(e.message))?
        };
        // A new major version is another package.
        let Some(&newest) = tags
            .iter()
            .filter(|v| v.major == loc.version.major && **v > loc.version)
            .max()
        else {
            continue;
        };
        file.set(*dev, &d.name, Value::from(format!("{place}@{newest}")))?;
        changes.push(format!("{}: {place} {} -> {newest}", d.name, loc.version));
    }
    if changes.is_empty() {
        outln!("every dependency is at the newest version of its major version");
        return Ok(ExitCode::SUCCESS);
    }
    write_and_load(project, &file, &before)?;
    for c in changes {
        outln!("updated {c}");
    }
    Ok(ExitCode::SUCCESS)
}

// ---- Permissions: i deps ----

/// What one package that the program uses can use.
#[derive(Clone, Debug, Default)]
struct PackageReport {
    /// How the package is shown: `location version`, `path dir`, or the
    /// compiled package.
    shown: String,
    /// Only the tests of the compiled package use it.
    dev: bool,
    /// Its `i.toml` has `hostcall = true`.
    hostcall: bool,
    /// Each permission, as `host service "ns"` or `external "m" "f"`, and
    /// where it comes from: the names that declare it, as
    /// `module/path.Name`, and the modules that import a library module
    /// that declares it, as `module/path imports i/io.Io`.
    permissions: BTreeMap<String, BTreeSet<String>>,
}

/// The packages of a program, by a key that is the same for every version
/// of one package: `location@major`, `path <dir>`, or `` for the
/// compiled package.
#[derive(Clone, Debug, Default)]
struct Report {
    packages: BTreeMap<String, PackageReport>,
}

/// The host services and the external functions that each
/// package of the graph can use, from the resolved program: those that its
/// modules declare, and the host services of the library modules that they
/// import.
fn report(graph: &PackageGraph) -> Result<Report> {
    let mut expanded_graph = graph.clone();
    let mut expanded = ilang_macro::project::expand(&mut expanded_graph)
        .map_err(|diags| problems(&expanded_graph, &diags))?;
    expanded.lower_quotes();
    let (program, mut diags) = ilang_check::resolve_parsed(&expanded_graph, &expanded.parsed);
    diags.extend(expanded.diagnostics);
    let graph = &expanded_graph;
    if diags.iter().any(Diagnostic::is_error) {
        return Err(problems(graph, &diags));
    }
    let _ = program.expect("resolved permission report");
    // Permission reports cover every module of the packages the program uses,
    // including modules that no root import reaches.
    let (scan_parsed, _) = ilang_check::parse_all(graph);
    let (scan_program, _) = ilang_check::resolve_parsed(graph, &scan_parsed);
    let program = scan_program.expect("resolved permission report");
    let root = graph
        .root
        .ok_or_else(|| anyhow!("the package could not be read"))?;
    let root_dir = graph.packages[root].dir.clone().unwrap_or_default();
    // The packages that the program uses without the tests.
    let mut used = HashSet::from([root]);
    let mut stack = vec![root];
    while let Some(p) = stack.pop() {
        for (_, d) in &graph.packages[p].dependencies {
            if let Some(d) = *d
                && used.insert(d)
            {
                stack.push(d);
            }
        }
    }
    let key = |id: PackageId| -> String {
        let p = &graph.packages[id];
        match (&p.location, &p.dir) {
            _ if id == root => String::new(),
            (Some(l), _) => format!("{}@{}", l.location, l.version.major),
            (None, Some(dir)) => format!("path {}", dir.display()),
            (None, None) => format!("package {}", p.name),
        }
    };
    let mut out = Report::default();
    // The language (the built-in package and the standard library `i`) is
    // not listed: the host services of a library module are shown for the
    // packages whose modules import it.
    for (id, p) in graph.packages.iter().enumerate() {
        if graph.is_language(id) {
            continue;
        }
        let shown = match (&p.location, &p.dir) {
            _ if id == root => format!("{} (this package)", p.name),
            (Some(l), _) => format!("{} {}", l.location, l.version),
            (None, Some(dir)) => format!("{} (path {})", p.name, relative(&root_dir, dir)),
            (None, None) => p.name.clone(),
        };
        out.packages.insert(
            key(id),
            PackageReport {
                shown,
                dev: !used.contains(&id),
                hostcall: package_hostcall(p),
                permissions: BTreeMap::new(),
            },
        );
    }
    let mut add = |package: PackageId, what: String, at: String| {
        if let Some(r) = out.packages.get_mut(&key(package)) {
            r.permissions.entry(what).or_default().insert(at);
        }
    };
    let service = |host: &hir::Host| -> String {
        if host.is_async {
            format!("host service \"{}\" (async)", host.namespace)
        } else {
            format!("host service \"{}\"", host.namespace)
        }
    };
    for t in &program.types {
        if let Some(host) = &t.host {
            let m = program.module(t.module);
            add(m.package, service(host), format!("{}.{}", m.path, t.name));
        }
    }
    for m in &program.modules {
        if graph.is_language(m.package) {
            continue;
        }
        for t in library_hosts(&program, graph, m) {
            let def = program.ty(t);
            let Some(host) = &def.host else { continue };
            let from = program.module(def.module);
            let at = format!("{} imports {}.{}", m.path, from.path, def.name);
            add(m.package, service(host), at);
        }
        for d in &m.defs {
            if let DefKind::External {
                module, function, ..
            } = &d.kind
            {
                let what = format!("external \"{module}\" \"{function}\"");
                add(m.package, what, format!("{}.{}", m.path, d.name));
            }
        }
    }
    Ok(out)
}

/// The host services of the library `i` that the module `m`
/// imports. The standard service is declared in `i/io`, so a package whose
/// module imports `i/io` can print as if it declared the service itself.
fn library_hosts<'a>(
    program: &'a hir::Program,
    graph: &'a PackageGraph,
    m: &'a hir::Module,
) -> impl Iterator<Item = hir::TypeId> + 'a {
    m.imports
        .iter()
        .map(|&i| program.module(i))
        .filter(move |i| graph.is_language(i.package))
        .flat_map(|i| i.types.iter().copied())
        .filter(|&t| program.ty(t).host.is_some())
}

fn deps(project: &Path, target: Option<ilang_wasm::Target>) -> Result<ExitCode> {
    let (mut graph, diags) = load(project, true);
    if diags.iter().any(Diagnostic::is_error) || graph.root.is_none() {
        return Err(problems(&graph, &diags));
    }
    let r = report(&graph)?;
    if target.is_none() {
        for p in r.packages.values() {
            outln!("{}{}", p.shown, if p.dev { " (dev)" } else { "" });
            if p.hostcall {
                outln!("  hostcall");
            }
            if p.permissions.is_empty() {
                outln!("  no host services and no external functions");
            }
            for (what, at) in &p.permissions {
                let at: Vec<&str> = at.iter().map(String::as_str).collect();
                outln!("  {what} ({})", at.join(", "));
            }
        }
    }
    let target = target.unwrap_or(ilang_wasm::Target::Native);
    let expanded = ilang_macro::project::check(&mut graph);
    let checked = ilang_check::Checked {
        program: expanded.program,
        types: expanded.types,
        diags: expanded.diags,
    };
    if checked.diags.iter().any(Diagnostic::is_error) {
        return Err(problems(&graph, &checked.diags));
    }
    let p = checked.program.as_ref().expect("checked program");
    let t = checked.types.as_ref().expect("checked types");
    let mut stubs: Vec<_> = ilang_check::platform::stubs(p, t, target.platform())
        .into_iter()
        .collect();
    stubs.sort_by_key(|(entry, _)| {
        (
            p.module(entry.module).path.clone(),
            p.def(*entry).name.clone(),
        )
    });
    for (entry, stub) in stubs {
        let stub = stub.map_err(|ds| problems(&graph, &ds))?;
        outln!(
            "entry {}.{} ({}, {})",
            p.module(entry.module).path,
            p.def(entry).name,
            stub.target.name(),
            if stub.is_async { "async" } else { "sync" }
        );
        for &h in &stub.hosts {
            outln!("  host {}.{}", p.module(p.ty(h).module).path, p.ty(h).name);
        }
        if stub.requests() {
            outln!("  request root: Root, Owner, Await");
        }
        if stub.tasks {
            outln!("  enter i/task.run");
        }
    }
    Ok(ExitCode::SUCCESS)
}

/// Prints each permission of `after` that `before` does not have, for the
/// same package (any version of one major version of a location).
fn print_new_permissions(before: &Report, after: &Report) {
    for (key, p) in &after.packages {
        let old = before.packages.get(key);
        if p.hostcall && !old.is_some_and(|o| o.hostcall) {
            outln!("new permission: {} can use hostcall", p.shown);
        }
        for (what, at) in &p.permissions {
            if old.is_some_and(|o| o.permissions.contains_key(what)) {
                continue;
            }
            let at: Vec<&str> = at.iter().map(String::as_str).collect();
            outln!(
                "new permission: {} can use {what} ({})",
                p.shown,
                at.join(", ")
            );
        }
    }
}

/// Whether the package enables hostcall. The library `i` and the built-in
/// package are already on; they are not listed by `i deps`.
fn package_hostcall(p: &ilang_package::Package) -> bool {
    p.hostcall
}

/// Whether the manifest text has `hostcall = true` at its top level.
fn text_hostcall(doc: &DocumentMut) -> bool {
    doc.get("hostcall").and_then(Item::as_bool) == Some(true)
}

/// The packages of the program in `project` (without its tests) whose
/// manifest enables hostcall, in the order of the `i deps` report, by key:
/// `<this package>` for the root, `location@major`, or `path <dir>` (relative
/// to the root). The library `i` is not listed.
pub fn hostcall_packages(project: &Path, offline: bool) -> Vec<String> {
    let (graph, _) = ilang_package::load_with(
        project,
        &LoadOptions {
            tests: false,
            offline,
            write_lock: false,
            ..LoadOptions::from_env()
        },
    );
    let Some(root) = graph.root else {
        return Vec::new();
    };
    let root_dir = graph.packages[root].dir.clone().unwrap_or_default();
    let mut keys = BTreeMap::new();
    for (id, p) in graph.packages.iter().enumerate() {
        if graph.is_language(id) || !package_hostcall(p) {
            continue;
        }
        // Sorted as the report is: the root (empty key) first.
        let (order, shown) = match (&p.location, &p.dir) {
            _ if id == root => (String::new(), "<this package>".to_string()),
            (Some(l), _) => {
                let k = format!("{}@{}", l.location, l.version.major);
                (k.clone(), k)
            }
            (None, Some(dir)) => (
                format!("path {}", dir.display()),
                format!("path {}", relative(&root_dir, dir)),
            ),
            (None, None) => continue,
        };
        keys.insert(order, shown);
    }
    keys.into_values().collect()
}

// ---- i publish ----

/// Runs git in `dir`; a failure is an error with what git printed.
fn git_in(dir: &Path, args: &[&str]) -> Result<String> {
    let out = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .stdin(Stdio::null())
        .output()
        .context("`git` could not be run")?;
    if !out.status.success() {
        bail!(
            "`git {}` failed: {}",
            args.join(" "),
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim_end().to_string())
}

/// Fails unless the git working tree of `dir` is clean.
fn check_clean(dir: &Path) -> Result<()> {
    let status = git_in(dir, &["status", "--porcelain", "--untracked-files=all"])?;
    if !status.is_empty() {
        bail!(
            "the git working tree is not clean; commit these files first:\n{}",
            status
        );
    }
    Ok(())
}

/// Where the package of `project` is in the tree of `revision`: its
/// directory in the repository (`--show-prefix`, without the last `/`) when
/// `revision` has that directory, and otherwise `""`, the root, as in a tag
/// of a package in a directory, which is on a commit of its subtree only.
fn package_dir_at(project: &Path, revision: &str) -> Result<String> {
    let prefix = git_in(project, &["rev-parse", "--show-prefix"])?;
    let prefix = prefix.trim_end_matches('/');
    if prefix.is_empty() {
        return Ok(String::new());
    }
    let kind = git_in(
        project,
        &["cat-file", "-t", &format!("{revision}:{prefix}")],
    );
    Ok(match kind {
        Ok(k) if k == "tree" => prefix.to_string(),
        _ => String::new(),
    })
}

/// Check the committed package tree, never the destinations of its links.
fn check_source_links_at(project: &Path, revision: &str) -> Result<()> {
    let prefix = package_dir_at(project, revision)?;
    let tree = if prefix.is_empty() {
        revision.to_owned()
    } else {
        format!("{revision}:{prefix}")
    };
    let listing = git_in(project, &["ls-tree", "--full-tree", "-r", "-z", &tree])?;
    let files = listing
        .split('\0')
        .filter_map(|entry| entry.split_once('\t'))
        .filter(|(metadata, _)| metadata.starts_with("120000 "))
        .map(|(_, path)| ilang_package::lock::PackageFile {
            path: path.into(),
            kind: ilang_package::lock::FileKind::Symlink,
            bytes: Vec::new(),
        })
        .collect::<Vec<_>>();
    ilang_package::git::check_source_links(&files).map_err(|e| anyhow!(e.message))
}

fn publish(project: &Path, version: &str, dry_run: bool) -> Result<ExitCode> {
    let version = parse_version(version.strip_prefix('v').unwrap_or(version))
        .ok_or_else(|| anyhow!("`{version}` is not a version `major.minor.patch`"))?;
    let project = &project
        .canonicalize()
        .with_context(|| format!("there is no directory `{}`", project.display()))?;

    // 1. The working tree is clean.
    // This is git's own option name, not a name of this project.
    git_in(project, &["rev-parse", "--verify", "--quiet", "HEAD"])
        .context("the package must be in a git repository with a commit")?;
    check_clean(project)?;
    outln!("ok: the git working tree is clean");
    check_source_links_at(project, "HEAD")?;

    // 2. `i check` and `i test` pass.
    check_and_test(project)?;
    // Checking may have written `i.lock`.
    check_clean(project).context("`i.lock` was changed by the check")?;

    // 3. The version is newer than every tag of this package: `vX.Y.Z` at
    // the top of the repository, `<dir>-vX.Y.Z` in a directory of it.
    let prefix = publish_tag_prefix(project)?;
    let tags: Vec<Version> = git_in(project, &["tag", "--list", &format!("{prefix}v*")])?
        .lines()
        .filter_map(|t| {
            t.strip_prefix(prefix.as_str())
                .and_then(|t| t.strip_prefix('v'))
                .and_then(parse_version)
        })
        .collect();
    let previous = tags.iter().copied().max();
    if let Some(p) = previous
        && version <= p
    {
        bail!(
            "the version {version} must be newer than every tag {prefix}v*; the newest is {prefix}v{p}"
        );
    }
    println!("ok: {version} is newer than every tag {prefix}v*");

    // 4. The public interface, compared with the newest tag.
    let now = interface_of(project, false)?
        .map_err(|e| e.context("the interface of the package could not be worked out"))?;
    match previous {
        None => println!("ok: there is no earlier version to compare with"),
        Some(p) => {
            let tag = format!("{prefix}v{p}");
            compare_with(project, &tag, p, version, &now)?;
            print_new_hostcall_since(project, &tag)?;
        }
    }

    // 5. The tag. A package at the top of the repository tags `HEAD`. A
    // package in a directory tags a commit of its subtree only, with no
    // parent, so that getting the tag gets the package and nothing else of
    // the repository or its history.
    let tag = format!("{prefix}v{version}");
    if dry_run {
        outln!("dry run: every check passed; the tag {tag} was not made");
        return Ok(ExitCode::SUCCESS);
    }
    let target = if prefix.is_empty() {
        "HEAD".to_string()
    } else {
        let dir = git_in(project, &["rev-parse", "--show-prefix"])?;
        let dir = dir.trim_end_matches('/');
        let tree = git_in(project, &["rev-parse", &format!("HEAD:{dir}")])?;
        let message = format!("{} {version}", prefix.trim_end_matches('-'));
        git_in(project, &["commit-tree", &tree, "-m", &message])?
    };
    git_in(project, &["tag", &tag, &target])?;
    let remotes = git_in(project, &["remote"])?;
    let remote = if remotes.lines().any(|r| r == "origin") || remotes.is_empty() {
        "origin"
    } else {
        remotes.lines().next().unwrap_or("origin")
    };
    outln!("made the tag {tag}; nothing was pushed. To publish it:");
    outln!("  git push {remote} {tag}");
    Ok(ExitCode::SUCCESS)
}

/// Prints `new permission: <name> can use hostcall` when the package turns the
/// switch on since `tag`. Turning it off, or keeping it, prints nothing.
fn print_new_hostcall_since(project: &Path, tag: &str) -> Result<()> {
    let manifest: DocumentMut = std::fs::read_to_string(project.join("i.toml"))?.parse()?;
    if !text_hostcall(&manifest) {
        return Ok(());
    }
    let prefix = package_dir_at(project, tag)?;
    let top = PathBuf::from(git_in(project, &["rev-parse", "--show-toplevel"])?);
    let at = if prefix.is_empty() {
        format!("{tag}:i.toml")
    } else {
        format!("{tag}:{prefix}/i.toml")
    };
    let before = git_in(&top, &["show", &at])
        .ok()
        .and_then(|text| text.parse::<DocumentMut>().ok())
        .is_some_and(|doc| text_hostcall(&doc));
    if !before {
        let name = manifest.get("name").and_then(Item::as_str).unwrap_or("?");
        outln!("new permission: {name} can use hostcall");
    }
    Ok(())
}

/// Builds the package with its tests and runs them, as `i test` does.
fn check_and_test(project: &Path) -> Result<()> {
    let manifest: toml_edit::DocumentMut =
        std::fs::read_to_string(project.join("i.toml"))?.parse()?;
    let collection = ilang_cli::test_collection(&manifest)
        .map_err(|e| anyhow!("{e}").context("the package's i.toml is not valid"))?;
    let options = ilang_cli::BuildOptions {
        tests: true,
        opt: ilang_cli::Level::O0,
        offline: false,
        target: Default::default(),
    };
    let (built, entries) = ilang_cli::build_tests(project, options, collection.as_deref())
        .map_err(|e| anyhow!("{e}").context("the package does not check"))?;
    if let Some(message) = ilang_cli::duplicate_test_name(&entries) {
        bail!("{message}");
    }
    let program = built.host_program()?;
    let focused = entries
        .iter()
        .any(|e| e.data.iter().any(|(k, v)| k == "mode" && v == "only"));
    let mut failed = Vec::new();
    let mut count = 0;
    for entry in entries {
        let get = |key: &str| {
            entry
                .data
                .iter()
                .find(|(k, _)| k == key)
                .map(|(_, v)| v.as_str())
        };
        let mode = get("mode").unwrap_or("test");
        if mode == "skip" || (focused && mode != "only") {
            continue;
        }
        count += 1;
        let name = format!(
            "{}.{}",
            entry.module,
            get("name").unwrap_or(&entry.target.path)
        );
        let index = entry
            .handle
            .rsplit(':')
            .next()
            .expect("collection handle index");
        let result =
            ilang_cli::run_test_with(&program, &format!("i.tool.{index}"), built.host_options());
        let passed = match &result {
            ilang_host::TestResult::Passed => mode != "fails",
            ilang_host::TestResult::Stopped(_) => mode == "fails",
            ilang_host::TestResult::Failed(_) => false,
        };
        if !passed {
            failed.push(format!("FAIL {name}\n  {result:?}"));
        }
    }
    if !failed.is_empty() {
        bail!(
            "{}\n{} of {count} tests failed",
            failed.join("\n"),
            failed.len()
        );
    }
    outln!(
        "ok: the package checks, and its {count} test{} passed",
        if count == 1 { "" } else { "s" }
    );
    Ok(())
}

/// The prefix of the version tags of the package in `project`, from where
/// it is in its git repository: `""` at the top, and otherwise the directory
/// with `/` as `-` and a `-` after it (`stdlib-`, `tools-text-`), as
/// [`ilang_package::git::tag_prefix`] gives it for a location `//dir`.
fn publish_tag_prefix(project: &Path) -> Result<String> {
    let dir = git_in(project, &["rev-parse", "--show-prefix"])?;
    let dir = dir.trim_end_matches('/');
    Ok(ilang_package::git::tag_prefix(
        (!dir.is_empty()).then_some(dir),
    ))
}

/// Compares the interface `now` with the one of the tag `tag` (the version
/// `previous`), and fails when `version` is not a big enough step for the
/// changes.
fn compare_with(
    project: &Path,
    tag: &str,
    previous: Version,
    version: Version,
    now: &Interface,
) -> Result<()> {
    let (needed, why) = match earlier_interface(project, tag)? {
        None => {
            outln!("ok: {tag} has no package here, so there is nothing to compare with");
            return Ok(());
        }
        Some(Err(e)) => {
            outln!("the interface of {tag} could not be worked out: {e:#}");
            (
                Step::Major,
                "the interface of the earlier version is not known",
            )
        }
        Some(Ok(old)) => {
            let diff = Diff::new(&old, now)?;
            diff.print(tag);
            diff.version_step()
        }
    };
    check_step(tag, previous, version, needed, why)
}

/// Fails when `version` is not a big enough step from `previous` (the
/// version of `since`) for changes that need a `needed` step, for the
/// reason `why`.
fn check_step(
    since: &str,
    previous: Version,
    version: Version,
    needed: Step,
    why: &str,
) -> Result<()> {
    let step = if version.major > previous.major {
        Step::Major
    } else if version.minor > previous.minor {
        Step::Minor
    } else {
        Step::Patch
    };
    if step < needed {
        bail!(
            "{why} since {since}, so the version must be a new {} version, at least {}; {version} is a {} version",
            needed.name(),
            needed.least(previous),
            step.name()
        );
    }
    outln!(
        "ok: {why} since {since}, and {version} is a new {} version",
        step.name()
    );
    Ok(())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Step {
    Patch,
    Minor,
    Major,
}

impl Step {
    fn name(self) -> &'static str {
        match self {
            Step::Patch => "patch",
            Step::Minor => "minor",
            Step::Major => "major",
        }
    }

    /// The first version after `previous` that is a step this big.
    fn least(self, previous: Version) -> Version {
        match self {
            Step::Major => Version {
                major: previous.major + 1,
                minor: 0,
                patch: 0,
            },
            Step::Minor => Version {
                major: previous.major,
                minor: previous.minor + 1,
                patch: 0,
            },
            Step::Patch => Version {
                patch: previous.patch + 1,
                ..previous
            },
        }
    }
}

/// The interface of the package at `tag`: its files are written from
/// `git archive` into a temporary directory and checked there. `None` when
/// the package was not in the repository at that tag.
fn earlier_interface(project: &Path, tag: &str) -> Result<Option<Result<Interface>>> {
    let top = PathBuf::from(git_in(project, &["rev-parse", "--show-toplevel"])?);
    // The package is in its directory of the tag, or at the root of a tag
    // on a commit of its subtree. Its `i.toml` must be there either way.
    let prefix = package_dir_at(project, tag)?;
    let prefix = prefix.as_str();
    let toml = if prefix.is_empty() {
        format!("{tag}:i.toml")
    } else {
        format!("{tag}:{prefix}/i.toml")
    };
    if git_in(&top, &["cat-file", "-e", &toml]).is_err() {
        let dir = git_in(project, &["rev-parse", "--show-prefix"])?;
        let dir = dir.trim_end_matches('/');
        if !dir.is_empty() && prefix.is_empty() {
            // A tag of this package that is neither a commit with its
            // directory nor a commit of its subtree.
            bail!(
                "the tag {tag} has no directory `{dir}`, and no `i.toml` at its root, so it is not a version of this package"
            );
        }
        return Ok(None);
    }
    if let Err(error) = check_source_links_at(project, tag) {
        // A major release can repair an old invalid package, but comparison
        // must not read anything outside that old committed tree.
        return Ok(Some(Err(error)));
    }
    let tmp = tempfile::tempdir().context("a temporary directory could not be made")?;
    let archive = Command::new("git")
        .arg("-C")
        .arg(&top)
        .args(["archive", "--format=tar", tag])
        .stdin(Stdio::null())
        .output()
        .context("`git archive` could not be run")?;
    if !archive.status.success() {
        bail!(
            "`git archive {tag}` failed: {}",
            String::from_utf8_lossy(&archive.stderr).trim()
        );
    }
    let mut tar = Command::new("tar")
        .arg("-x")
        .arg("-C")
        .arg(tmp.path())
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .context("`tar` could not be run")?;
    {
        use std::io::Write as _;
        let mut stdin = tar.stdin.take().expect("piped");
        stdin
            .write_all(&archive.stdout)
            .with_context(|| format!("the files of {tag} could not be given to `tar`"))?;
    }
    let out = tar.wait_with_output()?;
    if !out.status.success() {
        bail!(
            "the files of {tag} could not be written: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    let dir = tmp.path().join(prefix);
    let (graph, mut diags) = ilang_package::load_with(
        &dir,
        &LoadOptions {
            tests: false,
            write_lock: false,
            ..LoadOptions::from_env()
        },
    );
    diags.extend(ilang_check::check(&graph).diags);
    let errors: Vec<_> = diags.iter().filter(|d| d.is_error()).collect();
    if !errors.is_empty()
        && errors.iter().all(|d| {
            d.source
                .is_some_and(|s| ilang_syntax::old_syntax_marks(&graph.sources.get(s).text))
        })
    {
        outln!(
            "the interface of `{tag}` is in the syntax from before {} (A3) and cannot be compared; check the interface by hand",
            env!("CARGO_PKG_VERSION")
        );
        return Ok(None);
    }
    Ok(Some(interface_of(&dir, false)?))
}

// ---- i interface ----

/// The form of an interface file. A file of another form is not read: it
/// is refused with its form, never compared as a change. Raise it when what
/// an entry holds changes, such as the fingerprint of a macro.
const INTERFACE_FORMAT: u32 = 1;

/// An interface file: the interface of a package at a version, with the
/// facts that the comparison of `i publish` uses, so that a later version is
/// compared with it as with an earlier tag.
#[derive(serde::Serialize, serde::Deserialize)]
struct InterfaceFile {
    format: u32,
    /// The version of `i` that wrote the file.
    compiler: String,
    package: String,
    version: String,
    entries: BTreeMap<String, SavedEntry>,
}

/// An [`Entry`] in a file. A named type is written as `builtin:Name` or
/// `nominal:<canonical name>`.
#[derive(serde::Serialize, serde::Deserialize)]
struct SavedEntry {
    shown: String,
    canonical: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    stability: Option<Mark>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    scheme: Option<SavedScheme>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    alias: Option<serde_json::Value>,
}

#[derive(serde::Serialize, serde::Deserialize)]
struct SavedScheme {
    import: String,
    scheme: serde_json::Value,
}

/// `i interface`: writes the interface of the package, or compares the
/// package with an interface file.
fn interface(
    project: &Path,
    version: Option<&str>,
    against: Option<&Path>,
    output: Option<&Path>,
) -> Result<ExitCode> {
    let version = version.map(read_version).transpose()?;
    let manifest: DocumentMut = std::fs::read_to_string(project.join("i.toml"))
        .with_context(|| format!("there is no package in `{}`", project.display()))?
        .parse()?;
    let name = manifest
        .get("name")
        .and_then(Item::as_str)
        .ok_or_else(|| anyhow!("the package has no name in its i.toml"))?
        .to_string();
    let now = interface_of(project, false)?
        .map_err(|e| e.context("the interface of the package could not be worked out"))?;
    let Some(file) = against else {
        let version = version.ok_or_else(|| anyhow!("give the version with --version"))?;
        let text = interface_text(&name, version, &now)?;
        match output {
            Some(path) => {
                std::fs::write(path, text)
                    .with_context(|| format!("`{}` could not be written", path.display()))?;
                outln!(
                    "wrote the interface of {name} {version} to {}",
                    path.display()
                );
            }
            None => outln!("{}", text.trim_end()),
        }
        return Ok(ExitCode::SUCCESS);
    };
    let (saved, previous, old) = read_interface(file)?;
    if saved != name {
        bail!(
            "`{}` is the interface of the package {saved}, not of {name}",
            file.display()
        );
    }
    let since = previous.to_string();
    let diff = Diff::new(&old, &now)?;
    diff.print(&since);
    let (needed, why) = diff.version_step();
    match version {
        Some(version) if version <= previous => {
            bail!("the version {version} must be newer than {previous}, the version of the file")
        }
        Some(version) => check_step(&since, previous, version, needed, why)?,
        None if needed == Step::Patch => outln!(
            "{why} since {since}, so a new patch version is enough: {}",
            needed.least(previous)
        ),
        None => outln!(
            "{why} since {since}, so the next version must be a new {} version, at least {}",
            needed.name(),
            needed.least(previous)
        ),
    }
    Ok(ExitCode::SUCCESS)
}

fn read_version(text: &str) -> Result<Version> {
    parse_version(text.strip_prefix('v').unwrap_or(text))
        .ok_or_else(|| anyhow!("`{text}` is not a version `major.minor.patch`"))
}

/// The name of a named type in an interface file.
fn saved_type_name(t: TypeRef, names: &[String]) -> String {
    match t {
        TypeRef::Builtin(b) => format!("builtin:{}", b.name()),
        TypeRef::Custom(id) => format!("nominal:{}", names[id.0 as usize]),
    }
}

/// The interface file of the package `name` at `version`.
fn interface_text(name: &str, version: Version, interface: &Interface) -> Result<String> {
    let wire = |text: String| -> Result<serde_json::Value> {
        serde_json::from_str(&text).context("internal compiler error: a type is not JSON")
    };
    let mut entries = BTreeMap::new();
    for (key, entry) in interface {
        let scheme = match &entry.scheme {
            Some((scheme, names, import)) => Some(SavedScheme {
                import: import.clone(),
                scheme: wire(scheme.text_with(&mut |t| saved_type_name(t, names)))?,
            }),
            None => None,
        };
        let alias = match &entry.alias {
            Some((alias, names)) => {
                Some(wire(alias.text_with(&mut |t| saved_type_name(t, names)))?)
            }
            None => None,
        };
        entries.insert(
            key.clone(),
            SavedEntry {
                shown: entry.shown.clone(),
                canonical: entry.canonical.clone(),
                stability: entry.stability.clone(),
                scheme,
                alias,
            },
        );
    }
    let file = InterfaceFile {
        format: INTERFACE_FORMAT,
        compiler: env!("CARGO_PKG_VERSION").to_string(),
        package: name.to_string(),
        version: version.to_string(),
        entries,
    };
    Ok(serde_json::to_string_pretty(&file)? + "\n")
}

/// Reads an interface file: the package, its version, and its interface.
/// The types of the interface are read together, so that a type variable
/// that several exports share is one variable again.
fn read_interface(path: &Path) -> Result<(String, Version, Interface)> {
    let text = std::fs::read_to_string(path)
        .with_context(|| format!("`{}` could not be read", path.display()))?;
    let bad = || {
        format!(
            "`{}` is not an interface file of `i interface`",
            path.display()
        )
    };
    let file: InterfaceFile = serde_json::from_str(&text).with_context(bad)?;
    if file.format != INTERFACE_FORMAT {
        bail!(
            "`{}` is an interface file of the form {}; this `i` reads the form {INTERFACE_FORMAT}",
            path.display(),
            file.format
        );
    }
    let version = read_version(&file.version).with_context(bad)?;
    let mut names: Vec<String> = Vec::new();
    let mut ids: BTreeMap<String, hir::TypeId> = BTreeMap::new();
    let mut type_ref = |text: &str| -> Option<TypeRef> {
        if let Some(name) = text.strip_prefix("builtin:") {
            return hir::BuiltinType::ALL
                .into_iter()
                .find(|b| b.name() == name)
                .map(TypeRef::Builtin);
        }
        let name = text.strip_prefix("nominal:")?;
        let id = *ids.entry(name.to_string()).or_insert_with(|| {
            names.push(name.to_string());
            hir::TypeId(names.len() as u32 - 1)
        });
        Some(TypeRef::Custom(id))
    };
    let mut schemes = ilang_check::types::SchemeEnvironment::default();
    let mut read = Vec::new();
    for (key, saved) in file.entries {
        let scheme = match &saved.scheme {
            Some(s) => Some((
                schemes
                    .read(&s.scheme.to_string(), &mut type_ref)
                    .map_err(|e| anyhow!("{e}"))
                    .with_context(|| format!("the type of {key} could not be read"))
                    .with_context(bad)?,
                s.import.clone(),
            )),
            None => None,
        };
        let alias = match &saved.alias {
            Some(a) => Some(
                ilang_check::types::AliasArtifact::from_text(&a.to_string(), &mut type_ref)
                    .map_err(|e| anyhow!("{e}"))
                    .with_context(|| format!("the alias {key} could not be read"))
                    .with_context(bad)?,
            ),
            None => None,
        };
        read.push((key, saved, scheme, alias));
    }
    let names = std::sync::Arc::new(names);
    let interface = read
        .into_iter()
        .map(|(key, saved, scheme, alias)| {
            let entry = Entry {
                shown: saved.shown,
                canonical: saved.canonical,
                alias: alias.map(|a| (a, names.clone())),
                scheme: scheme.map(|(s, import)| (s, names.clone(), import)),
                stability: saved.stability,
            };
            (key, entry)
        })
        .collect();
    Ok((file.package, version, interface))
}

// ---- Stability marks ----

/// A stability mark, written in the documentation of a module (`////`) or
/// of an item (`///`) as
/// `Stability: stable. Since: 1.0.0.` or
/// `Stability: experimental. Since: 1.0.0. Tracking: docs/design/x.md#part.`
/// (the stability policy of `docs/design/std-v3.md`). Where marks must be is
/// checked by the standard library's own check; here they are only read.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
struct Mark {
    level: Level,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    since: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    tracking: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
enum Level {
    Stable,
    Experimental,
}

/// The mark in the lines `doc` of a documentation comment, if it has one.
fn mark_in(doc: &[String], whose: &str) -> Result<Option<Mark>> {
    let mut marks = doc
        .iter()
        .map(|line| line.trim())
        .filter(|line| line.starts_with("Stability:"));
    let Some(line) = marks.next() else {
        return Ok(None);
    };
    if marks.next().is_some() {
        bail!("{whose} has more than one stability mark");
    }
    read_mark(line).map(Some).ok_or_else(|| {
        anyhow!(
            "the stability mark of {whose} is not `Stability: stable.` or `Stability: experimental.`, with `Since: X.Y.Z.` and `Tracking: path.` after it: `{line}`"
        )
    })
}

fn read_mark(line: &str) -> Option<Mark> {
    let mut words = line.strip_prefix("Stability:")?.split_whitespace();
    let level = match words.next()? {
        "stable." => Level::Stable,
        "experimental." => Level::Experimental,
        _ => return None,
    };
    let mut mark = Mark {
        level,
        since: None,
        tracking: None,
    };
    while let Some(key) = words.next() {
        let value = words.next()?.strip_suffix('.')?.to_string();
        let place = match key {
            "Since:" => &mut mark.since,
            "Tracking:" => &mut mark.tracking,
            _ => return None,
        };
        if place.replace(value).is_some() {
            return None;
        }
    }
    Some(mark)
}

/// The name that a top-level item defines, if it defines one by its name.
fn item_name(item: &ilang_syntax::ast::Item) -> Option<&str> {
    use ilang_syntax::ast::{ItemKind, PatternKind};
    match &item.kind {
        ItemKind::TypeDef(t) => Some(t.name.name.as_str()),
        ItemKind::Bind(b) => match &b.pattern.kind {
            PatternKind::Var(name) => Some(name.as_str()),
            PatternKind::Typed { binder, .. } => Some(binder.name.as_str()),
            _ => None,
        },
        ItemKind::Decl { name, .. } => Some(name.name.as_str()),
        ItemKind::Macro { .. } => None,
    }
}

/// Gives each export of `out` its stability mark: the mark of its item, or
/// else the mark of its module.
fn stability_marks(
    graph: &PackageGraph,
    parsed_modules: &[ilang_check::Parsed],
    out: &mut Interface,
) -> Result<()> {
    let mut modules = BTreeMap::new();
    for parsed in parsed_modules {
        if Some(parsed.package) != graph.root || parsed.kind != ModuleKind::Src {
            continue;
        }
        let path = inner_path(&parsed.path);
        let module = mark_in(&parsed.ast.doc, &format!("the module {}", parsed.path))?;
        let mut items = BTreeMap::new();
        for item in &parsed.ast.items {
            if let Some(name) = item_name(item)
                && let Some(mark) = mark_in(&item.doc, &format!("{path}.{name}"))?
            {
                items.insert(name, mark);
            }
        }
        modules.insert(path, (module, items));
    }
    for (key, entry) in out.iter_mut() {
        let Some((kind, item)) = key.split_once(' ') else {
            continue;
        };
        if !matches!(kind, "value" | "type" | "constructors" | "macro") {
            continue;
        }
        let Some((path, name)) = item.rsplit_once('.') else {
            continue;
        };
        if let Some((module, items)) = modules.get(path) {
            entry.stability = items.get(name).or(module.as_ref()).cloned();
        }
    }
    Ok(())
}

// ---- The public interface ----

/// One part of the public interface: how it is shown, and its canonical
/// form, which is what is compared. In the canonical form each custom type
/// is named by what it is (`ilang_check::identity`), whatever the module
/// that uses it calls it: its package (this package; the library `i`;
/// `location@major` for a package with a location, so that a new major
/// version of a dependency is another type; `path dir` for a path
/// dependency), its module in that package, and its name. Type variables
/// are named by the order they first come in.
#[derive(Clone, Debug)]
struct Entry {
    shown: String,
    canonical: String,
    alias: Option<(
        ilang_check::types::AliasArtifact,
        std::sync::Arc<Vec<String>>,
    )>,
    scheme: Option<(
        ilang_check::types::SchemeArtifact,
        std::sync::Arc<Vec<String>>,
        String,
    )>,
    /// The stability mark of an export: its own, or the one of its
    /// module. What the host must give is no export and has none.
    stability: Option<Mark>,
}

impl Entry {
    fn stable(&self) -> bool {
        self.stability
            .as_ref()
            .is_some_and(|mark| mark.level == Level::Stable)
    }
}

/// The public interface of the `src/` modules of a package: for each
/// exported value its type, with the import of an external declaration;
/// for each exported type its parameters and host namespace (or
/// its alias); and for each type exported with its constructors, and each
/// exported host service type, the constructors with their fields.
/// The keys are `value m.x`, `type m.T`, and `constructors m.T`, where `m`
/// is the module path without the package name, which only the package
/// itself uses.
///
/// What the host must give is part of it too, exported or not, since an
/// exported function may use it: each external function, as
/// `external "module" "function"` with its type, and each host service
/// that it declares or imports from a library module, such as `Io`
/// of `i/io`, as `host "namespace"` with the fields of its constructor.
type Interface = BTreeMap<String, Entry>;

/// An unrestricted transformer can inspect syntax and call compile-time code.
/// Its ordinary function type cannot prove client compatibility. Fingerprint
/// the defining module and import closure, including module initializers:
/// the code that compile time can run. Each module is put in by
/// [`macro_syntax`], so that a change no client can see is no change.
/// The syntax of a module that decides what a macro expands to: its tree,
/// written in the Lisp surface, with no comment, no documentation and no
/// position. Two sources that differ only in comments, documentation or
/// layout give the same text.
fn macro_syntax(ast: &ilang_syntax::ast::Module) -> String {
    let mut ast = ast.clone();
    ast.doc.clear();
    for item in &mut ast.items {
        item.doc.clear();
    }
    ilang_syntax::deep::deep(|| ilang_syntax::rows::to_lisp(&ast))
}

fn macro_contracts(
    graph: &PackageGraph,
    parsed_modules: &[ilang_check::Parsed],
    out: &mut Interface,
) -> Result<()> {
    for parsed in parsed_modules {
        if Some(parsed.package) != graph.root || parsed.kind != ModuleKind::Src {
            continue;
        }
        let lisp = graph.sources.get(parsed.source).display.ends_with(".is");
        let definitions = ilang_syntax::lisp::expansion::definitions(&parsed.ast, lisp)
            .map_err(|_| anyhow!("invalid macro interface"))?;
        let closure = ilang_macro::prepare::import_closure(graph, parsed_modules, parsed.source)
            .map_err(|ds| problems(graph, &ds))?;
        let files = closure
            .iter()
            .map(|module| {
                let identity = ilang_check::identity::package_identity(graph, module.package);
                ilang_package::lock::PackageFile {
                    path: format!("{identity:?}/{}", inner_path(&module.path)),
                    kind: ilang_package::lock::FileKind::Regular,
                    bytes: macro_syntax(&module.ast).into_bytes(),
                }
            })
            .collect::<Vec<_>>();
        let hash = ilang_package::lock::hash(&files);
        for definition in definitions {
            if !parsed
                .ast
                .exports
                .iter()
                .any(|e| e.name.name == definition.name)
            {
                continue;
            }
            let kind = if definition.signature.is_some() {
                "typed"
            } else {
                "syntax"
            };
            let shapes = if definition.variants.is_empty() {
                vec![definition.labels]
            } else {
                definition.variants.into_iter().map(|v| v.labels).collect()
            };
            let contract = format!("{kind} {shapes:?} {hash}");
            out.insert(
                format!("macro {}.{}", inner_path(&parsed.path), definition.name),
                Entry {
                    stability: None,
                    shown: contract.clone(),
                    canonical: contract,
                    alias: None,
                    scheme: None,
                },
            );
        }
    }
    Ok(())
}

/// The interface of the package in `dir`, checked without its tests. The
/// outer error is a problem of the tool; the inner one says that the
/// package does not check.
fn interface_of(dir: &Path, write_lock: bool) -> Result<Result<Interface>> {
    let (mut graph, mut diags) = ilang_package::load_with(
        dir,
        &LoadOptions {
            tests: false,
            write_lock,
            ..LoadOptions::from_env()
        },
    );
    let Some(root) = graph.root else {
        return Ok(Err(problems(&graph, &diags)));
    };
    let checked = ilang_macro::project::check(&mut graph);
    diags.extend(checked.diags);
    let (Some(program), Some(typed)) = (&checked.program, &checked.types) else {
        return Ok(Err(problems(&graph, &diags)));
    };
    if diags.iter().any(Diagnostic::is_error) {
        return Ok(Err(problems(&graph, &diags)));
    }
    let canonical_names = canonical_names(&graph, program);
    let artifact_names = std::sync::Arc::new(canonical_names.clone());
    let mut out = Interface::new();
    // What the host must give, by its key: how each declaration of it is
    // shown, and its canonical forms.
    let mut host: BTreeMap<String, (BTreeSet<String>, BTreeSet<String>)> = BTreeMap::new();
    for (i, m) in program.modules.iter().enumerate() {
        if m.package != root || m.kind != ModuleKind::Src {
            continue;
        }
        let module = hir::ModuleId(i as u32);
        let shown_names = ilang_check::types::type_names(program, module);
        let path = inner_path(&m.path);
        for (index, d) in m.defs.iter().enumerate() {
            let id = hir::DefId {
                module,
                index: index as u32,
            };
            let ty = typed
                .schemes
                .get(&id)
                .context("internal compiler error: a checked definition has no inferred type")?;
            let canonical = if d.exported || matches!(d.kind, DefKind::External { .. }) {
                let t = typed
                    .scheme_types
                    .get(&id)
                    .context("internal compiler error: a checked interface has no exported type")?;
                canonical_type(t, &canonical_names)
            } else {
                String::new()
            };
            // The host gives an external function by its module and name.
            let import = match &d.kind {
                DefKind::External {
                    module, function, ..
                } => {
                    let (shown, canon) = host
                        .entry(format!("external \"{module}\" \"{function}\""))
                        .or_default();
                    shown.insert(ty.to_string());
                    canon.insert(canonical.clone());
                    format!("@external(\"{module}\", \"{function}\") ")
                }
                // Only the library `i` declares runtime operations; they are
                // listed like externals if one is ever in the root.
                DefKind::Runtime {
                    module, function, ..
                } => {
                    let (shown, canon) = host
                        .entry(format!("runtime \"{module}\" \"{function}\""))
                        .or_default();
                    shown.insert(ty.to_string());
                    canon.insert(canonical.clone());
                    format!("@runtime(\"{module}\", \"{function}\") ")
                }
                // `make_<type>` is an ordinary exported value: its
                // service's imports are listed with the service type.
                DefKind::Binding { .. } | DefKind::ServiceAccessor { .. } => String::new(),
            };
            if !d.exported {
                continue;
            }
            out.insert(
                format!("value {path}.{}", d.name),
                Entry {
                    stability: None,
                    shown: format!("{import}{ty}"),
                    canonical: format!("{import}{canonical}"),
                    alias: None,
                    scheme: typed
                        .scheme_artifacts
                        .get(&id)
                        .cloned()
                        .map(|a| (a, artifact_names.clone(), import)),
                },
            );
        }
        // The host services of the library modules that this module
        // imports are part of what the host must give, as if the
        // module declared them.
        let types = m
            .types
            .iter()
            .copied()
            .chain(library_hosts(program, &graph, m));
        for t in types {
            let def = program.ty(t);
            let shown = TypeShow::new(def, &shown_names, false);
            let canonical = TypeShow::new(def, &canonical_names, true);
            // The host gives the functions of a host service by their
            // labels, so they are part of the interface even when
            // the type or its constructor is not exported.
            if let (Some(h), TypeBody::Custom(ctors)) = (&def.host, &def.body) {
                let fields = |s: &TypeShow| -> String {
                    let ctors: Vec<String> = ctors.iter().map(|c| s.fields(c)).collect();
                    let all = ctors.join(" | ");
                    if h.is_async {
                        format!("async {all}")
                    } else {
                        all
                    }
                };
                let (s, c) = host.entry(format!("host \"{}\"", h.namespace)).or_default();
                s.insert(fields(&shown));
                c.insert(fields(&canonical));
            }
            if !def.exported || def.module != module {
                continue;
            }
            out.insert(
                format!("type {path}.{}", def.name),
                Entry {
                    stability: None,
                    shown: match typed.alias_types.get(&t) {
                        Some(body) => shown.completed_head(body),
                        None => shown.head(),
                    },
                    canonical: match typed.alias_types.get(&t) {
                        Some(body) => canonical.completed_head(body),
                        None => canonical.head(),
                    },
                    alias: typed
                        .alias_artifacts
                        .get(&t)
                        .cloned()
                        .map(|a| (a, artifact_names.clone())),
                    scheme: None,
                },
            );
            if (def.constructors_exported || def.host.is_some())
                && let TypeBody::Custom(ctors) = &def.body
            {
                let all = |s: &TypeShow| -> String {
                    let ctors: Vec<String> = ctors.iter().map(|c| s.ctor(c)).collect();
                    ctors.join(" | ")
                };
                out.insert(
                    format!("constructors {path}.{}", def.name),
                    Entry {
                        stability: None,
                        shown: all(&shown),
                        canonical: all(&canonical),
                        alias: None,
                        scheme: None,
                    },
                );
            }
        }
    }
    for (key, (shown, canonical)) in host {
        let join = |set: BTreeSet<String>| set.into_iter().collect::<Vec<_>>().join("; ");
        out.insert(
            key,
            Entry {
                stability: None,
                shown: join(shown),
                canonical: join(canonical),
                alias: None,
                scheme: None,
            },
        );
    }
    let (parsed_modules, _) = ilang_check::parse(&graph);
    macro_contracts(&graph, &parsed_modules, &mut out)?;
    stability_marks(&graph, &parsed_modules, &mut out)?;
    Ok(Ok(out))
}

/// A module path without the package name.
fn inner_path(path: &str) -> &str {
    path.split_once('/').map_or(path, |(_, p)| p)
}

/// The canonical name of each custom type of a program, by `TypeId` (see
/// [`Entry`]): `m.Name` for a type of this package, and else its package,
/// `:`, and `m.Name`.
fn canonical_names(graph: &PackageGraph, program: &hir::Program) -> Vec<String> {
    let root_dir = graph
        .root
        .and_then(|r| graph.packages[r].dir.clone())
        .unwrap_or_default();
    (0..program.types.len())
        .map(|i| {
            let t = type_identity(graph, program, hir::TypeId(i as u32));
            let inner = format!("{}.{}", t.module, t.name);
            match t.package {
                PackageIdentity::Root => inner,
                PackageIdentity::Library => format!("i:{inner}"),
                PackageIdentity::Location { location, major } => {
                    format!("{location}@{major}:{inner}")
                }
                PackageIdentity::Path(dir) => {
                    format!("path {}:{inner}", relative(&root_dir, &dir))
                }
                PackageIdentity::Named(name) => format!("package {name}:{inner}"),
            }
        })
        .collect()
}

/// The canonical form of a shown type: each custom type is put as
/// its canonical name, and each type variable as `'0`, `'1`, … in the
/// order they first come in. Labels and the names of the built-in types
/// stay.
fn canonical_type(t: &ShownType, names: &[String]) -> String {
    let mut vars: Vec<String> = Vec::new();
    t.text_with(
        &mut |r| match r {
            TypeRef::Builtin(b) => b.name().to_string(),
            TypeRef::Custom(id) => names[id.0 as usize].clone(),
        },
        &mut |v| {
            let i = vars.iter().position(|x| x == v).unwrap_or_else(|| {
                vars.push(v.to_string());
                vars.len() - 1
            });
            format!("'{i}")
        },
    )
}

/// Shows the parts of a type definition. The parameters are named by their
/// place, `A`, `B`, …, so that renaming them is no change.
struct TypeShow<'a> {
    def: &'a hir::TypeDef,
    /// The name of each custom type, by `TypeId`.
    names: &'a [String],
    /// Other type variables are named by the order they first come in, as
    /// `'0`, `'1`, …, in place of their written names.
    canonical: bool,
    vars: RefCell<Vec<hir::TyVarId>>,
}

impl<'a> TypeShow<'a> {
    fn new(def: &'a hir::TypeDef, names: &'a [String], canonical: bool) -> Self {
        TypeShow {
            def,
            names,
            canonical,
            vars: RefCell::new(Vec::new()),
        }
    }

    fn param(&self, i: usize) -> String {
        if self.canonical {
            return format!("'p{i}");
        }
        let letters = b"ABCDFGHIJKLMOPQRSTUVWXYZ";
        (0..)
            .flat_map(|round| {
                letters.iter().map(move |c| {
                    if round == 0 {
                        (*c as char).to_string()
                    } else {
                        format!("{}{suffix}", *c as char, suffix = round + 1)
                    }
                })
            })
            .filter(|name| !self.names.contains(name))
            .nth(i)
            .unwrap()
    }

    /// The name of a type variable that is not a parameter.
    fn var(&self, v: hir::TyVarId) -> String {
        if self.canonical {
            let mut vars = self.vars.borrow_mut();
            let i = vars.iter().position(|x| *x == v).unwrap_or_else(|| {
                vars.push(v);
                vars.len() - 1
            });
            return format!("'{i}");
        }
        let mut vars = self.vars.borrow_mut();
        let i = vars.iter().position(|x| *x == v).unwrap_or_else(|| {
            vars.push(v);
            vars.len() - 1
        });
        self.param(self.def.params.len() + i)
    }

    /// `@host("ns") Name(A, B)`, or `Name(A) = Type` for an alias.
    fn head_prefix(&self) -> String {
        let mut s = String::new();
        if let Some(h) = &self.def.host {
            if h.is_async {
                s.push_str(&format!("@host(\"{}\", \"async\") ", h.namespace));
            } else {
                s.push_str(&format!("@host(\"{}\") ", h.namespace));
            }
        }
        s.push_str(&self.def.name);
        if !self.def.params.is_empty() {
            let ps: Vec<String> = (0..self.def.params.len()).map(|i| self.param(i)).collect();
            s.push_str(&format!("({})", ps.join(", ")));
        }
        s
    }

    fn head(&self) -> String {
        let mut s = self.head_prefix();
        if let TypeBody::Alias(t) = &self.def.body {
            s.push_str(&format!(" = {}", self.ty(t, 0)));
        }
        s
    }

    fn completed_head(&self, body: &ShownType) -> String {
        let head = self.head_prefix();
        let ordered;
        let body = if self.canonical {
            ordered = canonical_alias_order(body, &|t| {
                t.text_with(
                    &mut |ty| match ty {
                        TypeRef::Builtin(b) => b.name().to_string(),
                        TypeRef::Custom(id) => self.names[id.0 as usize].clone(),
                    },
                    &mut |v| {
                        self.def
                            .params
                            .iter()
                            .position(|(n, _)| n == v)
                            .map_or_else(|| v.to_string(), |i| self.param(i))
                    },
                )
            });
            &ordered
        } else {
            body
        };
        let text = body.text_with(
            &mut |ty| match ty {
                TypeRef::Builtin(b) => b.name().to_string(),
                TypeRef::Custom(id) => self.names[id.0 as usize].clone(),
            },
            &mut |name| {
                self.def
                    .params
                    .iter()
                    .position(|(n, _)| n == name)
                    .map_or_else(|| name.to_string(), |i| self.param(i))
            },
        );
        format!("{head} = {text}")
    }

    /// `C(label: Type, Type)`.
    fn ctor(&self, c: &hir::CtorDef) -> String {
        if c.fields.is_empty() {
            return c.name.clone();
        }
        format!("{}{}", c.name, self.fields(c))
    }

    /// `(label: Type, Type)`: the fields of a constructor.
    fn fields(&self, c: &hir::CtorDef) -> String {
        let fields: Vec<String> = c
            .fields
            .iter()
            .map(|f| match &f.label {
                Some(l) => format!("{}: {}", l.name, self.ty(&f.ty, 0)),
                None => self.ty(&f.ty, 0),
            })
            .collect();
        format!("({})", fields.join(", "))
    }

    /// A written type in the type syntax. `prec` is 1 inside a union, 2
    /// inside an intersection, and 3 inside a difference; a part that
    /// binds less is put in `{ }`.
    fn ty(&self, t: &hir::Type, prec: u8) -> String {
        let wrap = |s: String, own: u8| {
            if prec > own { format!("{{ {s} }}") } else { s }
        };
        let join = |ts: &[hir::Type], sep: &str, p: u8| {
            ts.iter()
                .map(|t| self.ty(t, p))
                .collect::<Vec<_>>()
                .join(sep)
        };
        let join_commutative = |ts: &[hir::Type], sep: &str, p: u8| {
            let mut parts = ts.iter().map(|t| self.ty(t, p)).collect::<Vec<_>>();
            if self.canonical {
                parts.sort();
            }
            parts.join(sep)
        };
        match &t.kind {
            TypeKind::Of { .. } => panic!("unresolved value type in a package interface"),
            TypeKind::Lit(v) => v.text(),
            TypeKind::Named { ty, args } => {
                let name = match ty {
                    TypeRef::Builtin(b) => b.name().to_string(),
                    TypeRef::Custom(id) => self.names[id.0 as usize].clone(),
                };
                if args.is_empty() {
                    name
                } else {
                    format!("{name}({})", join(args, ", ", 0))
                }
            }
            TypeKind::Var(v) => match self.def.params.iter().position(|(_, p)| p == v) {
                Some(i) => self.param(i),
                None => self.var(*v),
            },
            TypeKind::Hole | TypeKind::Error => "_".to_string(),
            TypeKind::Tuple(ts) => format!("({})", join(ts, ", ", 0)),
            TypeKind::Record { fields } => {
                let mut members: Vec<_> = fields
                    .iter()
                    .map(|(label, ty)| format!("{}: {}", label.name, self.ty(ty, 0)))
                    .collect();
                if self.canonical {
                    members.sort();
                }
                format!("({})", members.join(", "))
            }
            TypeKind::Fn {
                params,
                ret,
                err,
                env,
            } => {
                let ps: Vec<String> = params
                    .iter()
                    .map(|p| match &p.label {
                        Some(l) => format!("{}: {}", l.name, self.ty(&p.ty, 0)),
                        None => self.ty(&p.ty, 0),
                    })
                    .collect();
                let mut s = format!("({}) -> {}", ps.join(", "), self.ty(ret, 1));
                if let Some(e) = err {
                    s.push_str(&format!(" ? {}", self.ty(e, 1)));
                }
                if let Some(e) = env {
                    s.push_str(&format!(" ! {}", self.ty(e, 1)));
                }
                wrap(s, 0)
            }
            TypeKind::Union(ts) => wrap(join_commutative(ts, " | ", 1), 0),
            TypeKind::Inter(ts) => wrap(join_commutative(ts, " & ", 2), 1),
            TypeKind::Diff(ts) => wrap(join(ts, " - ", 3), 2),
        }
    }
}

/// The differences between two interfaces, by their canonical forms, and
/// the exports in both that lost or got a stable mark.
struct Diff {
    removed: Vec<(String, Entry)>,
    changed: Vec<(String, Entry, Entry)>,
    representation: Vec<(String, Entry, Entry)>,
    added: Vec<(String, Entry)>,
    no_longer_stable: Vec<(String, Entry)>,
    now_stable: Vec<(String, Entry)>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum InterfaceComparison {
    Equal,
    Different,
    Representation,
}

fn classify_scheme_comparison(
    comparison: ilang_check::types::SchemeComparison,
    correspondences: &mut Vec<Vec<Vec<(usize, usize)>>>,
) -> Result<InterfaceComparison> {
    use ilang_check::types::SchemeComparison;
    Ok(match comparison {
        SchemeComparison::Equivalent(options) => {
            correspondences.push(options);
            InterfaceComparison::Equal
        }
        SchemeComparison::Different => InterfaceComparison::Different,
        SchemeComparison::Unknown => InterfaceComparison::Representation,
        SchemeComparison::ResourceLimit => bail!("the interface proof budget was exhausted"),
    })
}

fn unchanged_scheme_representation(
    result: &ilang_check::types::SchemeComparison,
    same: bool,
) -> bool {
    same && matches!(result, ilang_check::types::SchemeComparison::Unknown)
}

fn same_scheme_representation(
    left: &(
        ilang_check::types::SchemeArtifact,
        std::sync::Arc<Vec<String>>,
        String,
    ),
    right: &(
        ilang_check::types::SchemeArtifact,
        std::sync::Arc<Vec<String>>,
        String,
    ),
) -> bool {
    let text = |(scheme, names, _): &(
        ilang_check::types::SchemeArtifact,
        std::sync::Arc<Vec<String>>,
        String,
    )| {
        scheme.text_with(&mut |t| match t {
            TypeRef::Builtin(b) => b.name().into(),
            TypeRef::Custom(id) => names[id.0 as usize].clone(),
        })
    };
    text(left) == text(right)
}

impl Diff {
    fn version_step(&self) -> (Step, &'static str) {
        if !self.removed.is_empty() || !self.changed.is_empty() {
            (Step::Major, "something was removed or changed")
        } else if !self.representation.is_empty() {
            (Step::Major, "an interface representation changed")
        } else if !self.no_longer_stable.is_empty() {
            (Step::Major, "an export is no longer stable")
        } else if !self.added.is_empty() {
            (Step::Minor, "something was added")
        } else if !self.now_stable.is_empty() {
            (Step::Minor, "an export is now stable")
        } else {
            (Step::Patch, "nothing changed")
        }
    }

    fn new(old: &Interface, new: &Interface) -> Result<Diff> {
        let mut d = Diff {
            removed: Vec::new(),
            changed: Vec::new(),
            representation: Vec::new(),
            added: Vec::new(),
            no_longer_stable: Vec::new(),
            now_stable: Vec::new(),
        };
        let mut correspondences: Vec<Vec<Vec<(usize, usize)>>> = Vec::new();
        let mut correspondence_keys = Vec::new();
        let grouped = shared_scheme_groups(old, new)?;
        for (k, v) in old {
            match new.get(k) {
                None => d.removed.push((k.clone(), v.clone())),
                Some(n) => {
                    let mut representation = false;
                    let equal = if let Some(comparison) = grouped.get(k) {
                        representation = *comparison == InterfaceComparison::Representation;
                        *comparison == InterfaceComparison::Equal
                    } else {
                        match (&v.scheme, &n.scheme) {
                            (
                                Some((left, left_names, left_import)),
                                Some((right, right_names, right_import)),
                            ) if left_import == right_import
                                && (left.needs_semantic_comparison()
                                    || right.needs_semantic_comparison()
                                    || !left.external_ids_used().is_empty()
                                    || !right.external_ids_used().is_empty()) =>
                            {
                                let mut result = left
                                    .compare(
                                        right,
                                        &mut |t| match t {
                                            TypeRef::Builtin(b) => b.name().into(),
                                            TypeRef::Custom(id) => {
                                                left_names[id.0 as usize].clone()
                                            }
                                        },
                                        &mut |t| match t {
                                            TypeRef::Builtin(b) => b.name().into(),
                                            TypeRef::Custom(id) => {
                                                right_names[id.0 as usize].clone()
                                            }
                                        },
                                    )
                                    .map_err(|e| anyhow!("cannot compare {k}: {e}"))?;
                                if unchanged_scheme_representation(
                                    &result,
                                    same_scheme_representation(
                                        v.scheme.as_ref().expect("left scheme"),
                                        n.scheme.as_ref().expect("right scheme"),
                                    ),
                                ) {
                                    result =
                                        ilang_check::types::SchemeComparison::Equivalent(vec![
                                            left.external_ids_used()
                                                .into_iter()
                                                .map(|id| (id, id))
                                                .collect(),
                                        ]);
                                }
                                let comparison =
                                    classify_scheme_comparison(result, &mut correspondences)?;
                                if comparison == InterfaceComparison::Equal {
                                    correspondence_keys.push(k.clone());
                                }
                                representation = comparison == InterfaceComparison::Representation;
                                comparison == InterfaceComparison::Equal
                            }
                            (Some((_, _, left_import)), Some((_, _, right_import)))
                                if left_import == right_import =>
                            {
                                n.canonical == v.canonical
                            }
                            (Some(_), Some(_)) => false,
                            (Some(_), None) | (None, Some(_)) => false,
                            (None, None) => match (&v.alias, &n.alias) {
                                (Some((left, left_names)), Some((right, right_names))) => {
                                    match left
                                        .equivalent(
                                            right,
                                            &mut |t| match t {
                                                TypeRef::Builtin(b) => b.name().into(),
                                                TypeRef::Custom(id) => {
                                                    left_names[id.0 as usize].clone()
                                                }
                                            },
                                            &mut |t| match t {
                                                TypeRef::Builtin(b) => b.name().into(),
                                                TypeRef::Custom(id) => {
                                                    right_names[id.0 as usize].clone()
                                                }
                                            },
                                        )
                                        .map_err(|e| anyhow!("cannot compare {k}: {e}"))?
                                    {
                                        Some(equal) => equal,
                                        None => {
                                            representation = true;
                                            false
                                        }
                                    }
                                }
                                _ => n.canonical == v.canonical,
                            },
                        }
                    };
                    if representation {
                        d.representation.push((k.clone(), v.clone(), n.clone()))
                    } else if !equal {
                        d.changed.push((k.clone(), v.clone(), n.clone()))
                    }
                    if v.stable() && !n.stable() {
                        d.no_longer_stable.push((k.clone(), n.clone()));
                    } else if !v.stable() && n.stable() {
                        d.now_stable.push((k.clone(), n.clone()));
                    }
                }
            }
        }
        for (k, v) in new {
            if !old.contains_key(k) {
                d.added.push((k.clone(), v.clone()));
            }
        }
        if !consistent_external_mapping(&correspondences)? {
            for key in correspondence_keys {
                d.representation
                    .push((key.clone(), old[&key].clone(), new[&key].clone()));
            }
        }
        Ok(d)
    }

    fn print(&self, tag: &str) {
        if self.removed.is_empty()
            && self.changed.is_empty()
            && self.representation.is_empty()
            && self.added.is_empty()
            && self.no_longer_stable.is_empty()
            && self.now_stable.is_empty()
        {
            outln!("the public interface is the same as in {tag}");
            return;
        }
        outln!("changes to the public interface since {tag}:");
        for (k, v) in &self.removed {
            outln!("  removed {k}: {}", v.shown);
        }
        for (k, old, new) in &self.changed {
            // When the change does not show, the types are named by what
            // they are.
            let (old, new) = if old.shown == new.shown {
                (&old.canonical, &new.canonical)
            } else {
                (&old.shown, &new.shown)
            };
            outln!("  changed {k}: {old}");
            outln!("       to {k}: {new}");
        }
        for (k, old, new) in &self.representation {
            outln!("  changed representation of {k}: {}", old.shown);
            outln!("                     to {k}: {}", new.shown);
        }
        for (k, v) in &self.added {
            outln!("  added {k}: {}", v.shown);
        }
        for (k, v) in &self.no_longer_stable {
            outln!("  no longer stable {k}: {}", v.shown);
        }
        for (k, v) in &self.now_stable {
            outln!("  now stable {k}: {}", v.shown);
        }
    }
}

fn shared_scheme_groups(
    old: &Interface,
    new: &Interface,
) -> Result<BTreeMap<String, InterfaceComparison>> {
    let common: Vec<_> = old
        .iter()
        .filter_map(|(key, entry)| {
            let next = new.get(key)?;
            Some((key, entry.scheme.as_ref()?, next.scheme.as_ref()?))
        })
        .collect();
    let mut parents: Vec<_> = (0..common.len()).collect();
    fn root(parents: &[usize], mut i: usize) -> usize {
        while parents[i] != i {
            i = parents[i];
        }
        i
    }
    for side in 0..2 {
        let mut owner = BTreeMap::new();
        for (i, (_, left, right)) in common.iter().enumerate() {
            let artifact = if side == 0 { &left.0 } else { &right.0 };
            for id in artifact.external_ids_used() {
                if let Some(previous) = owner.insert(id, i) {
                    let a = root(&parents, i);
                    let b = root(&parents, previous);
                    if a != b {
                        parents[a] = b;
                    }
                }
            }
        }
    }
    let mut groups: BTreeMap<usize, Vec<usize>> = BTreeMap::new();
    for i in 0..common.len() {
        groups.entry(root(&parents, i)).or_default().push(i);
    }
    let mut result = BTreeMap::new();
    for members in groups.values().filter(|members| members.len() > 1) {
        let left: Vec<_> = members.iter().map(|&i| common[i].1.0.clone()).collect();
        let right: Vec<_> = members.iter().map(|&i| common[i].2.0.clone()).collect();
        let left_names = &common[members[0]].1.1;
        let right_names = &common[members[0]].2.1;
        let same_imports = members.iter().all(|&i| common[i].1.2 == common[i].2.2);
        let comparison = if !same_imports {
            InterfaceComparison::Different
        } else {
            let result = ilang_check::types::compare_scheme_group(
                &left,
                &right,
                &mut |t| match t {
                    TypeRef::Builtin(b) => b.name().into(),
                    TypeRef::Custom(id) => left_names[id.0 as usize].clone(),
                },
                &mut |t| match t {
                    TypeRef::Builtin(b) => b.name().into(),
                    TypeRef::Custom(id) => right_names[id.0 as usize].clone(),
                },
            )
            .map_err(|e| anyhow!("cannot compare shared exported schemes: {e}"))?;
            if unchanged_scheme_representation(
                &result,
                members
                    .iter()
                    .all(|&i| same_scheme_representation(common[i].1, common[i].2)),
            ) {
                InterfaceComparison::Equal
            } else {
                classify_scheme_comparison(result, &mut Vec::new())?
            }
        };
        for &i in members {
            result.insert(common[i].0.clone(), comparison);
        }
    }
    Ok(result)
}

fn consistent_external_mapping(options: &[Vec<Vec<(usize, usize)>>]) -> Result<bool> {
    let mut forward = BTreeMap::new();
    let mut reverse = BTreeMap::new();
    let mut choices = vec![0usize; options.len()];
    let mut applied: Vec<Vec<(usize, usize)>> = vec![Vec::new(); options.len()];
    let mut depth = 0usize;
    let mut work = 0usize;
    loop {
        if depth == options.len() {
            return Ok(true);
        }
        if choices[depth] >= options[depth].len() {
            choices[depth] = 0;
            if depth == 0 {
                return Ok(false);
            }
            depth -= 1;
            for (a, b) in applied[depth].drain(..) {
                forward.remove(&a);
                reverse.remove(&b);
            }
            continue;
        }
        work += 1;
        if work > 65_536 {
            bail!("the proof budget was exhausted while comparing shared interface variables");
        }
        let option = &options[depth][choices[depth]];
        choices[depth] += 1;
        if option.iter().any(|(a, b)| {
            forward.get(a).is_some_and(|value| value != b)
                || reverse.get(b).is_some_and(|value| value != a)
        }) {
            continue;
        }
        for &(a, b) in option {
            if let std::collections::btree_map::Entry::Vacant(entry) = forward.entry(a) {
                entry.insert(b);
                reverse.insert(b, a);
                applied[depth].push((a, b));
            }
        }
        depth += 1;
    }
}

// ---- Paths ----

/// The path of `to` relative to the directory `from`, with `/`.
fn relative(from: &Path, to: &Path) -> String {
    let a: Vec<Component> = from.components().collect();
    let b: Vec<Component> = to.components().collect();
    let common = a.iter().zip(&b).take_while(|(x, y)| x == y).count();
    if common == 0 {
        return to.display().to_string();
    }
    let mut parts: Vec<String> = vec!["..".to_string(); a.len() - common];
    parts.extend(
        b[common..]
            .iter()
            .map(|c| c.as_os_str().to_string_lossy().into_owned()),
    );
    if parts.is_empty() {
        return ".".to_string();
    }
    parts.join("/")
}

#[cfg(test)]
mod syntax_templates {
    #[test]
    fn new_package_sources_parse() {
        for source in [
            super::main_module("example"),
            super::test_module("example"),
            super::test_module("std"),
        ] {
            assert!(ilang_syntax::parse_module(&source).1.is_empty(), "{source}");
        }
    }
}

/// Sort commutative alias members after formal identities have been assigned.
fn canonical_alias_order(t: &ShownType, key: &dyn Fn(&ShownType) -> String) -> ShownType {
    use ilang_check::types::ShownFn;
    match t {
        ShownType::Union(ts) | ShownType::Inter(ts) => {
            let union = matches!(t, ShownType::Union(_));
            let mut parts = Vec::new();
            for t in ts {
                let t = canonical_alias_order(t, key);
                match t {
                    ShownType::Union(inner) if union => parts.extend(inner),
                    ShownType::Inter(inner) if !union => parts.extend(inner),
                    _ => parts.push(t),
                }
            }
            parts.sort_by_key(key);
            if union {
                ShownType::Union(parts)
            } else {
                ShownType::Inter(parts)
            }
        }
        ShownType::Named(ty, ts) => ShownType::Named(
            *ty,
            ts.iter().map(|t| canonical_alias_order(t, key)).collect(),
        ),
        ShownType::Tuple(ts) => {
            ShownType::Tuple(ts.iter().map(|t| canonical_alias_order(t, key)).collect())
        }
        ShownType::Fn(f) => ShownType::Fn(Box::new(ShownFn {
            params: f
                .params
                .iter()
                .map(|(n, t)| (n.clone(), canonical_alias_order(t, key)))
                .collect(),
            group: f.group,
            ret: canonical_alias_order(&f.ret, key),
            err: f.err.as_ref().map(|t| canonical_alias_order(t, key)),
            env: f.env.as_ref().map(|t| canonical_alias_order(t, key)),
        })),
        ShownType::Diff(t, ts) => ShownType::Diff(
            Box::new(canonical_alias_order(t, key)),
            ts.iter().map(|t| canonical_alias_order(t, key)).collect(),
        ),
        ShownType::Lit(_) | ShownType::Var(_) | ShownType::Hole | ShownType::Never => t.clone(),
        ShownType::Record(keys, ts) => ShownType::Record(
            keys.clone(),
            ts.iter().map(|t| canonical_alias_order(t, key)).collect(),
        ),
    }
}

#[cfg(test)]
mod value_type_interfaces {
    use super::*;
    use std::fs;
    fn interface(source: &str) -> Interface {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir_all(dir.path().join("src")).unwrap();
        let library = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../stdlib")
            .canonicalize()
            .unwrap();
        fs::write(
            dir.path().join("i.toml"),
            format!(
                "name = \"app\"\n[dependencies]\ni = {{ path = {:?} }}\n",
                library.to_str().unwrap()
            ),
        )
        .unwrap();
        fs::write(dir.path().join("src/api.i"), source).unwrap();
        interface_of(dir.path(), false).unwrap().unwrap()
    }
    fn canonical(source: &str) -> BTreeMap<String, String> {
        interface(source)
            .into_iter()
            .map(|(key, entry)| (key, entry.canonical))
            .collect()
    }
    #[test]
    fn representation_changes_require_a_major_version_without_claiming_type_inequality() {
        let old = interface("(\n\tf\n)\nf = (x) { (field = x) }");
        let entry = old.values().next().unwrap().clone();
        let diff = Diff {
            removed: vec![],
            changed: vec![],
            representation: vec![("value api.f".into(), entry.clone(), entry)],
            added: vec![],
            no_longer_stable: vec![],
            now_stable: vec![],
        };
        assert_eq!(
            diff.version_step(),
            (Step::Major, "an interface representation changed")
        );
        assert!(diff.changed.is_empty());
        let mut correspondences = Vec::new();
        use ilang_check::types::SchemeComparison;
        assert!(unchanged_scheme_representation(
            &SchemeComparison::Unknown,
            true
        ));
        assert!(!unchanged_scheme_representation(
            &SchemeComparison::Unknown,
            false
        ));
        assert_eq!(
            classify_scheme_comparison(SchemeComparison::Unknown, &mut correspondences).unwrap(),
            InterfaceComparison::Representation
        );
        assert_eq!(
            classify_scheme_comparison(SchemeComparison::Different, &mut correspondences).unwrap(),
            InterfaceComparison::Different
        );
        assert_eq!(
            classify_scheme_comparison(
                SchemeComparison::Equivalent(vec![vec![]]),
                &mut correspondences
            )
            .unwrap(),
            InterfaceComparison::Equal
        );
        assert!(
            classify_scheme_comparison(SchemeComparison::ResourceLimit, &mut correspondences)
                .is_err()
        );
    }
    #[test]
    fn exported_alias_uses_completed_body_not_private_source_spelling() {
        // private renames are stable, changed closed public types differ.
        let a = canonical("(A)\nprivate : Int = 1\nA = private");
        assert_eq!(a, canonical("(A)\nother : Int = 1\nA = other"));
        assert_ne!(a, canonical("(A)\nprivate : String = \"a\"\nA = private"));
        assert!(a["type api.A"].ends_with("= Int"));
    }
    #[test]
    fn completed_alias_keeps_formal_positions() {
        // alpha-renaming cannot reorder formal parameter identities.
        let a = canonical("(\n\tPair\n)\nport : Int = 1\nPair(A, B) = { (B, A, port) }");
        assert_eq!(
            a,
            canonical("(\n\tPair\n)\nother : Int = 2\nPair(X, Y) = { (Y, X, other) }")
        );
        assert_ne!(
            a,
            canonical("(\n\tPair\n)\nport : Int = 1\nPair(A, B) = { (A, B, port) }")
        );
    }
    #[test]
    fn completed_literal_aliases_have_full_canonical_identity() {
        // The literal spelling and the private source spelling are not part of identity.
        let a = canonical("(A)\nv=0x10\nA=v");
        assert_eq!(a, canonical("(A)\nrenamed=16\nA=renamed"));
        assert_ne!(a, canonical("(A)\nv=17\nA=v"));
        assert_eq!(
            canonical("(A)\nv=\"\\u{61}\"\nA=v"),
            canonical("(A)\nv=\"a\"\nA=v")
        );
        // This is deliberately beyond the limited hover's first ten members.
        let source = "(A)\nv : { 0|1|2|3|4|5|6|7|8|9|10|11|12|13|14|15|16|17|18|19 }=0\nA=v";
        let a = canonical(source);
        assert_ne!(a, canonical(&source.replace("18|19", "18|20")));
        assert!(!a["type api.A"].contains('…'));
        assert!(a["type api.A"].contains("19"));
    }
    #[test]
    fn commutative_alias_members_keep_canonical_formal_identity() {
        let a = canonical("(\n\tT\n)\nport : Int = 1\nT(A, B) = { (B, A, Int | String, port) }");
        let b = canonical("(\n\tT\n)\nvalue : Int = 2\nT(X, Y) = { (Y, X, String | Int, value) }");
        assert_eq!(a, b);
    }
    #[test]
    fn record_interfaces_preserve_label_parameters_and_field_sets() {
        // A label is concrete; rename the generic value type, keeping its key.
        let a = canonical(
            "(f, Person)\nf = <A>(r : (item = A), key : String) -> Int { 1 }\nPerson = { (name = String, age = Int) }",
        );
        let b = canonical(
            "(f, Person)\nf = <Value>(r : (item = Value), key : String) -> Int { 1 }\nPerson = { (age = Int, name = String) }",
        );
        assert_eq!(a, b);
        let changed = canonical(
            "(f, Person)\nf = <Value>(r : (item = Value), key : String) -> Int { 1 }\nPerson = { (age = String, name = String) }",
        );
        assert_ne!(a, changed);
    }

    #[test]
    fn record_union_interface_is_independent_of_member_order() {
        let a = canonical("(\n\tT\n)\nT = (a = Int) | (b = String)");
        let b = canonical("(\n\tT\n)\nT = (b = String) | (a = Int)");
        assert_eq!(a, b);
    }

    #[test]
    fn record_union_interface_compares_denoted_sets() {
        // A name for a union of records with the same labels is a sum whose
        // members share a type constructor, so the unions are written in
        // place, as the type of a value.
        let v = |ty: &str, value: &str| interface(&format!("(\n\tv\n)\nv : {ty} = {value}"));
        let a = v("{ (a = Int) }", "(a = 1)");
        let b = v("{ (a = Int) | (a = 1) }", "(a = 1)");
        assert!(Diff::new(&a, &b).unwrap().changed.is_empty());
        let joined = v("{ (a = Int | String) }", "(a = 1)");
        let split = v("{ (a = Int) | (a = String) }", "(a = 1)");
        assert!(Diff::new(&joined, &split).unwrap().changed.is_empty());
        // A union merges data of one shape and loses the correlation
        // between its fields, so these are one type: both contain
        // `(a = 1, b = "x")`. A named sum that keeps it gives each member
        // its own labelled type.
        let independent = v("{ (a = Int | String, b = Int | String) }", "(a = 1, b = 1)");
        let correlated = v(
            "{ (a = Int, b = Int) | (a = String, b = String) }",
            "(a = 1, b = 1)",
        );
        assert!(
            Diff::new(&independent, &correlated)
                .unwrap()
                .changed
                .is_empty()
        );
    }

    #[test]
    fn record_alias_comparison_preserves_formal_positions_and_changed_fields() {
        let a = interface("(\n\tT\n)\nT(A, B) = { (a = A, b = B) }");
        let renamed = interface("(\n\tT\n)\nT(X, Y) = { (b = Y, a = X) }");
        let swapped = interface("(\n\tT\n)\nT(X, Y) = { (a = Y, b = X) }");
        assert!(Diff::new(&a, &a).unwrap().changed.is_empty());
        assert!(Diff::new(&a, &renamed).unwrap().changed.is_empty());
        assert!(!Diff::new(&a, &swapped).unwrap().changed.is_empty());
        let concrete = interface("(\n\tT\n)\nT = { (a = Int) }");
        let different = interface("(\n\tT\n)\nT = { (a = String) }");
        assert!(!Diff::new(&concrete, &different).unwrap().changed.is_empty());
    }

    #[test]
    fn open_alias_proofs_report_representation_without_claiming_a_counterexample() {
        // A difference of closed data represents field removal.
        let old = interface("(T)\nT(A) = A - (x = Int)");
        let new = interface("(T)\nT(A) = A - (y = Int)");
        let same = Diff::new(&old, &old).unwrap();
        assert!(same.changed.is_empty());
        assert!(same.representation.is_empty());
        let diff = Diff::new(&old, &new).unwrap();
        assert!(diff.changed.is_empty());
        assert_eq!(diff.representation.len(), 1);
        assert_eq!(
            diff.version_step(),
            (Step::Major, "an interface representation changed")
        );
    }

    #[test]
    fn function_labels_inside_record_aliases_are_part_of_the_call_interface() {
        // These are actual keys in the function's parameter data, not hints.
        let a = interface("(T)\nT = { (run = (a = Int | String) -> Int) }");
        let same = interface("(T)\nT = { (run = (a = String | Int) -> Int) }");
        let changed = interface("(T)\nT = { (run = (b = Int | String) -> Int) }");
        let tuple = interface("(T)\nT = { (run = ((a = Int | String) -> Int, String)) }");
        assert!(Diff::new(&a, &same).unwrap().changed.is_empty());
        assert!(!Diff::new(&a, &changed).unwrap().changed.is_empty());
        assert!(!Diff::new(&a, &tuple).unwrap().changed.is_empty());
    }

    #[test]
    fn function_call_protocol_distinguishes_labels_positions_and_nested_fields() {
        let compare = |a: &str, b: &str| {
            Diff::new(&interface(a), &interface(b))
                .unwrap()
                .changed
                .is_empty()
        };
        assert!(!compare(
            "(T)\nT = { (run = (a = Int) -> Int) }",
            "(T)\nT = { (run = (Int) -> Int) }"
        ));
        // Positions keep their order; labels have no order.
        assert!(!compare(
            "(T)\nT = { (run = (Int, String) -> Int) }",
            "(T)\nT = { (run = (String, Int) -> Int) }"
        ));
        assert!(compare(
            "(T)\nT = { (run = (a = Int, b = String) -> Int) }",
            "(T)\nT = { (run = (b = String, a = Int) -> Int) }"
        ));
        assert!(!compare(
            "(T)\nT = { (a = (run = (x = Int) -> Int)) }",
            "(T)\nT = { (a = (run = (y = Int) -> Int)) }"
        ));
        assert!(compare(
            "(T)\nT = { (a = (a = Int) -> Int) }",
            "(T)\nT = { (a = (a = Int) -> Int) }"
        ));
        assert!(!compare(
            "(T)\nT = { (a = (a = Int) -> Int) }",
            "(T)\nT = { (a = (b = Int) -> Int) }"
        ));
    }

    #[test]
    fn exported_record_schemes_compare_labels_and_value_types() {
        // Closed-data counterpart: keys are concrete; a
        // changed retained scheme still requires a major version. As in
        // main's open_alias test, Unknown is a representation change, not
        // a claim that a semantic counterexample was proved.
        let a = interface("(f)\nf = <K>(r : (item = Int), key : K) -> Int { r.item }");
        let same =
            interface("(f)\nf = <LabelName>(r : (item = Int), key : LabelName) -> Int { r.item }");
        let changed = interface(
            "(f)\nf = <LabelName>(r : (item = String), key : LabelName) -> String { r.item }",
        );
        assert!(Diff::new(&a, &same).unwrap().changed.is_empty());
        let diff = Diff::new(&a, &changed).unwrap();
        assert_eq!(
            diff.version_step(),
            (Step::Major, "an interface representation changed")
        );
        assert!(
            diff.changed.is_empty(),
            "no semantic counterexample was proved"
        );
        assert_eq!(diff.representation.len(), 1);
    }

    #[test]
    fn inferred_record_polymorphism_is_not_a_concrete_field_scheme() {
        // Closed-data counterpart: keys are concrete; a
        // changed retained scheme still requires a major version. As in
        // main's open_alias test, Unknown is a representation change, not
        // a claim that a semantic counterexample was proved.
        let generic = interface("(f)\nf = (r : (a = _)) { r.a }");
        let concrete = interface("(\n\tf\n)\nf = (r : (a = Int)) { r.a }");
        let diff = Diff::new(&generic, &concrete).unwrap();
        assert_eq!(
            diff.version_step(),
            (Step::Major, "an interface representation changed")
        );
        assert!(
            diff.changed.is_empty(),
            "no semantic counterexample was proved"
        );
        assert_eq!(diff.representation.len(), 1);
        let annotated = interface("(\n\tf\n)\nf = <A>(r : (a = A)) -> A { r.a }");
        assert!(Diff::new(&generic, &annotated).unwrap().changed.is_empty());
    }

    #[test]
    fn key_parameter_and_field_type_parameter_are_compared_together() {
        // Closed-data counterpart: keys are concrete; a
        // changed retained scheme still requires a major version. As in
        // main's open_alias test, Unknown is a representation change, not
        // a claim that a semantic counterexample was proved.
        // K is an ordinary argument type; the closed field key is `item`.
        let generic = interface("(f)\nf = <K, V>(r : (item = V), key : K) -> V { r.item }");
        let concrete = interface("(f)\nf = <K>(r : (item = Int), key : K) -> Int { r.item }");
        let diff = Diff::new(&generic, &concrete).unwrap();
        assert_eq!(
            diff.version_step(),
            (Step::Major, "an interface representation changed")
        );
        assert!(
            diff.changed.is_empty(),
            "no semantic counterexample was proved"
        );
        assert_eq!(diff.representation.len(), 1);
        let renamed = interface(
            "(f)\nf = <LabelName, Item>(r : (item = Item), key : LabelName) -> Item { r.item }",
        );
        assert!(Diff::new(&generic, &renamed).unwrap().changed.is_empty());
    }

    #[test]
    fn generic_record_update_schemes_compare_after_binder_renaming() {
        // Closed updates still compare the replaced and preserved parts.
        let a = interface(
            "(f)\nf = <Old, Keep, K, V>(r : (item = Old, keep = Keep), key : K, value : V) -> (item = V, keep = Keep) { (..r, item = value) }",
        );
        let b = interface(
            "(f)\nf = <Before, Stay, LabelName, Item>(r : (keep = Stay, item = Before), key : LabelName, value : Item) -> (keep = Stay, item = Item) { (..r, item = value) }",
        );
        assert!(Diff::new(&a, &b).unwrap().changed.is_empty());
    }

    #[test]
    fn record_scheme_comparison_is_independent_of_distributed_graph_shape() {
        let joined = interface("(\n\tf\n)\nf = (r : (a = Int | String)) { r }");
        let split = interface("(\n\tf\n)\nf = (r : { (a = Int) | (a = String) }) { r }");
        assert!(Diff::new(&joined, &split).unwrap().changed.is_empty());
    }

    #[test]
    fn key_parameter_can_collide_with_a_written_record_field() {
        // Closed-data counterpart: keys are concrete; a
        // changed retained scheme still requires a major version. As in
        // main's open_alias test, Unknown is a representation change, not
        // a claim that a semantic counterexample was proved.
        // Field keys are concrete and independent of argument type parameters.
        let both =
            interface("(\n\tf\n)\nf = <K>(r : (k = Int, fixed = String), key : K) -> Int { 1 }");
        let override_field =
            interface("(\n\tf\n)\nf = <K>(r : (fixed = String), key : K) -> Int { 1 }");
        let diff = Diff::new(&both, &override_field).unwrap();
        assert_eq!(
            diff.version_step(),
            (Step::Major, "an interface representation changed")
        );
        assert!(
            diff.changed.is_empty(),
            "no semantic counterexample was proved"
        );
        assert_eq!(diff.representation.len(), 1);
    }

    #[test]
    fn distinct_key_parameters_may_receive_the_same_string() {
        // Closed-data counterpart: keys are concrete; a
        // changed retained scheme still requires a major version. As in
        // main's open_alias test, Unknown is a representation change, not
        // a claim that a semantic counterexample was proved.
        // Field keys are concrete and independent of argument type parameters.
        let both = interface(
            "(\n\tf\n)\nf = <K, J>(r : (k = Int, j = String), k : K, j : J) -> Int { 1 }",
        );
        let override_field =
            interface("(\n\tf\n)\nf = <K, J>(r : (j = String), k : K, j : J) -> Int { 1 }");
        let diff = Diff::new(&both, &override_field).unwrap();
        assert_eq!(
            diff.version_step(),
            (Step::Major, "an interface representation changed")
        );
        assert!(
            diff.changed.is_empty(),
            "no semantic counterexample was proved"
        );
        assert_eq!(diff.representation.len(), 1);
    }

    #[test]
    fn unchanged_shared_nongeneralized_exports_compare_together() {
        let source = "(a, b)\nmake = (f) { (f, f) }\n(a, b) = make((x) { x })\n";
        let a = interface(source);
        let b = interface(source);
        assert!(Diff::new(&a, &b).unwrap().changed.is_empty());
        let reordered = interface("(a, b)\nmake = (f) { (f, f) }\n(b, a) = make((x) { x })\n");
        assert!(Diff::new(&a, &reordered).unwrap().changed.is_empty());
    }

    /// The interface as an interface file of `i interface` gives, read
    /// again.
    fn saved(interface: &Interface) -> Interface {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("interface.json");
        let version = Version {
            major: 1,
            minor: 0,
            patch: 0,
        };
        fs::write(&path, interface_text("app", version, interface).unwrap()).unwrap();
        let (name, read, saved) = read_interface(&path).unwrap();
        assert_eq!((name.as_str(), read), ("app", version));
        saved
    }

    /// Read from its file, an interface is compared as it was: its shared
    /// variables, record schemes and record aliases too, on either side.
    #[test]
    fn a_saved_interface_compares_as_the_interface_it_was() {
        let sources = [
            "(a, b)\nmake = (f) { (f, f) }\n(a, b) = make((x) { x })\n",
            "(f)\nf = <Old, Keep, K, V>(r : (item = Old, keep = Keep), key : K, value : V) -> (item = V, keep = Keep) { (..r, item = value) }",
            "(\n\tPoint\n\tmove\n)\nPoint = { (x = Int, y = Int) }\nmove = (p : Point) { (x = p.x + 1, y = p.y) }\n",
            "(\n\tT\n)\nT(A, B) = { (a = A, b = B) }",
        ];
        for source in sources {
            let now = interface(source);
            let read = saved(&now);
            assert_eq!(
                read.keys().collect::<Vec<_>>(),
                now.keys().collect::<Vec<_>>()
            );
            for (old, new) in [(&read, &now), (&now, &read), (&read, &read)] {
                let diff = Diff::new(old, new).unwrap();
                assert_eq!(
                    diff.version_step(),
                    (Step::Patch, "nothing changed"),
                    "{source}"
                );
            }
        }
        // A change is still a change.
        let old = saved(&interface(
            "(a, b)\nmake = (f) { (f, f) }\n(a, b) = make((x) { x })\n",
        ));
        let new = interface("(a, b)\nmake = (f) { f }\na = make((x) { x })\nb = make((x) { x })\n");
        assert_eq!(Diff::new(&old, &new).unwrap().version_step().0, Step::Major);
        let now = interface("(\n\tPoint\n)\nPoint = { (x = Int, y = Int) }\n");
        assert!(now["type api.Point"].alias.is_some());
        let new = interface("(\n\tPoint\n)\nPoint = { (x = Int, y = String) }\n");
        assert_eq!(
            Diff::new(&saved(&now), &new).unwrap().version_step().0,
            Step::Major
        );
        let old = saved(&interface("(\n\tT\n)\nT(A, B) = { (a = A, b = B) }"));
        let swapped = interface("(\n\tT\n)\nT(X, Y) = { (a = Y, b = X) }");
        assert!(!Diff::new(&old, &swapped).unwrap().changed.is_empty());
    }

    #[test]
    fn stability_marks_are_read_in_their_one_form() {
        let mark =
            read_mark("Stability: experimental. Since: 1.0.0. Tracking: docs/a.md#b.").unwrap();
        assert_eq!(mark.level, Level::Experimental);
        assert_eq!(mark.since.as_deref(), Some("1.0.0"));
        assert_eq!(mark.tracking.as_deref(), Some("docs/a.md#b"));
        assert_eq!(read_mark("Stability: stable.").unwrap().since, None);
        for bad in [
            "Stability: stable",
            "Stability: frozen.",
            "Stability: stable. Since: 1.0.0",
            "Stability: stable. Since: 1.0.0. Since: 1.1.0.",
            "Stability: stable. Until: 2.0.0.",
        ] {
            assert_eq!(read_mark(bad), None, "{bad}");
        }
        let doc = |lines: &[&str]| lines.iter().map(|l| l.to_string()).collect::<Vec<_>>();
        assert!(mark_in(&doc(&[" Stability: stable.", " Stability: stable."]), "x").is_err());
        assert!(mark_in(&doc(&[" Stability: frozen."]), "x").is_err());
        assert_eq!(mark_in(&doc(&[" One."]), "x").unwrap(), None);
    }

    #[test]
    fn changing_shared_nongeneralized_exports_changes_interface() {
        let old = interface("(a, b)\nmake = (f) { (f, f) }\n(a, b) = make((x) { x })\n");
        let new = interface("(a, b)\nmake = (f) { f }\na = make((x) { x })\nb = make((x) { x })\n");
        assert!(!Diff::new(&old, &new).unwrap().changed.is_empty());
    }

    #[test]
    fn union_instantiation_covers_correlated_and_independent_parameters() {
        let old = interface(
            "(\n\tpick\n)\npick = <A>(flag : Bool, x : A, y : A) -> (value = A) {\n\t(value = flag |> (True()) { x } & (False()) { y })\n}",
        );
        let new = interface(
            "(\n\tpick\n)\npick = <A, B>(flag : Bool, x : A, y : B) -> (value = A | B) {\n\t(value = flag |> (True()) { x } & (False()) { y })\n}",
        );
        let diff = Diff::new(&old, &new).unwrap();
        assert!(diff.changed.is_empty());
        assert!(diff.representation.is_empty());
    }
}
