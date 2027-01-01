// SPDX-License-Identifier: GPL-3.0-or-later

// Inputs shared by native builds and saved test results. An executable
// selected by PATH can change without any change to the environment.

(
	compiler/driver/storage,
	(#Toolchain) = compiler/driver/toolchain,
)

(
	variable,
	fingerprint,
	folder,
)

// variable treats an unset variable as an empty string.
variable = (name : String) <- (process : #Process) -> String {
	options.default_value(process.variable(name), "")
}

compiler = (cc : String) <- (_ : #Process, _ : #Foreign) -> String {
	candidates = @if(strings.contains(cc, "/"), arrays.of(cc), {
		absolute = arrays.filter(strings.split(variable("PATH"), ":"), paths.is_absolute)
		arrays.map(absolute, (dir) { paths.join(dir, cc) })
	})
	search = (i : Int) -> String {
		arrays.get(candidates, i)
		|> (#None()) { "" }
		 & (#Some(path)) {
			stamp = storage.stamp(path, #True())
			@if(stamp == "", search(i + 1), storage.digest(arrays.of(cc, path, stamp)))
		 }
	}
	search(0)
}

// fingerprint identifies the compiler, runtime and link environment.
// An incomplete installation cannot provide a cache key.
fingerprint = (tc : #Toolchain) <- (_ : #Process, _ : #Foreign) -> String {
	bin = paths.join(tc.root, "bin")
	runtime = paths.join(tc.root, "runtime")
	inputs = arrays.concat(arrays.of(
		arrays.of(tc.binary, paths.join(bin, "libexpand.a")),
		arrays.map(toolchain.archives, (name) { paths.join(bin, name) }),
		arrays.of(paths.join(runtime, "i.h"), paths.join(runtime, "native.h")),
	))
	parts = arrays.append(arrays.map(inputs, storage.contents), arrays.of(compiler(tc.cc)))
	names = arrays.of("PATH", "SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "NIX_CFLAGS_COMPILE", "NIX_LDFLAGS")
	@if(arrays.contains(parts, ""), "", storage.digest(arrays.append(parts, arrays.map(names, variable))))
}

base = (tc : #Toolchain) <- (_ : #Process, _ : #Foreign) -> String {
	home = variable("HOME")
	xdg = variable("XDG_CACHE_HOME")
	dir = tc.system
		|> (_ ? not(paths.is_absolute(home))) { "" }
		 & ("darwin") { paths.join(home, "Library/Caches") }
		 & (_ ? paths.is_absolute(xdg)) { xdg }
		 & (_) { paths.join(home, ".cache") }
	@if(dir != "" && storage.folder(dir), paths.join(dir, "i"), "")
}

// folder returns the usable cache directory. An explicit relative path,
// including "off", disables reuse.
folder = (tc : #Toolchain) <- (_ : #Process, _ : #Foreign) -> String {
	dir = variable("I_CACHE") |> ("") { base(tc) } & (custom) { custom }
	ok = paths.is_absolute(dir) && storage.folder(dir)
		&& storage.folder(paths.join(dir, "expansions")) && storage.folder(paths.join(dir, "programs")) && storage.folder(paths.join(dir, "facts"))
	@if(ok, dir, "")
}
