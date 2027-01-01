// SPDX-License-Identifier: GPL-3.0-or-later

check = (n : Int) { @if(n == 2, (), panic("It is not two.")) }

main = () {
	check(1)
}
