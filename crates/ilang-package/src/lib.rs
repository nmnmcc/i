//! Package loading: the package file, the modules of a package, the built-in
//! package with the prelude, and the graph of packages that a program uses.
//!
//! A package is a directory with an `i.toml` file; every `.i` file under its
//! `src/` or `test/` directory is a module of it. Packages with a location
//! are got with git ([`git`]), their versions are chosen by minimal version
//! selection ([`mvs`]), and they are checked against the lock file `i.lock`
//! ([`lock`]).

pub mod git;
pub mod library;
mod locations;
pub mod lock;
pub mod manifest;
pub mod modules;
pub mod mvs;

use ilang_syntax::span::{LineIndex, Span};
use manifest::{DependencySource, Manifest, Version, WasmExport};
use mvs::PackageKey;
use std::collections::HashMap;
use std::fmt::Write as _;
use std::path::{Component, Path, PathBuf};

/// The stable codes of the problems found while loading packages.
pub mod code {
    pub const MANIFEST_SYNTAX: &str = "E0601";
    pub const MANIFEST_NAME: &str = "E0602";
    pub const MANIFEST_SHAPE: &str = "E0603";
    pub const DEPENDENCY_NAME: &str = "E0604";
    pub const DEPENDENCY_TWICE: &str = "E0605";
    pub const DEPENDENCY_VALUE: &str = "E0606";
    pub const BAD_LOCATION: &str = "E0607";
    pub const BAD_VERSION: &str = "E0608";
    pub const PATH_DEPENDENCY: &str = "E0609";
    pub const WASM_EXPORT: &str = "E0610";
    pub const HOSTCALL_VALUE: &str = "E0616";
    pub const LIBRARY_ROWS_VALUE: &str = "E0618";
    // The code "E0620" is not assigned.
    pub const NO_PACKAGE: &str = "E0621";
    pub const PACKAGE_CIRCLE: &str = "E0622";
    pub const MODULE_PATH_NAME: &str = "E0623";
    pub const MODULE_TWICE: &str = "E0624";
    pub const UNREADABLE: &str = "E0625";
    /// `git` could not be run, or a repository could not be fetched.
    pub const GIT: &str = "E0630";
    /// A repository has no tag for a version that is reached.
    pub const NO_VERSION: &str = "E0631";
    /// The commit or the hash of a version is not the one in `i.lock`.
    pub const LOCK_MISMATCH: &str = "E0632";
    /// `i.lock` is not correct.
    pub const LOCK_SYNTAX: &str = "E0633";
    /// Offline, and something that is needed is not in the cache.
    pub const OFFLINE: &str = "E0634";
    /// The tree of a version has a path that cannot be a file.
    pub const PACKAGE_FILES: &str = "E0635";
    /// The cache could not be found or written.
    pub const CACHE: &str = "E0636";
    /// `i.lock` could not be written.
    pub const LOCK_WRITE: &str = "E0637";
    /// The compiled package has no dependency `i`, the standard library,
    /// and is not itself named `i`.
    pub const NO_LIBRARY: &str = "E0641";
    /// The project still has the old copied standard library.
    pub const LEGACY_LIBRARY: &str = "E0640";
}

/// The dependency name of the standard library.
pub const LIBRARY_NAME: &str = "i";

/// The message of [`code::NO_LIBRARY`].
pub const NO_LIBRARY_MESSAGE: &str = "the standard library is not resolved for this package; add `i = \"github.com/nmnmcc/i//stdlib@X.Y.Z\"` to [dependencies]";

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Severity {
    Error,
    Warning,
    Note,
}

/// A problem found by any part of the compiler after parsing, in a file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Diagnostic {
    pub severity: Severity,
    pub code: &'static str,
    pub message: String,
    /// The file. `None` when the problem has no file.
    pub source: Option<SourceId>,
    pub span: Span,
    /// Additional source locations explaining the diagnostic.
    pub related: Vec<DiagnosticNote>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DiagnosticNote {
    pub source: SourceId,
    pub span: Span,
    pub message: String,
}

impl Diagnostic {
    pub fn error(
        code: &'static str,
        source: Option<SourceId>,
        span: Span,
        message: impl Into<String>,
    ) -> Diagnostic {
        Diagnostic {
            severity: Severity::Error,
            code,
            message: message.into(),
            source,
            span,
            related: Vec::new(),
        }
    }

    pub fn warning(
        code: &'static str,
        source: Option<SourceId>,
        span: Span,
        message: impl Into<String>,
    ) -> Diagnostic {
        Diagnostic {
            severity: Severity::Warning,
            ..Diagnostic::error(code, source, span, message)
        }
    }

    pub fn note(source: Option<SourceId>, span: Span, message: impl Into<String>) -> Diagnostic {
        Diagnostic {
            severity: Severity::Note,
            ..Diagnostic::error("N0001", source, span, message)
        }
    }

    pub fn is_error(&self) -> bool {
        self.severity == Severity::Error
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct SourceId(pub u32);

#[derive(Clone, Debug)]
pub struct SourceFile {
    /// The path that is shown in diagnostics.
    pub display: String,
    pub text: String,
}

/// All the files that diagnostics may point into.
#[derive(Clone, Debug, Default)]
pub struct Sources {
    files: Vec<SourceFile>,
}

impl Sources {
    pub fn add(&mut self, display: String, text: String) -> SourceId {
        self.files.push(SourceFile { display, text });
        SourceId(self.files.len() as u32 - 1)
    }

    pub fn get(&self, id: SourceId) -> &SourceFile {
        &self.files[id.0 as usize]
    }

    /// Replaces the text of a file, as an editor does with a file that has
    /// changes that are not saved.
    pub fn set_text(&mut self, id: SourceId, text: String) {
        self.files[id.0 as usize].text = text;
    }

    /// Renders one diagnostic as `path:line:col: error[CODE]: message`.
    pub fn render(&self, d: &Diagnostic) -> String {
        let mut out = String::new();
        if let Some(id) = d.source {
            let file = self.get(id);
            let (line, col) = LineIndex::new(&file.text).line_col(d.span.start);
            let _ = write!(out, "{}:{line}:{col}: ", file.display);
        }
        let kind = match d.severity {
            Severity::Error => "error",
            Severity::Warning => "warning",
            Severity::Note => "note",
        };
        let _ = write!(out, "{kind}[{}]: {}", d.code, d.message);
        for note in &d.related {
            let file = self.get(note.source);
            let (line, col) = LineIndex::new(&file.text).line_col(note.span.start);
            let _ = write!(
                out,
                "\n  {}:{line}:{col}: note: {}",
                file.display, note.message
            );
        }
        out
    }

    /// Renders diagnostics in a stable order: by file, position, and code.
    pub fn render_all(&self, diags: &[Diagnostic]) -> Vec<String> {
        let mut keyed: Vec<_> = diags
            .iter()
            .map(|d| {
                let file = d.source.map(|s| self.get(s).display.clone());
                (file, d.span.start, d.code, self.render(d))
            })
            .collect();
        keyed.sort();
        keyed.dedup();
        keyed.into_iter().map(|k| k.3).collect()
    }
}

/// Reports whether `s` is a name: `[ "_" ] lower { lower | digit | "_" }`.
pub fn is_name(s: &str) -> bool {
    let rest = s.strip_prefix('_').unwrap_or(s);
    let mut chars = rest.chars();
    matches!(chars.next(), Some('a'..='z'))
        && chars.all(|c| matches!(c, 'a'..='z' | '0'..='9' | '_'))
}

pub type PackageId = usize;

/// The order of the kinds is the order of the modules of a package
/// ([`Modules`]): `src/`, then `test/`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum ModuleKind {
    /// A module under `src/`.
    Src,
    /// A module under `test/`.
    Test,
    /// The built-in names, written in i. It is in the built-in package
    /// ([`PackageGraph::library`]), and it may not be imported.
    Prelude,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ModuleSource {
    /// The module path, as its own package names it.
    pub path: String,
    pub source: SourceId,
    pub kind: ModuleKind,
}

/// The modules of one package, always in one order: by kind (`src/` before
/// `test/`), then by module path in the order of the sorted file paths
/// (part by part, and a directory `a/` before the file `a.i`). This type is
/// the one source of the order of the modules, and so of the ids that the
/// compiler gives them: no way to make or change the list gives another
/// order, so the order does not hang on how a directory was read.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Modules(Vec<ModuleSource>);

impl Modules {
    /// The modules, in the order of the package, whatever their order here.
    pub fn new(mut modules: Vec<ModuleSource>) -> Modules {
        modules.sort_by(Modules::order);
        Modules(modules)
    }

    /// The order of two modules of a package. A module path `p/a/b` comes
    /// from the file `a/b.i`: its parts are compared as the parts of that
    /// path, where the last one is a file name. As the characters of a name
    /// all come after `.`, that is the order of the names, but for a name
    /// that is both a directory and the last part: the directory is first.
    fn order(a: &ModuleSource, b: &ModuleSource) -> std::cmp::Ordering {
        fn parts(path: &str) -> impl Iterator<Item = (&str, bool)> {
            let last = path.matches('/').count();
            path.split('/')
                .enumerate()
                .map(move |(n, part)| (part, n == last))
        }
        a.kind
            .cmp(&b.kind)
            .then_with(|| parts(&a.path).cmp(parts(&b.path)))
    }

    /// Adds a module at its place in the order.
    pub fn insert(&mut self, module: ModuleSource) {
        let at = self
            .0
            .partition_point(|m| Modules::order(m, &module).is_le());
        self.0.insert(at, module);
    }

    /// Keeps the modules for which `keep` is true; the order stays.
    pub fn retain(&mut self, keep: impl FnMut(&ModuleSource) -> bool) {
        self.0.retain(keep);
    }
}

impl std::ops::Deref for Modules {
    type Target = [ModuleSource];

    fn deref(&self) -> &[ModuleSource] {
        &self.0
    }
}

impl FromIterator<ModuleSource> for Modules {
    fn from_iter<I: IntoIterator<Item = ModuleSource>>(modules: I) -> Modules {
        Modules::new(modules.into_iter().collect())
    }
}

impl<'a> IntoIterator for &'a Modules {
    type Item = &'a ModuleSource;
    type IntoIter = std::slice::Iter<'a, ModuleSource>;

    fn into_iter(self) -> Self::IntoIter {
        self.0.iter()
    }
}

#[derive(Clone, Debug)]
pub struct Package {
    pub name: String,
    /// The canonical directory. `None` for the built-in package. For a
    /// package with a location, it is in the cache (see [`git`]).
    pub dir: Option<PathBuf>,
    pub manifest_source: Option<SourceId>,
    /// Dependency names and their packages. A package is `None` when it
    /// could not be loaded; the problem has been reported.
    pub dependencies: Vec<(String, Option<PackageId>)>,
    /// Only for the compiled package. When its tests are not
    /// compiled ([`LoadOptions::tests`]), the names are here, but their
    /// packages are `None` and are not loaded.
    pub dev_dependencies: Vec<(String, Option<PackageId>)>,
    pub modules: Modules,
    pub wasm_exports: Vec<WasmExport>,
    pub wasm_synchronous: Vec<WasmExport>,
    pub entries: Vec<(String, WasmExport)>,
    /// For a package got by location: its location and version.
    pub location: Option<PackageLocation>,
    /// `hostcall = true` in its manifest; always on for the library `i`.
    pub hostcall: bool,
    /// Written implicit services are accepted in this package's need rows.
    pub library_rows: bool,
}

impl Package {
    /// Returns what comes before the module path in a source position:
    /// `location@major ` for a package with a location, and nothing
    /// otherwise.
    pub fn position_prefix(&self) -> String {
        self.location
            .as_ref()
            .map_or_else(String::new, PackageLocation::position_prefix)
    }
}

/// The version of a package with a location that a program uses.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PackageLocation {
    /// The location, with its `//dir`.
    pub location: String,
    pub version: Version,
    /// The git commit of the tag.
    pub commit: String,
    /// The hash of the files, as in `i.lock`.
    pub hash: String,
}

impl PackageLocation {
    /// Returns the package: the location and the major version.
    pub fn key(&self) -> PackageKey {
        PackageKey::new(self.location.clone(), self.version)
    }

    /// Returns `location@major `, with the space, the prefix of a source
    /// position.
    pub fn position_prefix(&self) -> String {
        format!("{}@{} ", self.location, self.version.major)
    }
}

/// The packages of a program: the built-in package with the prelude, the
/// compiled package, and its dependencies (among them the library `i`).
#[derive(Clone, Debug)]
pub struct PackageGraph {
    pub sources: Sources,
    pub packages: Vec<Package>,
    /// The built-in package (see [`library`]): only the prelude. The
    /// library modules `i/...` are in the package named `i`.
    pub library: PackageId,
    /// The compiled package, or `None` when it could not be read.
    pub root: Option<PackageId>,
    /// The entry named by the caller from `[entries]`; `None` uses the
    /// default entry.
    pub entry: Option<String>,
    /// Whether the program is compiled for test execution rather than with
    /// its normal entries and host exports.
    pub test_run: bool,
}

impl PackageGraph {
    /// Whether a package is the standard library: a package named `i`
    /// ([`LIBRARY_NAME`]), the dependency of every other package, or the
    /// compiled package when it is the library itself.
    pub fn is_standard_library(&self, id: PackageId) -> bool {
        self.packages[id].name == LIBRARY_NAME
    }

    /// Whether a package is part of the language: the built-in package
    /// with the prelude ([`PackageGraph::library`]) or the standard library.
    /// Only these may use names kept for the runtime.
    pub fn is_language(&self, id: PackageId) -> bool {
        id == self.library || self.is_standard_library(id)
    }

    /// The content hash of the language: the modules of the built-in
    /// prelude and of the standard library `i` ([`PackageGraph::is_language`]),
    /// as [`lock::hash`] of their module paths and texts. It is the one
    /// trusted package that a host grants: the host bindings declared in the
    /// prelude or in `i` carry it (`ilang_wasm`), and the macro runner and
    /// `i run` grant it. Other packages' bindings carry their own hash.
    pub fn language_hash(&self) -> String {
        use lock::{FileKind, PackageFile, hash};
        let files = (0..self.packages.len())
            .filter(|&id| self.is_language(id))
            .flat_map(|id| &self.packages[id].modules)
            .map(|m| PackageFile {
                path: m.path.clone(),
                kind: FileKind::Regular,
                bytes: self.sources.get(m.source).text.as_bytes().to_vec(),
            })
            .collect::<Vec<_>>();
        hash(&files)
    }

    /// The standard library package of the program: the compiled package
    /// when it is named `i`, else its dependency (or dev-dependency) `i`,
    /// else any package named `i`. `None` when there is none, which the
    /// loader has reported ([`code::NO_LIBRARY`]).
    pub fn standard_library(&self) -> Option<PackageId> {
        if let Some(root) = self.root {
            if self.is_standard_library(root) {
                return Some(root);
            }
            let p = &self.packages[root];
            if let Some(id) = p
                .dependencies
                .iter()
                .chain(&p.dev_dependencies)
                .find(|(n, _)| n == LIBRARY_NAME)
                .and_then(|(_, id)| *id)
            {
                return Some(id);
            }
        }
        (0..self.packages.len()).find(|&id| self.is_standard_library(id))
    }

    /// The module of the standard library with a module path, as
    /// `(package, index in its modules)`, wherever the library is in the
    /// graph.
    pub fn standard_library_module(&self, path: &str) -> Option<(PackageId, usize)> {
        let package = self.standard_library()?;
        let index = self.packages[package]
            .modules
            .iter()
            .position(|m| m.path == path)?;
        Some((package, index))
    }
}

/// How packages are loaded.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LoadOptions {
    /// The tests of the compiled package are compiled: its test modules and
    /// its dev-dependencies are loaded, and its dev-dependencies take part
    /// in minimal version selection. A named entry in a test
    /// module also loads test modules and dev-dependencies.
    pub tests: bool,
    /// The network may not be used. Something that is not in the cache is
    /// an error ([`code::OFFLINE`]).
    pub offline: bool,
    /// The cache directory (see [`git`]). When `None`, it is found from the
    /// environment when it is needed, with [`git::cache_dir`].
    pub cache: Option<PathBuf>,
    /// Rewrites from a prefix of a repository to a prefix of a URL (see
    /// [`git`]).
    pub git_urls: Vec<(String, String)>,
    /// `i.lock` is written when its lines change.
    pub write_lock: bool,
}

impl Default for LoadOptions {
    /// With the tests, online, and writing `i.lock`.
    fn default() -> LoadOptions {
        LoadOptions {
            tests: true,
            offline: false,
            cache: None,
            git_urls: Vec::new(),
            write_lock: true,
        }
    }
}

impl LoadOptions {
    /// The defaults, with `ILANG_OFFLINE`, `ILANG_CACHE` (and the other
    /// variables of [`git::cache_dir`]) and `ILANG_GIT_URLS` from the
    /// environment.
    pub fn from_env() -> LoadOptions {
        LoadOptions::from_vars(|k| std::env::var_os(k))
    }

    /// As [`LoadOptions::from_env`], with the variables that `get` reads.
    /// `ILANG_OFFLINE` is on when it is set, and not empty or `0`.
    pub fn from_vars(get: impl Fn(&str) -> Option<std::ffi::OsString>) -> LoadOptions {
        let offline = get("ILANG_OFFLINE").is_some_and(|v| !v.is_empty() && v != "0");
        let urls = get("ILANG_GIT_URLS")
            .map(|v| git::parse_url_map(&v.to_string_lossy()))
            .unwrap_or_default();
        LoadOptions {
            offline,
            cache: git::cache_dir(&get),
            git_urls: urls,
            ..LoadOptions::default()
        }
    }
}

/// Loads the package in `root` and the packages it uses, with its tests,
/// and with the options from the environment ([`LoadOptions::from_env`]).
pub fn load(root: &Path) -> (PackageGraph, Vec<Diagnostic>) {
    load_with(root, &LoadOptions::from_env())
}

/// Loads the package in `root` and the packages it uses. Test modules and
/// dev-dependencies are loaded only for that package, and only with
/// [`LoadOptions::tests`] or an entry in a test module. Packages with a
/// location are got with git, chosen by minimal version selection, and
/// checked against `i.lock`, which is brought up to date.
pub fn load_with(root: &Path, options: &LoadOptions) -> (PackageGraph, Vec<Diagnostic>) {
    let mut loader = Loader {
        graph: PackageGraph {
            sources: Sources::default(),
            packages: Vec::new(),
            library: 0,
            root: None,
            entry: None,
            test_run: false,
        },
        diags: Vec::new(),
        by_dir: HashMap::new(),
        by_key: HashMap::new(),
        stack: Vec::new(),
        base: root.canonicalize().unwrap_or_else(|_| root.to_path_buf()),
        tests: options.tests,
        pending: Vec::new(),
        located: None,
    };
    library::add(&mut loader.graph);
    let root_id = loader.package(root, Kind::Root, None);
    loader.graph.root = root_id;
    if let Some(id) = root_id
        && let Some(dir) = loader.graph.packages[id].dir.clone()
    {
        let mut effective = options.clone();
        effective.tests = loader.tests;
        let before = loader.diags.len();
        let located = locations::resolve(&mut loader, &dir, &effective);
        library_offline_context(&loader.graph.sources, &mut loader.diags[before..]);
        loader.located = Some(located);
        for p in std::mem::take(&mut loader.pending) {
            let found = loader.located.as_ref().and_then(|l| l.get(&p.key)).cloned();
            let id = found
                .and_then(|l| loader.package(&l.dir, Kind::Location(l.location), Some(p.from)));
            let list = &mut loader.graph.packages[p.package];
            let list = if p.dev {
                &mut list.dev_dependencies
            } else {
                &mut list.dependencies
            };
            list[p.index].1 = id;
        }
    }
    (loader.graph, loader.diags)
}

/// A package with a location that a program uses, in the cache.
#[derive(Clone, Debug)]
pub(crate) struct Located {
    pub(crate) files: std::sync::Arc<Vec<lock::PackageFile>>,
    pub(crate) location: PackageLocation,
    pub(crate) dir: PathBuf,
}

/// A dependency by location of a package got by path, to be filled when
/// the versions are chosen.
struct Pending {
    package: PackageId,
    dev: bool,
    index: usize,
    key: PackageKey,
    from: (SourceId, Span),
}

#[derive(Clone, Debug)]
enum Kind {
    Root,
    Path,
    Location(PackageLocation),
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Node {
    Dir(PathBuf),
    Key(PackageKey),
}

pub(crate) struct Loader {
    pub(crate) graph: PackageGraph,
    pub(crate) diags: Vec<Diagnostic>,
    pub(crate) by_dir: HashMap<PathBuf, PackageId>,
    by_key: HashMap<PackageKey, PackageId>,
    stack: Vec<Node>,
    /// Paths are shown relative to this directory.
    base: PathBuf,
    tests: bool,
    pending: Vec<Pending>,
    /// The packages with a location, once they are chosen.
    located: Option<HashMap<PackageKey, Located>>,
}

impl Loader {
    pub(crate) fn display(&self, path: &Path) -> String {
        relative(&self.base, path)
    }

    /// `from` is the dependency entry that leads here.
    fn package(
        &mut self,
        dir: &Path,
        kind: Kind,
        from: Option<(SourceId, Span)>,
    ) -> Option<PackageId> {
        let (from_source, from_span) =
            from.map_or((None, Span::default()), |(s, sp)| (Some(s), sp));
        if let Kind::Location(loc) = &kind {
            return self.location_package(dir, loc, from_source, from_span);
        }
        let is_root = matches!(kind, Kind::Root);
        let Ok(dir) = dir.canonicalize() else {
            let shown = self.display(dir);
            self.diags.push(Diagnostic::error(
                code::NO_PACKAGE,
                from_source,
                from_span,
                format!("there is no package directory `{shown}`"),
            ));
            return None;
        };
        if self.stack.contains(&Node::Dir(dir.clone())) {
            self.diags.push(Diagnostic::error(
                code::PACKAGE_CIRCLE,
                from_source,
                from_span,
                format!(
                    "this dependency leads back to the package in `{}`, so the packages are in a circle",
                    self.display(&dir)
                ),
            ));
            return None;
        }
        if let Some(&id) = self.by_dir.get(&dir) {
            return Some(id);
        }
        let toml_path = dir.join("i.toml");
        let Ok(text) = std::fs::read_to_string(&toml_path) else {
            self.diags.push(Diagnostic::error(
                code::NO_PACKAGE,
                from_source,
                from_span,
                format!("there is no `i.toml` in `{}`", self.display(&dir)),
            ));
            return None;
        };
        let display = self.display(&toml_path);
        let source = self.graph.sources.add(display, text);
        let text = &self.graph.sources.get(source).text;
        let (manifest, diags) = if is_root {
            manifest::parse_manifest(text)
        } else {
            manifest::parse_dependency_manifest(text)
        };
        self.diags.extend(diags.into_iter().map(|d| Diagnostic {
            source: Some(source),
            ..d
        }));
        let manifest = manifest?;
        let legacy = is_root && legacy_library(&dir, &manifest);
        if legacy {
            let mut diagnostic = Diagnostic::error(
                code::LEGACY_LIBRARY,
                Some(source),
                manifest.name_span,
                LEGACY_LIBRARY_MESSAGE,
            );
            if dir.join("std").is_dir() && !legacy_copy_unchanged(&dir) {
                diagnostic.related.push(DiagnosticNote {
                    source,
                    span: manifest.name_span,
                    message: "this copy has changes; back it up before deleting it".to_string(),
                });
            }
            self.diags.push(diagnostic);
        }
        if is_root && !legacy && manifest.name != LIBRARY_NAME && !has_library(&manifest) {
            self.diags.push(Diagnostic::error(
                code::NO_LIBRARY,
                Some(source),
                manifest.name_span,
                NO_LIBRARY_MESSAGE,
            ));
        }
        if is_root && !self.tests {
            self.tests = manifest.entries.iter().any(|(_, entry)| {
                let module = entry.module.replace('.', "/");
                let source = dir.join("src").join(&module).with_extension("i");
                let test = dir.join("test").join(module).with_extension("i");
                !source.is_file() && test.is_file()
            });
        }
        let id = self.graph.packages.len();
        self.graph.packages.push(Package {
            name: manifest.name.clone(),
            dir: Some(dir.clone()),
            manifest_source: Some(source),
            dependencies: Vec::new(),
            dev_dependencies: Vec::new(),
            modules: Modules::default(),
            wasm_exports: manifest.wasm_exports.clone(),
            wasm_synchronous: manifest.wasm_synchronous.clone(),
            entries: manifest
                .entries
                .iter()
                .map(|(name, entry)| {
                    let mut entry = entry.clone();
                    entry.module = format!("{}/{}", manifest.name, entry.module.replace('.', "/"));
                    (name.clone(), entry)
                })
                .collect(),
            location: None,
            hostcall: manifest.hostcall || manifest.name == LIBRARY_NAME,
            library_rows: manifest.library_rows || manifest.name == LIBRARY_NAME,
        });
        self.by_dir.insert(dir.clone(), id);
        self.stack.push(Node::Dir(dir.clone()));
        let deps = self.dependencies(id, &manifest, false, &dir, source);
        self.graph.packages[id].dependencies = deps;
        if is_root {
            let dev = if self.tests {
                self.dependencies(id, &manifest, true, &dir, source)
            } else {
                manifest
                    .dev_dependencies
                    .iter()
                    .map(|d| (d.name.clone(), None))
                    .collect()
            };
            self.graph.packages[id].dev_dependencies = dev;
        }
        self.stack.pop();
        let tests = is_root && self.tests;
        let (modules, diags) = modules::collect(self, &manifest.name, &dir, tests, None, None);
        self.graph.packages[id].modules = modules;
        self.diags.extend(diags);
        Some(id)
    }

    /// A package got by location, from its files in the cache.
    fn location_package(
        &mut self,
        dir: &Path,
        loc: &PackageLocation,
        from_source: Option<SourceId>,
        from_span: Span,
    ) -> Option<PackageId> {
        let key = loc.key();
        if self.stack.contains(&Node::Key(key.clone())) {
            self.diags.push(Diagnostic::error(
                code::PACKAGE_CIRCLE,
                from_source,
                from_span,
                format!(
                    "this dependency leads back to `{}@{}`, so the packages are in a circle",
                    loc.location, loc.version
                ),
            ));
            return None;
        }
        if let Some(&id) = self.by_key.get(&key) {
            return Some(id);
        }
        let shown = format!("{}@{}", loc.location, loc.version);
        let files = self.located.as_ref()?.get(&key)?.files.clone();
        let dir = &dir.canonicalize().unwrap_or_else(|_| dir.to_path_buf());
        let text = files
            .iter()
            .find(|f| f.path == "i.toml")
            .and_then(|f| String::from_utf8(f.bytes.clone()).ok());
        let Some(text) = text else {
            self.diags.push(Diagnostic::error(
                code::NO_PACKAGE,
                from_source,
                from_span,
                format!("`{shown}` has no `i.toml`"),
            ));
            return None;
        };
        let source = self.graph.sources.add(format!("{shown}/i.toml"), text);
        let text = &self.graph.sources.get(source).text;
        let (manifest, diags) = manifest::parse_dependency_manifest(text);
        self.diags.extend(diags.into_iter().map(|d| Diagnostic {
            source: Some(source),
            ..d
        }));
        let manifest = manifest?;
        let id = self.graph.packages.len();
        self.graph.packages.push(Package {
            name: manifest.name.clone(),
            dir: Some(dir.to_path_buf()),
            manifest_source: Some(source),
            dependencies: Vec::new(),
            dev_dependencies: Vec::new(),
            modules: Modules::default(),
            wasm_exports: Vec::new(),
            wasm_synchronous: Vec::new(),
            entries: Vec::new(),
            location: Some(loc.clone()),
            hostcall: manifest.hostcall || manifest.name == LIBRARY_NAME,
            library_rows: manifest.library_rows || manifest.name == LIBRARY_NAME,
        });
        self.by_key.insert(key.clone(), id);
        // A package got by location may not have path dependencies.
        for d in manifest.check_path_dependencies(true) {
            self.diags.push(Diagnostic {
                source: Some(source),
                ..d
            });
        }
        self.stack.push(Node::Key(key));
        let deps = self.dependencies(id, &manifest, false, dir, source);
        self.graph.packages[id].dependencies = deps;
        self.stack.pop();
        let (modules, diags) =
            modules::collect(self, &manifest.name, dir, false, Some(&shown), Some(&files));
        self.graph.packages[id].modules = modules;
        self.diags.extend(diags);
        Some(id)
    }

    fn dependencies(
        &mut self,
        package: PackageId,
        manifest: &Manifest,
        dev: bool,
        dir: &Path,
        source: SourceId,
    ) -> Vec<(String, Option<PackageId>)> {
        let by_location = self.graph.packages[package].location.is_some();
        let list = if dev {
            &manifest.dev_dependencies
        } else {
            &manifest.dependencies
        };
        let mut out = Vec::new();
        for d in list {
            let id = match &d.source {
                DependencySource::Location(loc) => {
                    let key = PackageKey::new(loc.place(), loc.version);
                    match &self.located {
                        // The versions are chosen: a package got by location.
                        Some(located) => located.get(&key).cloned().and_then(|l| {
                            self.package(&l.dir, Kind::Location(l.location), Some((source, d.span)))
                        }),
                        // Filled when the versions are chosen.
                        None => {
                            self.pending.push(Pending {
                                package,
                                dev,
                                index: out.len(),
                                key,
                                from: (source, d.span),
                            });
                            None
                        }
                    }
                }
                // Reported by `check_path_dependencies`.
                DependencySource::Path(_) if by_location => None,
                DependencySource::Path(p) => {
                    self.package(&dir.join(p), Kind::Path, Some((source, d.span)))
                }
            };
            out.push((d.name.clone(), id));
        }
        out
    }
}

/// Whether a package has the standard library as a dependency or a
/// dev-dependency.
const LEGACY_LIBRARY_MESSAGE: &str = "the standard library is delivered by the package manager, not as a copy in the project\n  help: delete `std/` and remove the `std = { path = \"std\" }` dependency, then add:\n        i = \"github.com/nmnmcc/i//stdlib@<latest>\"";

/// The files that `i new` copied before the library became a package.
const LEGACY_FILES: &[&str] = &[
    "i.toml",
    "UNICODE-LICENSE",
    "src/bit_array.i",
    "src/bool.i",
    "src/calendar.i",
    "src/cli.i",
    "src/crypto.i",
    "src/csv.i",
    "src/dict.i",
    "src/float.i",
    "src/http.i",
    "src/int.i",
    "src/json.i",
    "src/list.i",
    "src/log.i",
    "src/option.i",
    "src/order.i",
    "src/pair.i",
    "src/path.i",
    "src/property.i",
    "src/regex.i",
    "src/result.i",
    "src/schema.i",
    "src/sequence.i",
    "src/set.i",
    "src/stream.i",
    "src/string.i",
    "src/test.is",
    "src/time.i",
    "src/uri.i",
];

/// The SHA-256 of the old copied tree: path, NUL, size, NUL, bytes, in path
/// order, for exactly the files of [`LEGACY_FILES`].
const LEGACY_HASH: &str = "d579e9b74a1a230209535b5244f77e444c7918e2f440e11b5c026ebbca9904fe";

fn legacy_library(dir: &Path, manifest: &Manifest) -> bool {
    let dependency = manifest.dependencies.iter().any(|d| {
        (d.name == "std" || d.name == "stdlib")
            && match &d.source {
                DependencySource::Path(path) => {
                    let path = Path::new(path);
                    !path.is_absolute()
                        && !path.components().any(|c| matches!(c, Component::ParentDir))
                        && dir.join(path).starts_with(dir)
                }
                DependencySource::Location(_) => false,
            }
    });
    dependency || dir.join("std").join("i.toml").is_file()
}

fn legacy_copy_unchanged(dir: &Path) -> bool {
    let base = dir.join("std");
    if !base.join("i.toml").is_file() {
        return false;
    }
    let mut found = Vec::new();
    fn walk(base: &Path, dir: &Path, out: &mut Vec<String>) {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() {
                walk(base, &path, out);
            } else if let Ok(relative) = path.strip_prefix(base) {
                out.push(relative.to_string_lossy().replace('\\', "/"));
            }
        }
    }
    walk(&base, &base, &mut found);
    found.sort();
    if found.len() != LEGACY_FILES.len()
        || found.iter().any(|f| !LEGACY_FILES.contains(&f.as_str()))
    {
        return false;
    }
    use sha2::{Digest, Sha256};
    let mut hash = Sha256::new();
    for relative in LEGACY_FILES {
        let Ok(bytes) = std::fs::read(base.join(relative)) else {
            return false;
        };
        hash.update(relative.as_bytes());
        hash.update([0]);
        hash.update(bytes.len().to_string().as_bytes());
        hash.update([0]);
        hash.update(&bytes);
    }
    let digest = hash.finalize();
    let mut hex = String::with_capacity(64);
    for byte in digest {
        hex.push(char::from_digit(u32::from(byte >> 4), 16).unwrap());
        hex.push(char::from_digit(u32::from(byte & 15), 16).unwrap());
    }
    hex == LEGACY_HASH
}

fn has_library(manifest: &Manifest) -> bool {
    manifest.dependencies.iter().any(|d| d.name == LIBRARY_NAME)
}

/// Says, in an offline error on the dependency `i`, that it is the standard
/// library that is not in the cache. The code and the rest of the message
/// are kept.
fn library_offline_context(sources: &Sources, diags: &mut [Diagnostic]) {
    for d in diags {
        let Some(source) = d.source else { continue };
        if d.code != code::OFFLINE {
            continue;
        }
        let text = &sources.get(source).text;
        let key = text
            .get(d.span.start as usize..d.span.end as usize)
            .map(|k| k.trim_matches(|c| c == '"' || c == '\''));
        if key == Some(LIBRARY_NAME) {
            d.message.push_str(
                "; the standard library `i` is not in the cache; run once online to fetch it",
            );
        }
    }
}

/// The path of `to` relative to the directory `from`, with `/`.
pub(crate) fn relative(from: &Path, to: &Path) -> String {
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
