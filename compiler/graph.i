// SPDX-License-Identifier: GPL-3.0-or-later

// The seed calls 'pm --sources compiler' before it can expand the
// macros of the package manager's full command line.

(
	pm/commands/listing,
)

main = () <- (process : #Process) {
	listing.packages(arrays.at(process.arguments(), 1))
}
