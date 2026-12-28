// SPDX-License-Identifier: GPL-3.0-or-later

// The lambda calculus with let.

(
	#Integer(..),
	#Boolean(..),
	#Name(..),
	#Lambda(..),
	#Apply(..),
	#Let(..),
	Expression,
)

#Integer = (Int)
#Boolean = (Bool)
#Name = (String)
#Lambda = (name = String, body = Expression)
#Apply = (function = Expression, argument = Expression)
#Let = (name = String, value = Expression, body = Expression)

// Expression is an expression of the calculus: a literal, a name, a function of 'name', an application, or a 'let'.
Expression = #Integer | #Boolean | #Name | #Lambda | #Apply | #Let
