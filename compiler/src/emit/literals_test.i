// SPDX-License-Identifier: GPL-3.0-or-later

// Check the spelling at both ends of the binary64 range and at the transition
// to subnormal numbers. The decimal parser is independent of the C writer.

(
	(hexadecimal) = compiler/emit/literals,
	(float_from_bits) = std/primitives/values,
)

(
	sign_and_fraction,
	limits,
)

sign_and_fraction = () {
	testing.equal(hexadecimal(0.0), "0x0p+0")
	testing.equal(hexadecimal(-0.0), "-0x0p+0")
	testing.equal(hexadecimal(1.5), "0x1.8p+0")
	testing.equal(hexadecimal(-10.0), "-0x1.4p+3")
	testing.equal(hexadecimal(0.1), "0x1.999999999999ap-4")
}

limits = () {
	testing.equal(hexadecimal(float_from_bits(1)), "0x1p-1074")
	testing.equal(hexadecimal(float_from_bits(4503599627370495)), "0x1.ffffffffffffep-1023")
	testing.equal(hexadecimal(float_from_bits(4503599627370496)), "0x1p-1022")
	testing.equal(hexadecimal(float_from_bits(9218868437227405311)), "0x1.fffffffffffffp+1023")
}
