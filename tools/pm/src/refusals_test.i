// SPDX-License-Identifier: GPL-3.0-or-later

(
	(#Refused) = pm/refusals,
)

(
	a_failure_to_use_a_file_is_a_refusal_in_a_sentence,
)

refusal = (error : files.#NotFound | files.#Denied | files.#IoFailed) {
	testing.raises(() { refusals.or_refuse(() { raise(error) }) })
}

a_failure_to_use_a_file_is_a_refusal_in_a_sentence = () {
	testing.equal(refusal(files.#NotFound(path = "x")), #Refused(message = "There is no 'x'."))
	testing.equal(refusal(files.#Denied(path = "x")), #Refused(message = "Access to 'x' is denied."))
	testing.equal(
		refusal(files.#IoFailed(path = "x", message = "The disk is full.")),
		#Refused(message = "Using 'x' failed: The disk is full."),
	)
}
