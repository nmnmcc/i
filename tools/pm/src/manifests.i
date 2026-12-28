// SPDX-License-Identifier: GPL-3.0-or-later

// The project files, 'i.toml', as far as the package manager needs them: the name of a package, and where its
// dependencies come from. Loading a project checks the rest of them.

(
	(#Refused) = pm/refusals,
	pm/versions,
)

(
	#Git(..),
	Constraint,
	#Range(..),
	#Commit(..),
	#Directory(..),
	#Toolchain(..),
	#NuGet(..),
	#Assembly(..),
	Source,
	#Manifest(..),
	parse_document,
	parse,
	is_address,
	is_commit,
	constraint,
	within,
)

// A #Git is a package in a directory of a git repository, at the commit that the constraint asks for. 'directory' is ""
// for the root of the repository.
#Git = (url = String, directory = String, constraint = Constraint)

// Constraint is what a dependency on a repository asks of the commit that a build takes: a '#Range' asks for that of a
// release in a range of versions, and a '#Commit' for the commit with its hash.
Constraint = #Range | #Commit

#Range = (text = String)
#Commit = (hash = String)

// A #Directory is the package in a directory, named by a path.
#Directory = (path = String)

// A #Toolchain is a package that comes with the toolchain.
#Toolchain = ()

// A #NuGet is a NuGet package, at a range of versions.
#NuGet = (range = String)

// An #Assembly is a .NET assembly, named by a path.
#Assembly = (path = String)

// Source is where a dependency comes from.
Source = #Git | #Directory | #Toolchain | #NuGet | #Assembly

// A #Manifest is what the package manager needs of an 'i.toml': the name of the package, and its dependencies and
// overrides, in the order of their names.
#Manifest = (name = String, dependencies = Array[(String, Source)], overrides = Array[(String, Source)])

--- csharp pure
using System;
using System.Buffers;
using System.Globalization;
using System.Text;
using System.Text.Json;
using Tomlyn;
using Tomlyn.Model;
using I.Runtime;

// A TOML document as JSON, which i reads as its own values.
public static Result<string, string> TomlToJson(string text)
{
    try
    {
        var document = TomlSerializer.Deserialize<TomlTable>(text)!;
        var buffer = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(buffer)) WriteValue(writer, document);
        return new Ok<string>(Encoding.UTF8.GetString(buffer.WrittenSpan));
    }
    catch (TomlException e)
    {
        return new Error<string>(e.Message);
    }
}

private static void WriteValue(Utf8JsonWriter writer, object value)
{
    switch (value)
    {
        case TomlTable table:
            writer.WriteStartObject();
            foreach (var pair in table)
            {
                writer.WritePropertyName(pair.Key);
                WriteValue(writer, pair.Value);
            }
            writer.WriteEndObject();
            break;
        case TomlTableArray tables:
            writer.WriteStartArray();
            foreach (var item in tables) WriteValue(writer, item);
            writer.WriteEndArray();
            break;
        case TomlArray array:
            writer.WriteStartArray();
            foreach (var item in array) WriteValue(writer, item!);
            writer.WriteEndArray();
            break;
        case bool flag:
            writer.WriteBooleanValue(flag);
            break;
        case long integer:
            writer.WriteNumberValue(integer);
            break;
        default:
            writer.WriteStringValue(Convert.ToString(value, CultureInfo.InvariantCulture));
            break;
    }
}

--- i
// parse_document returns the tables of a TOML text as JSON values. It raises '#Refused' where the text cannot be read;
// 'file' names the text in the message.
parse_document = (text : String, file : String) <- (_ : #Fail[#Refused]) -> Json {
	toml_to_json(text)
	|> (#Error(message)) { refusals.refuse("'" <> file <> "' is not valid TOML: " <> message) }
	 & (#Ok(written)) {
		catch(() { json.parse(written) })
		|> (#Ok(value)) { value }
		 & (#Error(json.#InvalidJson(message = message, ..))) {
			refusals.refuse("'" <> file <> "' cannot be read: " <> message)
		 }
	 }
}

// parse returns the manifest that a text writes. It raises '#Refused' where the text is not TOML, has no valid name, or
// names a dependency in a form that is not known; 'file' names the text in the message.
parse = (text : String, file : String) <- (_ : #Fail[#Refused]) -> #Manifest {
	value = parse_document(text, file)
	name = json.get(value, "name")
		|> (#Some(name : String)) { name }
		 & (_) { refusals.refuse("'" <> file <> "' has no 'name'.") }
	@if(
		regex.is_match(name, "^[a-z][A-Za-z0-9_]*$"),
		(),
		refusals.refuse("'" <> name <> "' in '" <> file <> "' is not a valid package name."),
	)
	#Manifest(name = name, dependencies = sources(value, "dependencies", file), overrides = sources(value, "overrides", file))
}

// The dependencies that a table names, in the order of their names.
sources = (value : Json, key : String, file : String) <- (_ : #Fail[#Refused]) -> Array[(String, Source)] {
	json.get(value, key)
	|> (#None()) { arrays.of() }
	 & (#Some(table : #Map[String, Json])) {
		arrays.map(maps.to_array(table), ((name, value)) { (name, source(name, value, file)) })
	 }
	 & (#Some(_)) { refusals.refuse("In '" <> file <> "', '" <> key <> "' must be a table.") }
}

source = (name : String, value : Json, file : String) <- (_ : #Fail[#Refused]) -> Source {
	at = "The dependency '" <> name <> "' in '" <> file <> "' "
	invalid = () -> Never { refusals.refuse(at <> "has a form that is not known.") }
	value
	|> (range : String) { #NuGet(range = range) }
	 & (table : #Map[String, Json]) {
		text = (key : String) -> Option[String] {
			maps.get(table, key)
			|> (#None()) { #None() }
			 & (#Some(written : String)) { #Some(written) }
			 & (_) { invalid() }
		}
		(text("path"), text("assembly"), maps.get(table, "toolchain"), text("git"))
		|> ((#Some(path), #None(), #None(), #None())) { #Directory(path = path) }
		 & ((#None(), #Some(path), #None(), #None())) { #Assembly(path = path) }
		 & ((#None(), #None(), #Some(#True()), #None())) { #Toolchain() }
		 & ((#None(), #None(), #None(), #Some(url))) { git(url, text("directory"), text("version"), text("commit"), at) }
		 & (_) { invalid() }
	 }
	 & (_) { invalid() }
}

// The dependency on a git repository. 'at' names it at the start of a message.
git = (
	url       : String,
	directory : Option[String],
	range     : Option[String],
	commit    : Option[String],
	at        : String,
) <- (_ : #Fail[#Refused]) -> #Git {
	@if(is_address(url), (), refusals.refuse(at <> "has no address of a git repository, such as 'https://host/path'."))
	inside = options.map(directory, (path) {
		within("", path)
		|> (#Some(inner) ? inner != "") { inner }
		 & (_) { refusals.refuse(at <> "has a 'directory' that is not in the repository.") }
	})
	|> options.default_value("")
	constraint = (range, commit)
		|> ((#Some(written), #None())) {
			versions.parse_range(written)
			|> (#None()) { refusals.refuse(at <> "asks for '" <> written <> "', which is not a range of versions.") }
			 & (#Some(_)) { #Range(text = written) }
		}
		 & ((#None(), #Some(written))) {
			@if(
				is_commit(written),
				#Commit(hash = written),
				refusals.refuse(at <> "has a commit that is not the full hash of one."),
			)
		 }
		 & (_) { refusals.refuse(at <> "needs a 'version' or a 'commit', and not both.") }
	#Git(url = url, directory = inside, constraint = constraint)
}

// is_address reports whether git can clone from the text. A user or a host that starts with '-' could be read as an
// option of a program.
is_address = (text : String) -> Bool {
	regex.is_match(
		text,
		"^(https?|ssh|git|file)://[^\\s]+$|^[A-Za-z0-9._][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*:[^\\s]+$",
	)
}

// is_commit reports whether the text is the full hash of a commit, which is that of SHA-1 or of SHA-256.
is_commit = (text : String) -> Bool { regex.is_match(text, "^([0-9a-f]{40}|[0-9a-f]{64})$") }

// constraint returns what a text after '@' asks of a repository: the commit with a hash, and otherwise a range.
constraint = (text : String) -> Constraint { @if(is_commit(text), #Commit(hash = text), #Range(text = text)) }

// within returns the directory that 'path' names from 'directory', or nothing if it is not in the directory that both
// start in.
within = (directory : String, path : String) -> Option[String] {
	joined = paths.normalize(@if(directory == "", path, directory <> "/" <> path))
	outside = paths.is_absolute(path) || strings.contains(path, ":") || joined == ".." || strings.starts_with(joined, "../")
	@if(outside, #None(), #Some(@if(joined == ".", "", joined)))
}
