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
#Lambda = (String, Expression)
#Apply = (Expression, Expression)
#Let = (String, Expression, Expression)
Expression = #Integer | #Boolean | #Name | #Lambda | #Apply | #Let
