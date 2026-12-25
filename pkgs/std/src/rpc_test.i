// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/protocols,
	std/rpc,
)

(
	handlers_answer_in_the_same_program,
)

handlers_answer_in_the_same_program = () {
	protocols.verify((handlers, body) { body(rpc.local(handlers)) })
}
