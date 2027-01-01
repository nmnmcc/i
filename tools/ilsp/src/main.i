// SPDX-License-Identifier: GPL-3.0-or-later

// The installed compiler starts this program with its version.
// A second invocation checks one snapshot of the editor's documents.

(
	compiler/driver/toolchain,
	compiler/platform,
	ilsp/server,
	ilsp/worker,
)

main = () <- (process : #Process) -> Int {
	ensure(() {
		catch(() { toolchain.find() })
		|> (#Error(fault)) {
			console.print_error(fault.message)
			1
		}
		 & (#Ok(tc)) {
			options.default_value(arrays.first(process.arguments()), tc.version)
			|> ("--analyze") { worker.run(tc) }
			 & (version) { server.run(tc, version) }
		 }
	}, platform.finish)
}
