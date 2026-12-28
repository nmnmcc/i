// SPDX-License-Identifier: GPL-3.0-or-later

// The project files, 'i.toml', as far as the package manager needs them: the name of a package, and where its
// dependencies come from. Loading a project checks the rest of them.

(
	(#Refused) = pm/refusals,
	pm/versions,
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(if) = std/core,
	json = (#InvalidJson, Json) = std/data/json,
	std/data/regex,
	std/data/strings,
	(catch) = std/failures,
	(csharp) = std/languages,
	options = (#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	std/system/paths,
)

(
	#Git(..),
	#Local(..),
	#Toolchain(..),
	#NuGet(..),
	#Assembly(..),
	Source,
	#Manifest(..),
	manifest,
	document,
	is_address,
	is_commit,
	within,
)

// A package in a directory of a repository, at a range of versions or a commit.
#Git = (url = String, directory = String, range = Option[String], commit = Option[String])

#Local = (path = String)

#Toolchain = ()

#NuGet = (range = String)

#Assembly = (path = String)

Source = #Git | #Local | #Toolchain | #NuGet | #Assembly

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
// The tables of a TOML text, as JSON values. 'file' names the text in a refusal.
document = (text : String, file : String) <- (_ : #Fail[#Refused]) -> Json {
	toml_to_json(text)
	|> (#Error(message)) { refusals.refuse(file <> ": " <> message) }
	 & (#Ok(written)) {
		catch(() { json.parse(written) })
		|> (#Ok(value)) { value }
		 & (#Error(#InvalidJson(message = message, ..))) { refusals.refuse(file <> ": " <> message) }
	 }
}

// The manifest that a text writes.
manifest = (text : String, file : String) <- (_ : #Fail[#Refused]) -> #Manifest {
	value = document(text, file)
	name = json.get(value, "name")
		|> (#Some(name : String)) { name }
		 & (_) { refusals.refuse(file <> ": 'name' is required.") }
	valid = regex.is_match(name, "^[a-z][A-Za-z0-9_]*$")
	@if(valid, (), refusals.refuse(file <> ": '" <> name <> "' is not a valid package name."))
	#Manifest(name = name, dependencies = sources(value, "dependencies", file), overrides = sources(value, "overrides", file))
}

// The dependencies that a table names, in the order of their names.
sources = (value : Json, key : String, file : String) <- (_ : #Fail[#Refused]) -> Array[(String, Source)] {
	json.get(value, key)
	|> (#None()) { arrays.of() }
	 & (#Some(table : #Map[String, Json])) {
		entries = arrays.sort_by(maps.to_array(table), (entry : (String, Json)) { entry.0 })
		arrays.map(entries, (entry : (String, Json)) -> (String, Source) { (entry.0, source(entry.0, entry.1, file)) })
	 }
	 & (#Some(_)) { refusals.refuse(file <> ": '" <> key <> "' must be a table.") }
}

source = (name : String, value : Json, file : String) <- (_ : #Fail[#Refused]) -> Source {
	invalid = () -> Never { refusals.refuse(file <> ": The dependency '" <> name <> "' has a form that is not known.") }
	value
	|> (range : String) { #NuGet(range = range) }
	 & (table : #Map[String, Json]) {
		text = (key : String) -> Option[String] {
			maps.get(table, key)
			|> (#None()) { #None() }
			 & (#Some(found : String)) { #Some(found) }
			 & (_) { invalid() }
		}
		(text("path"), text("assembly"), maps.get(table, "toolchain"), text("git"))
		|> ((#Some(path), #None(), #None(), #None())) { #Local(path = path) }
		 & ((#None(), #Some(path), #None(), #None())) { #Assembly(path = path) }
		 & ((#None(), #None(), #Some(#True()), #None())) { #Toolchain() }
		 & ((#None(), #None(), #None(), #Some(url))) { git(name, url, text("directory"), text("version"), text("commit"), file) }
		 & (_) { invalid() }
	 }
	 & (_) { invalid() }
}

git = (
	name      : String,
	url       : String,
	directory : Option[String],
	range     : Option[String],
	commit    : Option[String],
	file      : String,
) <- (_ : #Fail[#Refused]) -> #Git {
	at = file <> ": The dependency '" <> name <> "' "
	@if(is_address(url), (), refusals.refuse(at <> "has no address of a git repository, such as 'https://host/path'."))
	inside = directory
		|> (#None()) { "" }
		 & (#Some(path)) {
			within("", path)
			|> (#Some(found)) { @if(found == "", refusals.refuse(at <> "has a 'directory' that is not in the repository."), found) }
			 & (#None()) { refusals.refuse(at <> "has a 'directory' that is not in the repository.") }
		 }
	(range, commit)
	|> ((#Some(written), #None())) {
		versions.range(written)
		|> (#None()) { refusals.refuse(at <> "asks for '" <> written <> "', which is not a range of versions.") }
		 & (#Some(_)) { #Git(url = url, directory = inside, range = range, commit = commit) }
	}
	 & ((#None(), #Some(written))) {
		@if(
			is_commit(written),
			#Git(url = url, directory = inside, range = range, commit = commit),
			refusals.refuse(at <> "has a commit that is not the full hash of one."),
		)
	 }
	 & (_) { refusals.refuse(at <> "needs a 'version' or a 'commit', and not both.") }
}

// An address that git can clone from. A user or a host that starts with '-' could be read as an option of a program.
is_address = (text : String) -> Bool {
	regex.is_match(
		text,
		"^(https?|ssh|git|file)://[^\\s]+$|^[A-Za-z0-9._][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*:[^\\s]+$",
	)
}

// The full hash of a commit, which is that of SHA-1 or of SHA-256.
is_commit = (text : String) -> Bool { regex.is_match(text, "^([0-9a-f]{40}|[0-9a-f]{64})$") }

// The directory that 'path' names from 'directory', or nothing if it is not in the directory that both start in.
within = (directory : String, path : String) -> Option[String] {
	joined = paths.normalize(@if(directory == "", path, directory <> "/" <> path))
	outside = paths.is_absolute(path) || strings.contains(path, ":") || joined == ".." || strings.starts_with(joined, "../")
	@if(outside, #None(), #Some(@if(joined == ".", "", joined)))
}
