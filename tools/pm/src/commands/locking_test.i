// SPDX-License-Identifier: GPL-3.0-or-later

(
	pm/commands/locking,
	(#Refused) = pm/refusals,
	std/system/commands,
)

(
	a_project_without_a_lock_cannot_be_fetched,
	a_directory_without_a_manifest_is_refused,
)

a_project_without_a_lock_cannot_be_fetched = () {
	manifest = "name = \"app\"\n[dependencies]\ncolors = { git = \"https://example.com/colors\", version = \"1.0.0\" }\n"
	unused = (_ : commands.#Command, _ : String) -> commands.#Finished { panic("locking_test.unused: nothing is run.") }
	refused = files.memory(arrays.of[(String, files.Contents)](("app/i.toml", manifest)), () {
		commands.fixed(unused, () { testing.raises(() { locking.fetch("app") }) })
	}).value
	testing.equal(refused, #Refused(message = "There is no 'app/i.lock', which would say what to fetch. Run 'i lock'."))
}

a_directory_without_a_manifest_is_refused = () {
	refused = files.memory(arrays.of[(String, files.Contents)](), () {
		testing.raises(() { locking.manifest_in("nowhere") })
	}).value
	testing.equal(refused, #Refused(message = "There is no 'nowhere/i.toml'."))
}
